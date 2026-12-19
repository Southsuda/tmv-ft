package com.tmovies.tmovies_flutter

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.LayoutInflater
import android.view.View
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.VideoSize
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File

class Media3ViewFactory(private val messenger: BinaryMessenger) :
    PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        val id = (params?.get("id") as? Number)?.toInt() ?: viewId
        // HDR mode swaps the whole output path: SurfaceView + native controller.
        val hdrSurface = params?.get("hdrSurface") == true
        return Media3PlayerView(context, messenger, id, hdrSurface)
    }
}

class Media3PlayerView(
    context: Context,
    messenger: BinaryMessenger,
    private val viewId: Int,
    private val hdrSurface: Boolean,
) : PlatformView, MethodChannel.MethodCallHandler, Player.Listener {

    private val channel = MethodChannel(messenger, "tmovies/media3/$viewId")
    private val handler = Handler(Looper.getMainLooper())
    private val trackSelector = DefaultTrackSelector(context)
    private val playerView: PlayerView
    private val player: ExoPlayer
    private var disposed = false
    private var lastVideoWidth = 0
    private var lastVideoHeight = 0
    private var lastError: String? = null

    private companion object {
        const val TAG = "TMoviesMedia3"
    }

    private val poller = object : Runnable {
        override fun run() {
            if (disposed) return
            sendEvent()
            handler.postDelayed(this, 250)
        }
    }

    /// Media3 logs the decoder that actually got picked; combined with the
    /// track's ColorInfo this separates "software decoder, SDR" from
    /// "hardware HDR10, lost on a texture surface".
    private val analytics = object : AnalyticsListener {
        override fun onVideoDecoderInitialized(
            eventTime: AnalyticsListener.EventTime,
            decoderName: String,
            initializedTimestampMs: Long,
            initializationDurationMs: Long,
        ) {
            Log.i(TAG, "video decoder=$decoderName")
        }
    }

    init {
        val renderers = DefaultRenderersFactory(context).setEnableDecoderFallback(true)
        player = ExoPlayer.Builder(context, renderers)
            .setTrackSelector(trackSelector)
            .build()
            .apply {
                setAudioAttributes(
                    androidx.media3.common.AudioAttributes.DEFAULT,
                    true,
                )
                playWhenReady = true
            }
        // SurfaceView + native controller when HDR is wanted; TextureView with
        // Flutter owning input otherwise. See the layout files for why.
        val layout = if (hdrSurface) {
            R.layout.media3_player_view_surface
        } else {
            R.layout.media3_player_view
        }
        playerView = LayoutInflater.from(context)
            .inflate(layout, null) as PlayerView
        playerView.player = player
        // Flutter always owns taps/D-pad and draws its own OSD. That works in
        // HDR mode too because MainActivity renders the engine surface with
        // alpha (TransparencyMode.transparent) *above* this SurfaceView, so the
        // film shows through and the OSD composites on top.
        playerView.isFocusable = false
        playerView.isFocusableInTouchMode = false
        playerView.isEnabled = false
        // Prefer the original English track; the file's default flag can point
        // at a dub (the Interstellar release defaults to Spanish).
        trackSelector.setParameters(
            trackSelector.buildUponParameters().setPreferredAudioLanguage("en")
        )
        channel.setMethodCallHandler(this)
        player.addListener(this)
        player.addAnalyticsListener(analytics)
        // `display` is null until the view is attached, so probe on attach.
        playerView.addOnAttachStateChangeListener(
            object : View.OnAttachStateChangeListener {
                override fun onViewAttachedToWindow(v: View) = logDisplayHdr()
                override fun onViewDetachedFromWindow(v: View) = Unit
            },
        )
        handler.post(poller)
    }

    /// HDR is a property of the output path, not of the decoder: the buffer
    /// reaches the display only through a real SurfaceView layer. These lines
    /// make that path auditable from logcat (`adb logcat -s TMoviesMedia3`).
    private fun logDisplayHdr() {
        try {
            val caps = playerView.display?.hdrCapabilities
            Log.i(
                TAG,
                "surface=${playerView.videoSurfaceView?.javaClass?.simpleName}" +
                    " display=${playerView.display?.name}" +
                    " hdrTypes=${caps?.supportedHdrTypes?.toList()}" +
                    " maxLum=${caps?.desiredMaxLuminance}" +
                    " maxAvgLum=${caps?.desiredMaxAverageLuminance}",
            )
        } catch (e: Exception) {
            Log.w(TAG, "hdr probe failed: ${e.message}")
        }
    }

    override fun getView(): View = playerView

    override fun dispose() {
        if (disposed) return
        disposed = true
        handler.removeCallbacksAndMessages(null)
        channel.setMethodCallHandler(null)
        player.removeListener(this)
        player.removeAnalyticsListener(analytics)
        player.release()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (disposed) {
            result.success(null)
            return
        }
        try {
            when (call.method) {
                "open" -> {
                    val path = call.argument<String>("path") ?: ""
                    val startAt = call.argument<Number>("startAtMs")?.toLong() ?: 0L
                    val autoplay = call.argument<Boolean>("play") ?: true
                    if (path.isEmpty()) {
                        result.error("invalid_path", "Path was empty", null)
                        return
                    }
                    val subtitles = mutableListOf<MediaItem.SubtitleConfiguration>()
                    val rawSubs = call.argument<List<*>>("subtitles") ?: emptyList<Any>()
                    for (raw in rawSubs) {
                        val map = raw as? Map<*, *> ?: continue
                        val subPath = map["path"] as? String ?: continue
                        val ext = subPath.substringAfterLast('.', "").lowercase()
                        val mime = when (ext) {
                            "vtt" -> MimeTypes.TEXT_VTT
                            "ass", "ssa" -> MimeTypes.TEXT_SSA
                            else -> MimeTypes.APPLICATION_SUBRIP
                        }
                        val builder = MediaItem.SubtitleConfiguration.Builder(
                            Uri.fromFile(File(subPath))
                        )
                            .setMimeType(mime)
                            .setLanguage(map["language"] as? String ?: "und")
                            .setLabel(
                                map["label"] as? String
                                    ?: subPath.substringAfterLast('/')
                            )
                        subtitles.add(builder.build())
                    }
                    val itemBuilder = MediaItem.Builder()
                        .setUri(Uri.fromFile(File(path)))
                    if (subtitles.isNotEmpty()) {
                        itemBuilder.setSubtitleConfigurations(subtitles)
                    }
                    lastError = null
                    player.setMediaItem(itemBuilder.build(), startAt.coerceAtLeast(0L))
                    player.prepare()
                    player.playWhenReady = autoplay
                    sendEvent()
                    result.success(null)
                }
                "play" -> {
                    player.play()
                    result.success(null)
                }
                "pause" -> {
                    player.pause()
                    result.success(null)
                }
                "seek" -> {
                    val ms = call.argument<Number>("positionMs")?.toLong() ?: 0L
                    player.seekTo(ms.coerceAtLeast(0L))
                    result.success(null)
                }
                "setRate" -> {
                    val rate = call.argument<Number>("rate")?.toFloat() ?: 1f
                    player.setPlaybackSpeed(rate)
                    result.success(null)
                }
                "selectAudio" -> {
                    val id = call.argument<String>("id")
                    if (id != null) selectTrack(C.TRACK_TYPE_AUDIO, id)
                    result.success(null)
                }
                "selectSubtitle" -> {
                    val id = call.argument<String>("id")
                    selectTrack(C.TRACK_TYPE_TEXT, id)
                    result.success(null)
                }
                "toggleControls" -> {
                    // Flutter owns the tap gesture (it is the layer that can see
                    // the whole screen), so it asks for the native controller
                    // instead of the PlayerView receiving the touch itself.
                    if (playerView.isControllerFullyVisible) {
                        playerView.hideController()
                    } else {
                        playerView.showController()
                    }
                    result.success(null)
                }
                "setSubtitleDelay" -> {
                    // ExoPlayer has no per-track text delay; kept as a no-op so
                    // the shared player UI can call it.
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("media3_error", e.message, null)
        }
    }

    private fun selectTrack(type: Int, id: String?) {
        val builder = trackSelector.buildUponParameters()
        if (id == null || id.isEmpty()) {
            if (type == C.TRACK_TYPE_TEXT) {
                builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
                    .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                trackSelector.setParameters(builder)
            }
            return
        }
        val parts = id.split(":")
        val groupIndex = parts.getOrNull(0)?.toIntOrNull() ?: return
        val trackIndex = parts.getOrNull(1)?.toIntOrNull() ?: return
        val groups = player.currentTracks.groups
        if (groupIndex !in groups.indices) return
        val group = groups[groupIndex]
        if (group.type != type) return
        if (trackIndex !in 0 until group.length) return
        if (type == C.TRACK_TYPE_TEXT) {
            builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
        }
        builder.setOverrideForType(
            TrackSelectionOverride(group.mediaTrackGroup, trackIndex)
        )
        trackSelector.setParameters(builder)
    }

    private fun labelFor(format: androidx.media3.common.Format): String {
        val label = format.label?.trim().orEmpty()
        val lang = format.language?.trim().orEmpty()
        return when {
            label.isNotEmpty() && lang.isNotEmpty() &&
                !label.lowercase().contains(lang.lowercase()) -> "$lang · $label"
            label.isNotEmpty() -> label
            lang.isNotEmpty() -> lang
            else -> "Track"
        }
    }

    private fun tracksMap(): Map<String, Any?> {
        val groups = player.currentTracks.groups
        val audio = mutableListOf<Map<String, Any?>>()
        val subtitles = mutableListOf<Map<String, Any?>>()
        var selectedAudio: String? = null
        var selectedSubtitle: String? = null
        for ((gi, group) in groups.withIndex()) {
            if (group.type != C.TRACK_TYPE_AUDIO &&
                group.type != C.TRACK_TYPE_TEXT
            ) continue
            for (ti in 0 until group.length) {
                val format = group.getTrackFormat(ti)
                val id = "$gi:$ti"
                val entry = mapOf(
                    "id" to id,
                    "label" to labelFor(format),
                    "language" to (format.language ?: ""),
                    "sourcePath" to (format.id ?: ""),
                )
                if (group.type == C.TRACK_TYPE_AUDIO) {
                    audio.add(entry)
                    if (group.isTrackSelected(ti)) selectedAudio = id
                } else {
                    subtitles.add(entry)
                    if (group.isTrackSelected(ti)) selectedSubtitle = id
                }
            }
        }
        return mapOf(
            "audioTracks" to audio,
            "subtitleTracks" to subtitles,
            "selectedAudioId" to selectedAudio,
            "selectedSubtitleId" to selectedSubtitle,
        )
    }

    private fun sendEvent() {
        if (disposed) return
        val duration = player.duration
        val position = player.currentPosition
        val tracks = tracksMap()
        val map = mutableMapOf<String, Any?>(
            "positionMs" to position.coerceAtLeast(0L),
            "durationMs" to if (duration == C.TIME_UNSET) 0L else duration,
            "buffering" to (player.playbackState == Player.STATE_BUFFERING),
            "playing" to player.isPlaying,
            "completed" to (player.playbackState == Player.STATE_ENDED),
            "videoWidth" to lastVideoWidth.takeIf { it > 0 },
            "videoHeight" to lastVideoHeight.takeIf { it > 0 },
            "error" to lastError,
        )
        if (hdrSurface) {
            // Dart mirrors this to stop intercepting taps while the native
            // controller is on screen (its seek bar needs real touches).
            map["controlsVisible"] = playerView.isControllerFullyVisible
        }
        map.putAll(tracks)
        channel.invokeMethod("event", map)
    }

    override fun onPlaybackStateChanged(playbackState: Int) {
        sendEvent()
    }

    override fun onIsPlayingChanged(isPlaying: Boolean) {
        sendEvent()
    }

    override fun onTracksChanged(tracks: Tracks) {
        logVideoTracks(tracks)
        sendEvent()
    }

    /// HDR10 is `colorTransfer=ST2084` + `hdrStaticInfo`; HLG is `TRANSFER_HLG`.
    /// Logging it separates "this file is SDR" from "this file is HDR and the
    /// surface is throwing the metadata away" — the bug this view was rebuilt
    /// for.
    private fun logVideoTracks(tracks: Tracks) {
        try {
            for (group in tracks.groups) {
                if (group.type != C.TRACK_TYPE_VIDEO) continue
                for (i in 0 until group.length) {
                    val f = group.getTrackFormat(i)
                    val ci = f.colorInfo
                    Log.i(
                        TAG,
                        "video codecs=${f.codecs} ${f.width}x${f.height}" +
                            " colorSpace=${ci?.colorSpace}" +
                            " colorTransfer=${ci?.colorTransfer}" +
                            " hdrStatic=${ci?.hdrStaticInfo != null}",
                    )
                }
            }
        } catch (e: Exception) {
            Log.w(TAG, "track log failed: ${e.message}")
        }
    }

    override fun onVideoSizeChanged(videoSize: VideoSize) {
        lastVideoWidth = videoSize.width
        lastVideoHeight = videoSize.height
        sendEvent()
    }

    override fun onPlayerError(error: PlaybackException) {
        lastError = error.message ?: error.errorCodeName
        sendEvent()
    }
}
