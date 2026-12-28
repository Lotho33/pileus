package com.lotho33.pileus

import android.app.ActivityManager
import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.content.pm.PackageManager
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.os.Build
import android.os.Bundle
import android.view.Display
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "pileus/device"
    private var screenReaders: ScreenReaderGate? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (isTv()) screenReaders = ScreenReaderGate(this) { flutterEngine }.also { it.start() }
    }

    override fun onResume() {
        super.onResume()
        screenReaders?.recheck()
    }

    override fun onDestroy() {
        screenReaders?.stop()
        screenReaders = null
        super.onDestroy()
    }

    // The phone's engine outlives the activity while audio plays
    // (AudioHost.kt, one per flavor).
    override fun provideFlutterEngine(context: Context): FlutterEngine? =
        AudioHost.provideEngine(context)

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        super.cleanUpFlutterEngine(flutterEngine)
        AudioHost.onCleanUp()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        AudioHost.beforePlugins(flutterEngine)
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getProfile" -> result.success(deviceProfile())
                    // What this device can play (video_caps.dart → the
                    // x-client-caps header): a media server sends the
                    // original only if the screen and decoder can take it.
                    "getVideoCaps" -> result.success(videoCaps())
                    // Remote control from a phone (remote_receiver.dart): a
                    // key pressed on the app's own window, down then up —
                    // the same path as the TV remote's, focus and Back
                    // included. Only this app's window: no permission needed.
                    "pressKey" -> {
                        val code = (call.argument<Int>("code") ?: 0)
                        if (code <= 0) {
                            result.success(false)
                        } else {
                            val now = android.os.SystemClock.uptimeMillis()
                            dispatchKeyEvent(android.view.KeyEvent(now, now, android.view.KeyEvent.ACTION_DOWN, code, 0))
                            dispatchKeyEvent(android.view.KeyEvent(now, android.os.SystemClock.uptimeMillis(), android.view.KeyEvent.ACTION_UP, code, 0))
                            result.success(true)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // Android TV home screen "Watch Next" row (no-op in the mobile flavor).
        WatchNext.register(flutterEngine, this)
        WatchNext.onIntent(intent, notify = false)
        // Picture-in-picture for the phone player (no-op in the TV flavor).
        Pip.register(flutterEngine, this)
        // The microphone in the search screens (both flavors).
        VoiceSearch.register(flutterEngine, this)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (VoiceSearch.onActivityResult(requestCode, resultCode, data)) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        if (VoiceSearch.onRequestPermissionsResult(requestCode, grantResults)) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        Pip.onUserLeaveHint(this)
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        Pip.onModeChanged(isInPictureInPictureMode)
    }

    // singleTop: a Watch Next card opened while Pileus is already running.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        WatchNext.onIntent(intent, notify = true)
    }

    // Coarse hardware description for main.dart's weak-device auto-detect
    // (auto-enables "hardware modesto" on boxes that can't sustain 1080p
    // video + Flutter compositing — Amlogic S905W/X etc.). Everything here
    // is best-effort: any field may come back null/0.
    // hdr: the screen reports HDR10. hevc: a hardware HEVC Main10 decoder
    // (the software one can't keep up with a 10-bit film). maxHeight: the
    // screen's tallest mode, short side (a phone held either way). Each part
    // falls back to "no" on any error.
    private fun videoCaps(): Map<String, Any> {
        var hdr = false
        var maxHeight = 0
        try {
            val d: Display? = if (Build.VERSION.SDK_INT >= 30) display
                else @Suppress("DEPRECATION") windowManager.defaultDisplay
            if (d != null) {
                if (Build.VERSION.SDK_INT >= 24) {
                    val types = d.hdrCapabilities?.supportedHdrTypes ?: IntArray(0)
                    hdr = types.contains(Display.HdrCapabilities.HDR_TYPE_HDR10)
                }
                if (Build.VERSION.SDK_INT >= 23) {
                    for (m in d.supportedModes) {
                        maxHeight = maxOf(maxHeight, minOf(m.physicalWidth, m.physicalHeight))
                    }
                }
            }
        } catch (_: Throwable) {
        }
        var hevc = false
        try {
            for (info in MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos) {
                if (info.isEncoder) continue
                if (info.supportedTypes.none { it.equals("video/hevc", ignoreCase = true) }) continue
                val software = if (Build.VERSION.SDK_INT >= 29) info.isSoftwareOnly
                    else info.name.startsWith("OMX.google.") || info.name.startsWith("c2.android.")
                if (software) continue
                val levels = info.getCapabilitiesForType("video/hevc").profileLevels
                if (levels.any { it.profile == MediaCodecInfo.CodecProfileLevel.HEVCProfileMain10 }) {
                    hevc = true
                    break
                }
            }
        } catch (_: Throwable) {
        }
        // Audio codecs with a decoder (a media server converts the others).
        val audio = mutableListOf("aac")
        try {
            val types = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
                .filter { !it.isEncoder }.flatMap { it.supportedTypes.toList() }
                .map { it.lowercase() }.toSet()
            if ("audio/ac3" in types) audio += "ac3"
            if ("audio/eac3" in types) audio += "eac3"
            if ("audio/mpeg" in types) audio += "mp3"
        } catch (_: Throwable) {
        }
        return mapOf("hdr" to hdr, "hevc" to hevc, "maxHeight" to maxHeight, "audio" to audio)
    }

    private fun deviceProfile(): Map<String, Any?> {
        val am = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val mem = ActivityManager.MemoryInfo()
        am?.getMemoryInfo(mem)
        val totalRamMb = if (mem.totalMem > 0) (mem.totalMem / (1024 * 1024)).toInt() else 0

        return mapOf(
            "hardware" to safe { Build.HARDWARE },
            "board" to safe { Build.BOARD },
            "socModel" to safe {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else null
            },
            "boardPlatform" to safe { systemProp("ro.board.platform") },
            "totalRamMb" to totalRamMb,
            "isLowRamDevice" to (am?.isLowRamDevice ?: false),
            "isTv" to isTv(),
        )
    }

    // Real device-class check (TV box vs. phone/tablet), not just "is
    // Android" — main.dart uses this to decide whether the system density
    // already normalizes the logical canvas (true on TV firmware only) or
    // whether it needs the same readability text-scale boost desktop/web
    // get. FEATURE_LEANBACK is Google's own recommended Android TV check
    // (also what Amazon's Fire TV declares); UiModeManager is queried too as
    // a backstop for a launcher/ROM that skips the feature flag.
    private fun isTv(): Boolean {
        val leanback = try {
            packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        } catch (_: Throwable) {
            false
        }
        val uiMode = try {
            val um = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
            um?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        } catch (_: Throwable) {
            false
        }
        return leanback || uiMode
    }

    private inline fun <T> safe(block: () -> T): T? = try {
        block()
    } catch (_: Throwable) {
        null
    }

    // ro.* props aren't in the public API; read them via the hidden
    // android.os.SystemProperties by reflection. Returns "" on any failure.
    private fun systemProp(key: String): String {
        return try {
            val cls = Class.forName("android.os.SystemProperties")
            val get = cls.getMethod("get", String::class.java)
            (get.invoke(null, key) as? String) ?: ""
        } catch (_: Throwable) {
            ""
        }
    }
}
