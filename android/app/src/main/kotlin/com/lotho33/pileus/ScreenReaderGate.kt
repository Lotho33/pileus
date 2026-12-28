package com.lotho33.pileus

import android.accessibilityservice.AccessibilityServiceInfo
import android.app.Activity
import android.content.ComponentName
import android.content.Context
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.accessibility.AccessibilityManager
import io.flutter.embedding.engine.FlutterEngine

/**
 * On a TV, Flutter describes the screen (its semantics tree) only for
 * someone who can read it.
 *
 * Flutter turns that on as soon as any accessibility service is on, one that
 * only filters the remote's keys included (a launcher that takes over the
 * Home button): about 7 ms a frame on a weak box, for nobody. Whenever in
 * doubt it stays on: a real reader (TalkBack, VoiceView) must never find the
 * screen empty.
 */
class ScreenReaderGate(private val activity: Activity, private val engine: () -> FlutterEngine?) {
    private val manager =
        activity.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager
    private val handler = Handler(Looper.getMainLooper())
    private val check = Runnable { apply() }

    // Flutter's own bridge listens too, and turns the semantics on with any
    // service. The listeners of one change are all queued together, in no set
    // order: queued once more, ours has the last word.
    private val onState = AccessibilityManager.AccessibilityStateChangeListener { recheck() }
    private val onTouch = AccessibilityManager.TouchExplorationStateChangeListener { recheck() }

    // A reader turned on beside a service already on changes no state: only
    // the list of the services on says so.
    private val onServices = object : ContentObserver(handler) {
        override fun onChange(selfChange: Boolean) = recheck()
    }

    /** Once the FlutterView is attached: its bridge has had its say. */
    fun start() {
        val m = manager ?: return
        m.addAccessibilityStateChangeListener(onState)
        m.addTouchExplorationStateChangeListener(onTouch)
        try {
            activity.contentResolver.registerContentObserver(
                Settings.Secure.getUriFor(Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES),
                false, onServices)
        } catch (_: Throwable) {
        }
        apply()
    }

    fun stop() {
        handler.removeCallbacks(check)
        manager?.removeAccessibilityStateChangeListener(onState)
        manager?.removeTouchExplorationStateChangeListener(onTouch)
        activity.contentResolver.unregisterContentObserver(onServices)
    }

    fun recheck() {
        handler.removeCallbacks(check)
        handler.post(check)
    }

    private fun apply() {
        val m = manager ?: return
        engine()?.renderer?.setSemanticsEnabled(m.isEnabled && someoneReads(m))
    }

    private fun someoneReads(m: AccessibilityManager): Boolean = try {
        // The setting names a service as soon as it is turned on, the list of
        // the running ones only once it is up.
        val named = (Settings.Secure.getString(
            activity.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES) ?: "")
            .split(':').mapNotNull { ComponentName.unflattenFromString(it) }
        val running = m.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
        val known = (m.installedAccessibilityServiceList + running)
            .associateBy { ComponentName.unflattenFromString(it.id) }
        m.isTouchExplorationEnabled ||
            // On, and by none of these: a test tool, or a service kept from us.
            (named.isEmpty() && running.isEmpty()) ||
            running.any(::canRead) ||
            named.any { known[it]?.let(::canRead) ?: true }
    } catch (_: Throwable) {
        true
    }

    private fun canRead(s: AccessibilityServiceInfo) =
        s.capabilities and AccessibilityServiceInfo.CAPABILITY_CAN_RETRIEVE_WINDOW_CONTENT != 0
}
