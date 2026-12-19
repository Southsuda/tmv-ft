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
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.SeekParameters
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.trackselection.AdaptiveTrackSelection
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.upstream.DefaultLoadErrorHandlingPolicy
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import java.io.File
import kotlin.math.max
import kotlin.math.roundToLong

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

    private val appContext: Context = context

    private val channel = MethodChannel(messenger, "tmovies/media3/$viewId")
    private val handler = Handler(Looper.getMainLooper())
    private val trackSelector = DefaultTrackSelector(
        context,
        AdaptiveTrackSelection.Factory(
            /* minDurationForQualityIncreaseMs = */ 25_000,
            /* maxDurationForQualityDecreaseMs = */ 25_000,
            /* minDurationToRetainAfterDiscardMs = */ 25_000,
            /* bandwidthFraction = */ 0.80f,
        ),
    )
    private val playerView: PlayerView
    private val player: ExoPlayer
    private var disposed = false
    private var lastVideoWidth = 0
    private var lastVideoHeight = 0
    private var lastError: String? = null
    private var pendingResumeMs: Long = 0L
    private var pendingResumeAttempts: Int = 0

    // Duration of the stream the saved position came from. The resume target
    // is expressed in that stream's timeline, so native either fraction-
    // scales it into this source's timeline (different cut) or refuses to
    // seek at all (implausible/too-short source) — mirroring Dart's
    // adjustedResumeTargetMs in core/resume_guard.dart.
    private var pendingStoredDurationMs: Long = 0L

    // Real decode stats. Without these the TV gives no way to tell "the box
    // dropped frames" from "the network starved it" — and there is no adb on
    // that box, so the numbers have to reach the on-screen status line.
    private var droppedFrames = 0
    private var decoderName: String? = null
    private var isHdrContent = false
    private var cachedTracksMap: Map<String, Any?> = mapOf(
        "audioTracks" to emptyList<Map<String, Any?>>(),
        "subtitleTracks" to emptyList<Map<String, Any?>>(),
        "selectedAudioId" to null,
        "selectedSubtitleId" to null,
    )

    private companion object {
        const val TAG = "TMoviesMedia3"
        const val UA = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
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
            this@Media3PlayerView.decoderName = decoderName
            Log.i(TAG, "video decoder=$decoderName")
        }

        override fun onDroppedVideoFrames(
            eventTime: AnalyticsListener.EventTime,
            droppedFrames: Int,
            elapsedMs: Long,
        ) {
            // Cumulative since the renderer started, which is what the status
            // line wants (a per-second rate hides short stalls).
            this@Media3PlayerView.droppedFrames = droppedFrames
        }

        override fun onVideoSizeChanged(
            eventTime: AnalyticsListener.EventTime,
            videoSize: androidx.media3.common.VideoSize,
        ) {
            if (videoSize.width > 0 && videoSize.height > 0) {
                lastVideoWidth = videoSize.width
                lastVideoHeight = videoSize.height
            }
        }
    }

    init {
        val renderers = DefaultRenderersFactory(context).setEnableDecoderFallback(true)
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(
                /* minBufferMs = */ 60_000,
                /* maxBufferMs = */ 120_000,
                /* bufferForPlaybackMs = */ 2_500,
                /* bufferForPlaybackAfterRebufferMs = */ 10_000,
            )
            .setTargetBufferBytes(128 * 1024 * 1024)
            .setPrioritizeTimeOverSizeThresholds(true)
            .setBackBuffer(15_000, true)
            .build()
        player = ExoPlayer.Builder(context, renderers)
            .setTrackSelector(trackSelector)
            .setLoadControl(loadControl)
            .build()
            .apply {
                setSeekParameters(SeekParameters.EXACT)
                setAudioAttributes(
                    androidx.media3.common.AudioAttributes.DEFAULT,
                    true,
                )
                // 24p on a 60 Hz TV output is 3:2 judder, which reads exactly
                // like "dropped frames". Ask the box to switch the panel to the
                // content rate when it can do it seamlessly (most Amlogic boxes
                // can), and never insist when it cannot.
                try {
                    setVideoChangeFrameRateStrategy(
                        C.VIDEO_CHANGE_FRAME_RATE_STRATEGY_ONLY_IF_SEAMLESS
                    )
                } catch (t: Throwable) {
                    Log.w(TAG, "frame-rate strategy unavailable: ${t.message}")
                }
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
            trackSelector.buildUponParameters()
                .setPreferredAudioLanguage("en")
                .setAllowVideoNonSeamlessAdaptiveness(false)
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
                "setQuality" -> {
                    val height = call.argument<Number>("height")?.toInt()
                    val params = trackSelector.buildUponParameters()
                    if (height == null || height <= 0) {
                        params.clearVideoSizeConstraints()
                    } else {
                        // Exact height band: ExoPlayer then only picks
                        // renditions of that height, however the network
                        // changes.
                        params.setMaxVideoSize(height, height)
                            .setMinVideoSize(0, height)
                    }
                    trackSelector.setParameters(params)
                    result.success(null)
                }
                "open" -> {
                    val path = call.argument<String>("path") ?: ""
                    val startAt = call.argument<Number>("startAtMs")?.toLong() ?: 0L
                    val autoplay = call.argument<Boolean>("play") ?: true
                    if (path.isEmpty()) {
                        result.error("invalid_path", "Path was empty", null)
                        return
                    }
                    pendingResumeMs = if (startAt > 5000L) startAt else 0L
                    pendingResumeAttempts = 0
                    pendingStoredDurationMs =
                        call.argument<Number>("storedDurationMs")?.toLong() ?: 0L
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
                    // http(s) streams need a network data source and — for the
                    // providers we scrape — their own Referer/Origin; without
                    // those the CDN answers 403 and the row looks "broken".
                    val isHttp = path.startsWith("http://") ||
                        path.startsWith("https://")
                    val currentHeaders = mutableMapOf<String, String>()
                    val itemBuilder = MediaItem.Builder()
                    if (isHttp) {
                        val requestHeaders = currentHeaders
                        // MethodChannel hands back Map<Object?, Object?>; a
                        // Map<String, String> cast throws at runtime.
                        val rawHeaders = call.argument<Map<*, *>>("headers")
                        rawHeaders?.forEach { (k, v) ->
                            val key = k as? String ?: return@forEach
                            val value = v as? String ?: return@forEach
                            requestHeaders[key] = value
                        }
                        if (requestHeaders.keys.none { it.equals("User-Agent", true) }) {
                            requestHeaders["User-Agent"] = UA
                        }
                        itemBuilder.setUri(Uri.parse(path))
                    } else {
                        itemBuilder.setUri(Uri.fromFile(File(path)))
                    }
                    if (subtitles.isNotEmpty()) {
                        itemBuilder.setSubtitleConfigurations(subtitles)
                    }
                    lastError = null
                    val item = itemBuilder.build()
                    // Progressive / HLS / DASH chosen from the URL. `setMediaItem`
                    // would need a media-source factory, and ExoPlayer 1.5 no
                    // longer exposes `setMediaSourceFactory` on the instance.
                    val clean = path.substringBefore('?').lowercase()
                    val mimeType = call.argument<String>("mimeType")?.lowercase() ?: ""
                    val httpFactory = OkHttpDataSource.Factory(TMoviesDnsResolver.videoHttpClient)
                        .setDefaultRequestProperties(currentHeaders)
                    val dataSourceFactory = if (isHttp) {
                        DefaultDataSource.Factory(appContext, httpFactory)
                    } else {
                        DefaultDataSource.Factory(appContext)
                    }
                    val loadErrorPolicy = DefaultLoadErrorHandlingPolicy(4)
                    val source = when {
                        isHttp && (clean.endsWith(".m3u8") ||
                            mimeType == "application/x-mpegurl" ||
                            mimeType == "application/vnd.apple.mpegurl") ->
                            androidx.media3.exoplayer.hls.HlsMediaSource
                                .Factory(dataSourceFactory)
                                .setLoadErrorHandlingPolicy(loadErrorPolicy)
                                .setAllowChunklessPreparation(true)
                                .createMediaSource(item)
                        isHttp && (clean.endsWith(".mpd") ||
                            mimeType == "application/dash+xml") ->
                            androidx.media3.exoplayer.dash.DashMediaSource
                                .Factory(dataSourceFactory)
                                .setLoadErrorHandlingPolicy(loadErrorPolicy)
                                .createMediaSource(item)
                        else ->
                            androidx.media3.exoplayer.source.ProgressiveMediaSource
                                .Factory(dataSourceFactory)
                                .createMediaSource(item)
                    }
                    Log.i(TAG, "open mimeType=$mimeType isHttp=$isHttp startAt=${startAt}ms")
                    isHdrContent = false
                    cachedTracksMap = tracksMap()
                    player.setMediaSource(source, startAt.coerceAtLeast(0L))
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
                    pendingResumeMs = 0L
                    pendingResumeAttempts = 0
                    pendingStoredDurationMs = 0L
                    val ms = call.argument<Number>("positionMs")?.toLong() ?: 0L
                    player.seekTo(ms.coerceAtLeast(0L))
                    sendEvent()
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
        val tracks = cachedTracksMap
        val map = mutableMapOf<String, Any?>(
            "positionMs" to position.coerceAtLeast(0L),
            "durationMs" to if (duration == C.TIME_UNSET) 0L else duration,
            "bufferedPositionMs" to player.bufferedPosition.coerceAtLeast(0L),
            "buffering" to (player.playbackState == Player.STATE_BUFFERING),
            "playing" to player.isPlaying,
            "completed" to (player.playbackState == Player.STATE_ENDED),
            "videoWidth" to lastVideoWidth.takeIf { it > 0 },
            "videoHeight" to lastVideoHeight.takeIf { it > 0 },
            "isHdr" to isHdrContent,
            "droppedFrames" to droppedFrames,
            "decoder" to decoderName,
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
        if (playbackState == Player.STATE_READY || playbackState == Player.STATE_ENDED) {
            Log.i(TAG, "state=$playbackState pos=${player.currentPosition}ms dur=${player.duration}ms")
        }
        if (playbackState == Player.STATE_READY && pendingResumeMs > 0L) {
            val dur = player.duration
            val durKnown = dur != C.TIME_UNSET && dur > 0L
            var target = pendingResumeMs
            var refuse = false
            if (durKnown) {
                // Duration strictness, once per resume (the adjusted target
                // is written back so retries stay stable): scale into this
                // source's timeline when it is plausibly a different cut,
                // refuse implausible durations, and never seek into the
                // last seconds — landing there "completes" the title.
                if (pendingStoredDurationMs > 0L && pendingResumeAttempts == 0) {
                    val ratio = dur.toDouble() / pendingStoredDurationMs.toDouble()
                    when {
                        ratio < 0.5 || ratio > 2.0 -> {
                            Log.w(
                                TAG,
                                "resume refused: source duration ${dur}ms is implausible " +
                                    "vs stored ${pendingStoredDurationMs}ms (ratio $ratio)"
                            )
                            refuse = true
                        }
                        ratio < 0.97 || ratio > 1.03 -> {
                            target = (target * ratio).roundToLong()
                            pendingResumeMs = target
                            Log.i(TAG, "resume target fraction-scaled to ${target}ms (ratio $ratio)")
                        }
                    }
                }
                if (!refuse && target >= dur - 5000L) {
                    Log.w(
                        TAG,
                        "resume refused: target ${target}ms is at/beyond end of " +
                            "${dur}ms source — not seeking into the ending"
                    )
                    refuse = true
                }
            }
            if (refuse) {
                pendingResumeMs = 0L
                pendingResumeAttempts = 0
                pendingStoredDurationMs = 0L
            } else {
                // Two-sided landing window when the duration is known: a
                // playhead at the stream's end is not a landing on the
                // target. Overshoot allowance mirrors Dart's controller
                // (a keyframe window, at least 10 s).
                val overshoot = if (durKnown) max(10_000L, dur / 100L) else Long.MAX_VALUE
                val landed = player.currentPosition >= (target - 12_000L).coerceAtLeast(0L) &&
                    player.currentPosition <= target + overshoot
                if (landed) {
                    // Landed — only now is the resume done.
                    pendingResumeMs = 0L
                    pendingResumeAttempts = 0
                    pendingStoredDurationMs = 0L
                } else if (pendingResumeAttempts < 3) {
                    // The old code cleared the target before seeking, so a seek
                    // that didn't land (HLS) was never retried and playback
                    // silently continued from ~0. Keep the target and re-seek
                    // on each READY until it lands or attempts run out.
                    pendingResumeAttempts++
                    if (player.isCurrentMediaItemSeekable && target > 0L) {
                        Log.i(
                            TAG,
                            "resume seek attempt $pendingResumeAttempts to ${target}ms " +
                                "(was ${player.currentPosition}ms)"
                        )
                        player.seekTo(target)
                    }
                } else {
                    Log.w(TAG, "resume seek to ${target}ms never landed — starting from ${player.currentPosition}ms")
                    pendingResumeMs = 0L
                    pendingResumeAttempts = 0
                    pendingStoredDurationMs = 0L
                }
            }
        }
        sendEvent()
    }

    override fun onIsPlayingChanged(isPlaying: Boolean) {
        sendEvent()
    }

    override fun onTracksChanged(tracks: Tracks) {
        logVideoTracks(tracks)
        cachedTracksMap = tracksMap()
        sendEvent()
    }

    /// HDR10 is `colorTransfer=ST2084` + `hdrStaticInfo`; HLG is `TRANSFER_HLG`.
    /// Logging it separates "this file is SDR" from "this file is HDR and the
    /// surface is throwing the metadata away" — the bug this view was rebuilt
    /// for.
    private fun logVideoTracks(tracks: Tracks) {
        try {
            var hdr = false
            for (group in tracks.groups) {
                if (group.type != C.TRACK_TYPE_VIDEO) continue
                for (i in 0 until group.length) {
                    val f = group.getTrackFormat(i)
                    val ci = f.colorInfo
                    val ct = ci?.colorTransfer
                    if (ct == C.COLOR_TRANSFER_ST2084 || ct == C.COLOR_TRANSFER_HLG) {
                        hdr = true
                    }
                    Log.i(
                        TAG,
                        "video codecs=${f.codecs} ${f.width}x${f.height}" +
                            " colorSpace=${ci?.colorSpace}" +
                            " colorTransfer=$ct" +
                            " hdrStatic=${ci?.hdrStaticInfo != null}",
                    )
                }
            }
            isHdrContent = hdr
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
        // R8 strips PlaybackException messages to "Source error" — the cause
        // chain (HTTP status, SSL, DNS) is the only useful part, so log it
        // whole and surface the stable error code to Dart.
        Log.e(TAG, "playback error code=${error.errorCodeName} msg=${error.message}", error)
        var cause = error.cause
        var depth = 0
        while (cause != null && depth < 6) {
            Log.e(TAG, "  cause[$depth]=${cause.javaClass.name}: ${cause.message}", cause)
            cause = cause.cause
            depth++
        }
        lastError = "${error.errorCodeName}: ${error.message ?: "playback error"}"
        sendEvent()
    }
}
