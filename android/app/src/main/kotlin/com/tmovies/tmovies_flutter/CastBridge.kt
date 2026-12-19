package com.tmovies.tmovies_flutter

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.mediarouter.media.MediaControlIntent
import androidx.mediarouter.media.MediaRouteSelector
import androidx.mediarouter.media.MediaRouter
import com.google.android.gms.cast.CastMediaControlIntent
import com.google.android.gms.cast.MediaInfo
import com.google.android.gms.cast.MediaLoadRequestData
import com.google.android.gms.cast.MediaMetadata
import com.google.android.gms.cast.MediaSeekOptions
import com.google.android.gms.cast.MediaStatus
import com.google.android.gms.cast.MediaTrack
import com.google.android.gms.cast.framework.CastContext
import com.google.android.gms.cast.framework.CastSession
import com.google.android.gms.cast.framework.SessionManagerListener
import com.google.android.gms.cast.framework.media.RemoteMediaClient
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.images.WebImage
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Bridges Android's MediaRouter + Google Cast SDK to Flutter over MethodChannel
 * and EventChannel. Fails soft on devices without Google Play Services so
 * DLNA/UPnP casting in Dart still works everywhere.
 */
class CastBridge(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val methodChannel = MethodChannel(messenger, "com.tmovies.flutter/cast")
    private val eventChannel = EventChannel(messenger, "com.tmovies.flutter/cast/events")

    private var eventSink: EventChannel.EventSink? = null
    private var mediaRouter: MediaRouter? = null
    private var selector: MediaRouteSelector? = null
    private var castContext: CastContext? = null
    private var pendingLoad: Map<String, Any?>? = null
    private var pendingLoadResult: MethodChannel.Result? = null
    private var scanning = false

    private val routeCallback = object : MediaRouter.Callback() {
        override fun onRouteAdded(router: MediaRouter, route: MediaRouter.RouteInfo) = emitDevices()
        override fun onRouteRemoved(router: MediaRouter, route: MediaRouter.RouteInfo) = emitDevices()
        override fun onRouteChanged(router: MediaRouter, route: MediaRouter.RouteInfo) = emitDevices()
        override fun onRouteSelected(
            router: MediaRouter,
            route: MediaRouter.RouteInfo,
            reason: Int,
        ) = emitState()

        override fun onRouteUnselected(
            router: MediaRouter,
            route: MediaRouter.RouteInfo,
            reason: Int,
        ) = emitState()
    }

    private val clientCallback = object : RemoteMediaClient.Callback() {
        override fun onStatusUpdated() = emitState()
        override fun onMetadataUpdated() = emitState()
    }

    private val sessionListener = object : SessionManagerListener<CastSession> {
        override fun onSessionStarting(session: CastSession) = emitState()

        override fun onSessionStarted(session: CastSession, sessionId: String) {
            session.remoteMediaClient?.registerCallback(clientCallback)
            val payload = pendingLoad
            val pendingRes = pendingLoadResult
            pendingLoad = null
            pendingLoadResult = null
            if (payload != null) {
                loadMediaOnSession(session, payload, pendingRes)
            } else {
                pendingRes?.success(true)
            }
            emitState()
        }

        override fun onSessionStartFailed(session: CastSession, error: Int) {
            pendingLoad = null
            pendingLoadResult?.error("cast_start_failed", "Cast session failed ($error)", null)
            pendingLoadResult = null
            emitState()
        }

        override fun onSessionEnding(session: CastSession) = emitState()

        override fun onSessionEnded(session: CastSession, error: Int) {
            session.remoteMediaClient?.unregisterCallback(clientCallback)
            emitState()
        }

        override fun onSessionResuming(session: CastSession, sessionId: String) = emitState()

        override fun onSessionResumed(session: CastSession, wasSuspended: Boolean) {
            session.remoteMediaClient?.registerCallback(clientCallback)
            emitState()
        }

        override fun onSessionResumeFailed(session: CastSession, error: Int) = emitState()
        override fun onSessionSuspended(session: CastSession, reason: Int) = emitState()
    }

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(this)
        initCastSdk()
    }

    private fun initCastSdk() {
        try {
            val avail = GoogleApiAvailability.getInstance()
                .isGooglePlayServicesAvailable(context)
            if (avail != ConnectionResult.SUCCESS) return
            castContext = CastContext.getSharedInstance(context)
            castContext?.sessionManager?.addSessionManagerListener(
                sessionListener,
                CastSession::class.java,
            )
            mediaRouter = MediaRouter.getInstance(context)
            selector = MediaRouteSelector.Builder()
                .addControlCategory(
                    CastMediaControlIntent.categoryForCast(
                        CastMediaControlIntent.DEFAULT_MEDIA_RECEIVER_APPLICATION_ID,
                    ),
                )
                .addControlCategory(MediaControlIntent.CATEGORY_REMOTE_PLAYBACK)
                .build()
        } catch (_: Throwable) {
            castContext = null
            mediaRouter = null
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        emitDevices()
        emitState()
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isAvailable" -> result.success(castContext != null && mediaRouter != null)
            "startDiscovery" -> {
                startScan()
                result.success(listDevices())
            }
            "stopDiscovery" -> {
                stopScan()
                result.success(null)
            }
            "devices" -> result.success(listDevices())
            "castToDevice" -> castToDevice(call, result)
            "play" -> {
                currentClient()?.play()
                result.success(null)
            }
            "pause" -> {
                currentClient()?.pause()
                result.success(null)
            }
            "seek" -> {
                val posMs = (call.argument<Number>("positionMs")?.toLong() ?: 0L).coerceAtLeast(0L)
                currentClient()?.seek(
                    MediaSeekOptions.Builder().setPosition(posMs).build(),
                )
                result.success(null)
            }
            "stop" -> {
                currentClient()?.stop()
                castContext?.sessionManager?.endCurrentSession(true)
                result.success(null)
            }
            "disconnect" -> {
                castContext?.sessionManager?.endCurrentSession(true)
                result.success(null)
            }
            "status" -> result.success(currentStateMap())
            else -> result.notImplemented()
        }
    }

    private fun startScan() {
        val router = mediaRouter ?: return
        val sel = selector ?: return
        mainHandler.post {
            if (!scanning) {
                scanning = true
                router.addCallback(
                    sel,
                    routeCallback,
                    MediaRouter.CALLBACK_FLAG_PERFORM_ACTIVE_SCAN,
                )
            }
            emitDevices()
        }
    }

    private fun stopScan() {
        val router = mediaRouter ?: return
        mainHandler.post {
            if (scanning) {
                scanning = false
                router.removeCallback(routeCallback)
            }
        }
    }

    private fun listDevices(): List<Map<String, Any?>> {
        val router = mediaRouter ?: return emptyList()
        val sel = selector ?: return emptyList()
        return router.routes
            .filter { !it.isDefault && it.isEnabled && it.matchesSelector(sel) }
            .map { route ->
                mapOf(
                    "id" to route.id,
                    "name" to route.name,
                    "description" to (route.description ?: ""),
                    "isSelected" to route.isSelected,
                )
            }
    }

    private fun castToDevice(call: MethodCall, result: MethodChannel.Result) {
        val router = mediaRouter
        val routeId = call.argument<String>("deviceId")
        val url = call.argument<String>("url")
        if (router == null || castContext == null) {
            result.error("cast_unavailable", "Google Cast is unavailable on this device", null)
            return
        }
        if (routeId.isNullOrEmpty() || url.isNullOrEmpty()) {
            result.error("invalid_args", "Missing deviceId or url", null)
            return
        }

        val route = router.routes.firstOrNull { it.id == routeId }
        if (route == null) {
            result.error("route_not_found", "Selected Cast device is no longer available", null)
            return
        }

        val payload = mapOf(
            "url" to url,
            "title" to (call.argument<String>("title") ?: "TMovies"),
            "subtitle" to call.argument<String>("subtitle"),
            "posterUrl" to call.argument<String>("posterUrl"),
            "contentType" to call.argument<String>("contentType"),
            "positionMs" to (call.argument<Number>("positionMs")?.toLong() ?: 0L),
            "subtitleUrl" to call.argument<String>("subtitleUrl"),
        )

        mainHandler.post {
            val activeSession = castContext?.sessionManager?.currentCastSession
            if (activeSession != null && activeSession.isConnected && route.isSelected) {
                loadMediaOnSession(activeSession, payload, result)
                return@post
            }
            pendingLoad = payload
            pendingLoadResult = result
            router.selectRoute(route)
        }
    }

    private fun loadMediaOnSession(
        session: CastSession,
        payload: Map<String, Any?>,
        result: MethodChannel.Result?,
    ) {
        val client = session.remoteMediaClient
        if (client == null) {
            result?.error("no_client", "Cast remote media client not ready", null)
            return
        }
        val url = payload["url"] as? String ?: ""
        val title = payload["title"] as? String ?: "TMovies"
        val subtitle = payload["subtitle"] as? String
        val posterUrl = payload["posterUrl"] as? String
        val subUrl = payload["subtitleUrl"] as? String
        val positionMs = (payload["positionMs"] as? Long ?: 0L).coerceAtLeast(0L)
        val explicitType = payload["contentType"] as? String
        val contentType = when {
            !explicitType.isNullOrEmpty() -> explicitType
            url.contains(".m3u8", ignoreCase = true) -> "application/x-mpegURL"
            url.contains(".mpd", ignoreCase = true) -> "application/dash+xml"
            else -> "video/mp4"
        }

        val metadata = MediaMetadata(MediaMetadata.MEDIA_TYPE_MOVIE).apply {
            putString(MediaMetadata.KEY_TITLE, title)
            if (!subtitle.isNullOrEmpty()) {
                putString(MediaMetadata.KEY_SUBTITLE, subtitle)
            }
            if (!posterUrl.isNullOrEmpty()) {
                addImage(WebImage(Uri.parse(posterUrl)))
            }
        }

        val tracks = mutableListOf<MediaTrack>()
        if (!subUrl.isNullOrEmpty()) {
            tracks.add(
                MediaTrack.Builder(1L, MediaTrack.TYPE_TEXT)
                    .setName("Subtitles")
                    .setSubtype(MediaTrack.SUBTYPE_SUBTITLES)
                    .setContentId(subUrl)
                    .setContentType("text/vtt")
                    .setLanguage("en")
                    .build(),
            )
        }

        val mediaInfo = MediaInfo.Builder(url)
            .setStreamType(MediaInfo.STREAM_TYPE_BUFFERED)
            .setContentType(contentType)
            .setMetadata(metadata)
            .apply {
                if (tracks.isNotEmpty()) setMediaTracks(tracks)
            }
            .build()

        val loadReq = MediaLoadRequestData.Builder()
            .setMediaInfo(mediaInfo)
            .setAutoplay(true)
            .setCurrentTime(positionMs)
            .apply {
                if (tracks.isNotEmpty()) setActiveTrackIds(longArrayOf(1L))
            }
            .build()

        client.load(loadReq).setResultCallback { loadResult ->
            if (loadResult.status.isSuccess) {
                result?.success(true)
            } else {
                result?.error(
                    "cast_load_failed",
                    loadResult.status.statusMessage ?: "Failed to load media on Cast device",
                    null,
                )
            }
            emitState()
        }
    }

    private fun currentClient(): RemoteMediaClient? =
        castContext?.sessionManager?.currentCastSession?.remoteMediaClient

    private fun currentStateMap(): Map<String, Any?> {
        val session = castContext?.sessionManager?.currentCastSession
        val client = session?.remoteMediaClient
        val status = client?.mediaStatus
        val playerState = status?.playerState ?: MediaStatus.PLAYER_STATE_IDLE
        return mapOf(
            "connected" to (session != null && session.isConnected),
            "deviceName" to (session?.castDevice?.friendlyName ?: ""),
            "playing" to (playerState == MediaStatus.PLAYER_STATE_PLAYING),
            "buffering" to (playerState == MediaStatus.PLAYER_STATE_BUFFERING),
            "positionMs" to (client?.approximateStreamPosition ?: 0L),
            "durationMs" to (client?.streamDuration ?: 0L),
        )
    }

    private fun emitDevices() {
        mainHandler.post {
            eventSink?.success(
                mapOf(
                    "type" to "devices",
                    "devices" to listDevices(),
                ),
            )
        }
    }

    private fun emitState() {
        mainHandler.post {
            eventSink?.success(
                mapOf(
                    "type" to "state",
                    "state" to currentStateMap(),
                ),
            )
        }
    }

    fun dispose() {
        stopScan()
        try {
            castContext?.sessionManager?.currentCastSession?.remoteMediaClient
                ?.unregisterCallback(clientCallback)
            castContext?.sessionManager?.removeSessionManagerListener(
                sessionListener,
                CastSession::class.java,
            )
        } catch (_: Throwable) {
        }
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
    }
}
