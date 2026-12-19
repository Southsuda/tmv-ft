package com.tmovies.tmovies_flutter

import android.app.UiModeManager
import android.os.Build
import android.content.Intent
import android.net.Uri
import androidx.core.content.FileProvider
import java.io.File
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    // pid of the TorrServer child process, when one is running. Android does not
    // reap a process's children when the process dies, so an engine started from
    // here would keep seeding after the app is gone.
    private var torrentPid: Int = 0
    private var castBridge: CastBridge? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        TMoviesDnsResolver.initFromPrefs(applicationContext)
        castBridge?.dispose()
        castBridge = CastBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        // Local-file playback uses Android Media3 (ExoPlayer) so 4K HDR gets
        // proper tone mapping and hardware direct rendering.
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "tmovies/media3",
            Media3ViewFactory(flutterEngine.dartExecutor.binaryMessenger),
        )
        // One channel, two questions Dart cannot answer for itself: where the
        // installer put the native libraries, and "kill this child if I go away".
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.tmovies.flutter/native")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "nativeLibraryDir" -> result.success(applicationInfo.nativeLibraryDir)
                    // The versionName in the manifest (from pubspec's `version:`).
                    "appVersion" -> result.success(
                        packageManager.getPackageInfo(packageName, 0).versionName
                    )
                    "registerTorrentPid" -> {
                        torrentPid = call.argument<Int>("pid") ?: 0
                        result.success(null)
                    }
                    "setCustomDns" -> {
                        val provider = call.argument<String>("provider") ?: "System Default"
                        TMoviesDnsResolver.setProvider(provider)
                        result.success(null)
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path == null) {
                            result.error("invalid_path", "Path was null", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val file = File(path)
                            val uri: Uri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                file
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("install_error", e.message, null)
                        }
                    }
                    "openExternalPlayer" -> {
                        val url = call.argument<String>("url")
                        val title = call.argument<String>("title")
                        val pkg = call.argument<String>("package")
                        if (url.isNullOrEmpty()) {
                            result.error("invalid_url", "URL was empty or null", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val uri = Uri.parse(url)
                            // Use video/* which is the universal MIME type recognized by Just Player (com.brouken.player),
                            // VLC, MX Player, Nova Video Player, and all media players.
                            val mimeType = if (url.contains(".mpd", ignoreCase = true)) "application/dash+xml" else "video/*"
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, mimeType)
                                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION
                                if (!title.isNullOrEmpty()) {
                                    putExtra("title", title)
                                }
                                if (!pkg.isNullOrEmpty()) {
                                    setPackage(pkg)
                                }
                            }
                            if (!pkg.isNullOrEmpty()) {
                                startActivity(intent)
                            } else {
                                val chooser = Intent.createChooser(intent, "Play with...").apply {
                                    flags = Intent.FLAG_ACTIVITY_NEW_TASK
                                }
                                startActivity(chooser)
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("launch_error", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // Display refresh rate: pin the window to the fastest display mode
        // (90/120Hz) while enabled, release it when disabled.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tmovies/display")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "displayInfo" -> {
                        val display = window.windowManager.defaultDisplay
                        var maxRate = 0f
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            for (mode in display.supportedModes) {
                                if (mode.refreshRate > maxRate) maxRate = mode.refreshRate
                            }
                        }
                        result.success(mapOf(
                            "maxRate" to maxRate.toDouble(),
                            "currentRate" to display.refreshRate.toDouble()
                        ))
                    }
                    "setVideoRefreshRate" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            val display = window.windowManager.defaultDisplay
                            val current = display.mode
                            var best: android.view.Display.Mode? = null
                            var bestDelta = Float.MAX_VALUE
                            // Keep the current resolution: 24p needs 120Hz for
                            // a clean 5:5 cadence, but switching to a lower-res
                            // 120Hz mode would make the video blurry.
                            for (mode in display.supportedModes) {
                                if (mode.physicalWidth != current.physicalWidth ||
                                    mode.physicalHeight != current.physicalHeight
                                ) continue
                                val delta = Math.abs(mode.refreshRate - 120f)
                                if (delta < bestDelta) {
                                    bestDelta = delta
                                    best = mode
                                }
                            }
                            if (best == null) {
                                for (mode in display.supportedModes) {
                                    val delta = Math.abs(mode.refreshRate - 120f)
                                    if (delta < bestDelta) {
                                        bestDelta = delta
                                        best = mode
                                    }
                                }
                            }
                            if (best != null && bestDelta < 1f) {
                                val attrs = window.attributes
                                attrs.preferredDisplayModeId = best.modeId
                                attrs.preferredRefreshRate = best.refreshRate
                                window.attributes = attrs
                            }
                        }
                        result.success(mapOf(
                            "rate" to window.windowManager.defaultDisplay.refreshRate.toDouble()
                        ))
                    }
                    "setHdrColorMode" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            runOnUiThread {
                                window.colorMode = if (enabled) {
                                    android.content.pm.ActivityInfo.COLOR_MODE_HDR
                                } else {
                                    android.content.pm.ActivityInfo.COLOR_MODE_DEFAULT
                                }
                            }
                        }
                        result.success(null)
                    }
                    "restoreVideoRefreshRate" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            val attrs = window.attributes
                            attrs.preferredDisplayModeId = 0
                            attrs.preferredRefreshRate = 0f
                            window.attributes = attrs
                        }
                        result.success(mapOf(
                            "rate" to window.windowManager.defaultDisplay.refreshRate.toDouble()
                        ))
                    }
                    "setHighRefreshRate" -> {
                        val enabled = call.argument<Boolean>("enabled") ?: false
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            val display = window.windowManager.defaultDisplay
                            if (enabled) {
                                var bestMode: android.view.Display.Mode? = null
                                var bestRate = 0f
                                for (mode in display.supportedModes) {
                                    if (mode.refreshRate > bestRate) {
                                        bestRate = mode.refreshRate
                                        bestMode = mode
                                    }
                                }
                                val attrs = window.attributes
                                if (bestMode != null) {
                                    attrs.preferredDisplayModeId = bestMode.modeId
                                    attrs.preferredRefreshRate = bestRate
                                    window.attributes = attrs
                                }
                                // (frame-rate category hint needs API 26+ hidden
                                // calls; the preferred-mode pin above is the
                                // public mechanism and is enough.)
                            } else {
                                val attrs = window.attributes
                                attrs.preferredRefreshRate = 0f
                                window.attributes = attrs

                            }
                        }
                        val now = window.windowManager.defaultDisplay.refreshRate
                        result.success(mapOf("rate" to now.toDouble()))
                    }
                    "getBrightness" -> {
                        var b = window.attributes.screenBrightness
                        if (b < 0f) {
                            b = try {
                                val sys = android.provider.Settings.System.getInt(
                                    contentResolver,
                                    android.provider.Settings.System.SCREEN_BRIGHTNESS
                                )
                                (sys / 255f).coerceIn(0.05f, 1.0f)
                            } catch (_: Exception) {
                                0.5f
                            }
                        }
                        result.success(b.toDouble())
                    }
                    "setBrightness" -> {
                        val b = call.argument<Double>("brightness") ?: 0.5
                        runOnUiThread {
                            val attrs = window.attributes
                            attrs.screenBrightness = b.toFloat().coerceIn(0.01f, 1.0f)
                            window.attributes = attrs
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // Background download foreground service controller
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tmovies/download_service")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startService" -> {
                        val title = call.argument<String>("title") ?: "Downloading..."
                        val intent = Intent(this, DownloadForegroundService::class.java).apply {
                            action = DownloadForegroundService.ACTION_START
                            putExtra(DownloadForegroundService.EXTRA_TITLE, title)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(true)
                    }
                    "updateProgress" -> {
                        val title = call.argument<String>("title") ?: "Downloading..."
                        val progress = call.argument<Int>("progress") ?: 0
                        val speed = call.argument<String>("speed") ?: ""
                        val downloaded = call.argument<String>("downloaded") ?: ""
                        val total = call.argument<String>("total") ?: ""

                        val intent = Intent(this, DownloadForegroundService::class.java).apply {
                            action = DownloadForegroundService.ACTION_UPDATE
                            putExtra(DownloadForegroundService.EXTRA_TITLE, title)
                            putExtra(DownloadForegroundService.EXTRA_PROGRESS, progress)
                            putExtra(DownloadForegroundService.EXTRA_SPEED, speed)
                            putExtra(DownloadForegroundService.EXTRA_DOWNLOADED, downloaded)
                            putExtra(DownloadForegroundService.EXTRA_TOTAL, total)
                        }
                        startService(intent)
                        result.success(true)
                    }
                    "stopService" -> {
                        val completed = call.argument<Boolean>("completed") ?: false
                        val title = call.argument<String>("title")
                        val intent = Intent(this, DownloadForegroundService::class.java).apply {
                            action = DownloadForegroundService.ACTION_STOP
                            putExtra(DownloadForegroundService.EXTRA_COMPLETED, completed)
                            putExtra(DownloadForegroundService.EXTRA_TITLE, title)
                        }
                        startService(intent)
                        result.success(true)
                    }
                    "requestNotificationPermission" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                            if (checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                                requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 101)
                            }
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        // Form factor + the one TV window flag. `hasSystemFeature(touchscreen)`
        // is useless here: the Google TV image advertises a touchscreen, so the
        // truth comes from UiModeManager and the leanback/television features.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "tmovies/tv")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "signals" -> {
                        val uiMode = getSystemService(UI_MODE_SERVICE) as? UiModeManager
                        val modeType = uiMode?.currentModeType
                            ?: (resources.configuration.uiMode and Configuration.UI_MODE_TYPE_MASK)
                        val pm = packageManager
                        val isTv = modeType == Configuration.UI_MODE_TYPE_TELEVISION ||
                                pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
                                pm.hasSystemFeature(PackageManager.FEATURE_TELEVISION)
                        if (isTv) {
                            runOnUiThread {
                                requestedOrientation = android.content.pm.ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
                            }
                        }
                        result.success(
                            mapOf(
                                "uiModeType" to modeType,
                                "hasLeanback" to pm.hasSystemFeature(PackageManager.FEATURE_LEANBACK),
                                "hasTelevision" to pm.hasSystemFeature(PackageManager.FEATURE_TELEVISION),
                                "isWatch" to pm.hasSystemFeature(PackageManager.FEATURE_WATCH),
                            )
                        )
                    }
                    "abi" -> {
                        // The torrent engine ships for one ABI only; the Dart
                        // side decides what to show from this.
                        result.success(
                            mapOf(
                                "abis" to Build.SUPPORTED_ABIS.toList(),
                                "primary" to (Build.SUPPORTED_ABIS.firstOrNull() ?: ""),
                            )
                        )
                    }
                    "keepScreenOn" -> {
                        val on = call.argument<Boolean>("on") ?: false
                        runOnUiThread {
                            if (on) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(null)
                    }
                    "lockLandscape" -> {
                        runOnUiThread {
                            requestedOrientation = android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        castBridge?.dispose()
        castBridge = null
        killTorrentEngine()
        super.onDestroy()
    }

    private fun killTorrentEngine() {
        val pid = torrentPid
        torrentPid = 0
        if (pid <= 0) return
        try {
            android.os.Process.killProcess(pid)
        } catch (_: Throwable) {
            try {
                Runtime.getRuntime().exec(arrayOf("kill", "-9", pid.toString())).waitFor()
            } catch (_: Throwable) {
            }
        }
    }
}
