package com.orailnoor.privatelm

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Path
import android.graphics.Rect
import android.os.Bundle
import android.provider.AlarmClock
import android.provider.CalendarContract
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * Accessibility hands for the on-device agent.
 *
 * The user enables this service manually in system Settings
 * (Settings > Accessibility > PrivateLM). It does nothing on its own:
 * it only acts when the app's agent (MainActivity agent channel) asks it
 * to, and only while an agent run the user explicitly started is in
 * progress. Every action is guarded, clamped to the screen, and logged.
 *
 * Coordinates cross the channel in dp so the model reasons in the same
 * units as the screen dump; they are converted to px here.
 */
class PrivateLmAccessibilityService : AccessibilityService() {

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // No passive automation: the service only acts on explicit agent
        // requests routed through MainActivity.
    }

    override fun onInterrupt() {
        Log.d(TAG, "interrupted")
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        Log.d(TAG, "connected")
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        super.onDestroy()
    }

    // ── Actions, called from MainActivity on the main thread ──

    /** Tap at [xDp],[yDp] in dp. Returns false when the gesture is refused. */
    fun tap(xDp: Float, yDp: Float): Boolean {
        val (x, y) = clampPoint(xDp, yDp)
        val path = Path().apply { moveTo(x, y) }
        return dispatch(path, TAP_MS)
    }

    /** Swipe from one dp point to another over [durationMs] (100–3000). */
    fun swipe(x1Dp: Float, y1Dp: Float, x2Dp: Float, y2Dp: Float, durationMs: Long): Boolean {
        val (x1, y1) = clampPoint(x1Dp, y1Dp)
        val (x2, y2) = clampPoint(x2Dp, y2Dp)
        val path = Path().apply {
            moveTo(x1, y1)
            lineTo(x2, y2)
        }
        return dispatch(path, durationMs.coerceIn(100L, 3000L))
    }

    fun back(): Boolean = performGlobalAction(GLOBAL_ACTION_BACK)

    fun home(): Boolean = performGlobalAction(GLOBAL_ACTION_HOME)

    fun recents(): Boolean = performGlobalAction(GLOBAL_ACTION_RECENTS)

    /**
     * The package of the window in front right now, or null when
     * there is no active window. The Phone Bot safety gate reads
     * this before any tap: a tap only runs while PrivateLM itself,
     * the launcher, or the screen the bot already opened is in
     * front — never while the user is using another app.
     */
    fun foregroundPackage(): String? = rootInActiveWindow?.packageName?.toString()

    /**
     * Clicks the first visible node whose text (or content description)
     * contains [text], walking up to the nearest clickable ancestor.
     */
    fun clickText(text: String): Boolean {
        val root = rootInActiveWindow ?: return false
        val node = findText(root, text) ?: return false
        var target: AccessibilityNodeInfo? = node
        var clicked = false
        while (target != null && !clicked) {
            if (target.isClickable) {
                clicked = target.performAction(AccessibilityNodeInfo.ACTION_CLICK)
            }
            target = target.parent
        }
        return clicked
    }

    /**
     * Types [text] into the focused editable node. Appends to what is
     * already there (a user draft is never silently replaced):
     * ACTION_SET_TEXT with existing+new, clipboard paste as fallback.
     * Never presses send/enter — sending stays a separate, gated act.
     * False when no editable node holds input focus: the agent must
     * click the field first, never type blind.
     */
    fun typeText(text: String): Boolean {
        if (text.isEmpty()) return false
        val root = rootInActiveWindow ?: return false
        val node = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            ?.takeIf { it.isEditable }
            ?: findFocusedEditable(root)
            ?: return false
        val existing = node.text?.toString().orEmpty()
        val args = Bundle().apply {
            putCharSequence(
                AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                existing + text,
            )
        }
        if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
            return true
        }
        // Fallback: put the text on the clipboard and paste at the
        // cursor. This replaces the user's clipboard — the only
        // route left when the field refuses SET_TEXT.
        return copyText(this, text) &&
            node.performAction(AccessibilityNodeInfo.ACTION_PASTE)
    }

    private fun findFocusedEditable(
        node: AccessibilityNodeInfo?,
    ): AccessibilityNodeInfo? {
        if (node == null) return null
        if (node.isEditable && node.isFocused) return node
        for (i in 0 until node.childCount) {
            val found = findFocusedEditable(node.getChild(i))
            if (found != null) return found
        }
        return null
    }

    /**
     * Compact structured screen snapshot for the agent's brain: one
     * line per visible labelled node (plus unlabelled editable
     * fields, so the agent can find where to type),
     * `label [left,top,right,bottom]` in dp, `*` right after the
     * bounds when clickable — that prefix never changes — then the
     * node's class short name (Button, EditText, TextView…) and
     * `editable` / `focused` markers when they hold. Capped so the
     * prompt stays small.
     */
    fun dumpScreen(): String {
        val root = rootInActiveWindow ?: return ""
        val density = resources.displayMetrics.density
        val out = StringBuilder()
        var count = 0

        fun visit(node: AccessibilityNodeInfo?) {
            if (node == null || count >= MAX_DUMP_NODES || out.length > MAX_DUMP_CHARS) return
            val label = (node.text?.toString()?.trim().orEmpty())
                .ifEmpty { node.contentDescription?.toString()?.trim().orEmpty() }
                .ifEmpty { if (node.isEditable) "(editable field)" else "" }
            if (label.isNotEmpty()) {
                val r = Rect()
                node.getBoundsInScreen(r)
                val l = (r.left / density).toInt()
                val t = (r.top / density).toInt()
                val right = (r.right / density).toInt()
                val b = (r.bottom / density).toInt()
                out.append(label.replace('\n', ' ').take(60))
                out.append(" [$l,$t,$right,$b]")
                if (node.isClickable) out.append('*')
                val classShort = node.className?.toString()
                    ?.substringAfterLast('.')?.trim().orEmpty()
                if (classShort.isNotEmpty()) out.append(' ').append(classShort)
                if (node.isEditable) out.append(" editable")
                if (node.isFocused) out.append(" focused")
                out.append('\n')
                count++
            }
            for (i in 0 until node.childCount) visit(node.getChild(i))
        }

        visit(root)
        return out.toString()
    }

    // ── Helpers ──

    private fun dispatch(path: Path, durationMs: Long): Boolean {
        return try {
            val stroke = GestureDescription.StrokeDescription(path, 0, durationMs)
            val gesture = GestureDescription.Builder().addStroke(stroke).build()
            dispatchGesture(
                gesture,
                object : GestureResultCallback() {
                    override fun onCompleted(gestureDescription: GestureDescription?) {
                        Log.d(TAG, "gesture completed")
                    }

                    override fun onCancelled(gestureDescription: GestureDescription?) {
                        Log.w(TAG, "gesture cancelled")
                    }
                },
                null,
            )
        } catch (e: Exception) {
            Log.w(TAG, "dispatch failed", e)
            false
        }
    }

    /** dp → px, clamped inside the screen. */
    private fun clampPoint(xDp: Float, yDp: Float): Pair<Float, Float> {
        val metrics = resources.displayMetrics
        val x = (xDp * metrics.density).coerceIn(0f, (metrics.widthPixels - 1).toFloat())
        val y = (yDp * metrics.density).coerceIn(0f, (metrics.heightPixels - 1).toFloat())
        return x to y
    }

    private fun findText(node: AccessibilityNodeInfo?, text: String): AccessibilityNodeInfo? {
        if (node == null) return null
        val label = (node.text?.toString().orEmpty() + " " +
            node.contentDescription?.toString().orEmpty())
        if (label.contains(text, ignoreCase = true)) return node
        for (i in 0 until node.childCount) {
            val found = findText(node.getChild(i), text)
            if (found != null) return found
        }
        return null
    }

    companion object {
        private const val TAG = "PrivateLmA11y"
        private const val TAP_MS = 100L
        private const val MAX_DUMP_NODES = 80
        private const val MAX_DUMP_CHARS = 6000

        /** The running service, or null when the user has not enabled it. */
        @Volatile
        var instance: PrivateLmAccessibilityService? = null
            private set

        // ── Context actions: no accessibility service needed ──
        // These live here (the phone-hands file) but take a plain
        // Context, so MainActivity can run them even while the
        // service is unbound: opening an app, copying text, setting
        // an alarm, or opening the calendar editor never needed
        // accessibility in the first place.

        /**
         * Launches an app by package name ("com.whatsapp") or by its
         * launcher label ("WhatsApp", case-insensitive; exact match
         * first, then prefix, then substring). Returns the launched
         * package, or null when nothing matched or the launch was
         * refused — never a guessed success.
         */
        fun openApp(context: Context, query: String): String? {
            val q = query.trim()
            if (q.isEmpty()) return null
            val pm = context.packageManager
            // A dotted query is tried as a package name first.
            if (q.contains('.')) {
                val byPackage = pm.getLaunchIntentForPackage(q)
                if (byPackage != null && launch(context, byPackage)) return q
            }
            val launcherIntent = Intent(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_LAUNCHER)
            val candidates = try {
                pm.queryIntentActivities(launcherIntent, 0)
            } catch (e: Exception) {
                Log.w(TAG, "queryIntentActivities failed", e)
                return null
            }
            fun labelOf(info: android.content.pm.ResolveInfo): String =
                info.loadLabel(pm)?.toString()?.trim().orEmpty()
            val match = candidates.firstOrNull {
                labelOf(it).equals(q, ignoreCase = true) ||
                    it.activityInfo?.packageName == q
            } ?: candidates.firstOrNull {
                labelOf(it).startsWith(q, ignoreCase = true)
            } ?: candidates.firstOrNull {
                labelOf(it).contains(q, ignoreCase = true)
            } ?: return null
            val pkg = match.activityInfo?.packageName ?: return null
            val intent = pm.getLaunchIntentForPackage(pkg)
                ?: Intent(Intent.ACTION_MAIN)
                    .addCategory(Intent.CATEGORY_LAUNCHER)
                    .setComponent(
                        ComponentName(pkg, match.activityInfo.name))
            return if (launch(context, intent)) pkg else null
        }

        private fun launch(context: Context, intent: Intent): Boolean {
            return try {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(intent)
                true
            } catch (e: Exception) {
                Log.w(TAG, "launch failed", e)
                false
            }
        }

        /** Puts [text] on the system clipboard. */
        fun copyText(context: Context, text: String): Boolean {
            return try {
                val clipboard = context.getSystemService(
                    Context.CLIPBOARD_SERVICE) as? ClipboardManager
                    ?: return false
                clipboard.setPrimaryClip(
                    ClipData.newPlainText("MindLoca", text))
                true
            } catch (e: Exception) {
                Log.w(TAG, "copyText failed", e)
                false
            }
        }

        /**
         * Sets an alarm through the clock app (AlarmClock intent,
         * UI skipped). False when the time is out of range or no
         * clock app accepts the intent.
         */
        fun setAlarm(
            context: Context,
            hour: Int,
            minute: Int,
            label: String,
        ): Boolean {
            if (hour !in 0..23 || minute !in 0..59) return false
            val intent = Intent(AlarmClock.ACTION_SET_ALARM).apply {
                putExtra(AlarmClock.EXTRA_HOUR, hour)
                putExtra(AlarmClock.EXTRA_MINUTES, minute)
                if (label.isNotBlank()) {
                    putExtra(AlarmClock.EXTRA_MESSAGE, label)
                }
                putExtra(AlarmClock.EXTRA_SKIP_UI, true)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            return try {
                context.startActivity(intent)
                true
            } catch (e: Exception) {
                Log.w(TAG, "setAlarm failed", e)
                false
            }
        }

        /**
         * Opens the calendar editor prefilled with a one-hour event
         * starting at [epochMillis]. The user reviews and saves it
         * there — this never writes to the calendar silently, so a
         * true result means "editor opened", not "reminder saved".
         */
        fun createReminder(
            context: Context,
            title: String,
            epochMillis: Long,
        ): Boolean {
            if (title.isBlank() || epochMillis <= 0L) return false
            val intent = Intent(Intent.ACTION_INSERT).apply {
                data = CalendarContract.Events.CONTENT_URI
                putExtra(CalendarContract.Events.TITLE, title)
                putExtra(CalendarContract.EXTRA_EVENT_BEGIN_TIME, epochMillis)
                putExtra(
                    CalendarContract.EXTRA_EVENT_END_TIME,
                    epochMillis + 60L * 60L * 1000L,
                )
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            return try {
                context.startActivity(intent)
                true
            } catch (e: Exception) {
                Log.w(TAG, "createReminder failed", e)
                false
            }
        }
    }
}
