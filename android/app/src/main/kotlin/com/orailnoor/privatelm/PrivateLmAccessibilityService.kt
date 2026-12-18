package com.orailnoor.privatelm

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.graphics.Bitmap
import android.graphics.Path
import android.graphics.Rect
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PixelFormat
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.animation.ValueAnimator
import android.view.animation.DecelerateInterpolator
import android.os.Build
import android.os.Bundle
import android.provider.AlarmClock
import android.provider.CalendarContract
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors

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
        // No passive automation. Window changes only bump the
        // generation stamp (Joyride staleness discipline): an act
        // based on a read from an older generation is skipped.
        if (event == null) return
        if (event.packageName?.toString() == packageName) return
        if (event.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED ||
            event.eventType == AccessibilityEvent.TYPE_WINDOWS_CHANGED) {
            generation.incrementAndGet()
            lastWindowClass = event.className?.toString()
            clearCursor()
        }
    }

    /** Current window generation + foreground package/class. */
    fun screenState(): Map<String, Any?> = mapOf(
        "generation" to generation.get(),
        "package" to foregroundPackage(),
        "className" to lastWindowClass,
    )

    /** Forbidden windows: permission grants, installers, lock. */
    fun inForbiddenWindow(): Boolean {
        val pkg = foregroundPackage()?.lowercase().orEmpty()
        val cls = lastWindowClass?.lowercase().orEmpty()
        if (pkg in FORBIDDEN_PACKAGES) return true
        if ("grantpermissions" in cls || "packageinstaller" in cls ||
            "keyguard" in cls) return true
        return false
    }

    override fun onInterrupt() {
        Log.d(TAG, "interrupted")
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        diedAtMillis = 0L
        Log.d(TAG, "connected")
    }

    override fun onUnbind(intent: Intent?): Boolean {
        announceDeath()
        return super.onUnbind(intent)
    }

    override fun onDestroy() {
        clearCursor()
        announceDeath()
        if (instance === this) instance = null
        super.onDestroy()
    }

    /** Service-death detection + announce (phase 4): Samsung can
     *  kill the bound service while the setting stays on. Record
     *  when, and tell the user with a notification instead of
     *  failing silently on the next act. Only announced when a
     *  session is live — no noise when nothing was running. */
    private fun announceDeath() {
        if (instance !== this) return
        diedAtMillis = System.currentTimeMillis()
        Log.w(TAG, "accessibility service died/unbound")
        if (!BubbleService.sessionActive) return
        try {
            val channelId = "mindloca_control_session"
            val manager = getSystemService(Context.NOTIFICATION_SERVICE)
                as android.app.NotificationManager
            manager.createNotificationChannel(
                android.app.NotificationChannel(
                    channelId,
                    "جلسة تحكم MindLoca",
                    android.app.NotificationManager.IMPORTANCE_DEFAULT,
                )
            )
            val launch = packageManager.getLaunchIntentForPackage(packageName)
            val pending = launch?.let {
                android.app.PendingIntent.getActivity(
                    this, 7, it,
                    android.app.PendingIntent.FLAG_UPDATE_CURRENT or
                        android.app.PendingIntent.FLAG_IMMUTABLE,
                )
            }
            manager.notify(
                4712,
                android.app.Notification.Builder(this, channelId)
                    .setContentTitle("خدمة إمكانية الوصول توقفت")
                    .setContentText(
                        "النظام أوقفها أثناء الجلسة — فعّل MindLoca " +
                            "من جديد من إعدادات إمكانية الوصول")
                    .setSmallIcon(android.R.drawable.ic_dialog_alert)
                    .apply {
                        if (pending != null) setContentIntent(pending)
                    }
                    .setAutoCancel(true)
                    .build(),
            )
        } catch (_: Exception) {}
    }

    // ── Actions, called from MainActivity on the main thread ──

    /** Tap at [xDp],[yDp] in dp. Returns false when the gesture is refused. */
    fun tap(xDp: Float, yDp: Float): Boolean {
        if (inForbiddenWindow()) return false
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
    fun foregroundPackage(): String? =
        bestRoot()?.packageName?.toString()

    /**
     * Clicks the first visible node whose text (or content description)
     * contains [text], walking up to the nearest clickable ancestor.
     */
    fun clickText(text: String): Boolean {
        if (inForbiddenWindow()) return false
        val root = bestRoot() ?: return false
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
    fun typeText(text: String): Boolean = typeTextGuarded(text) == "ok"

    /**
     * Editor brakes: password fields refused entirely, Enter/Tab
     * neutralised (never submit), one commitText batch append.
     * Returns ok / password / no_field / forbidden / failed.
     */
    fun typeTextGuarded(rawText: String): String {
        if (inForbiddenWindow()) return "forbidden"
        val text = rawText.replace(Regex("[\r\n\t]"), " ")
        if (text.isBlank()) return "failed"
        val root = bestRoot() ?: return "no_field"
        val node = root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            ?.takeIf { it.isEditable }
            ?: findFocusedEditable(root)
            ?: return "no_field"
        if (node.isPassword) return "password"
        val existing = node.text?.toString().orEmpty()
        val args = Bundle().apply {
            putCharSequence(
                AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,
                existing + text,
            )
        }
        if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) {
            return "ok"
        }
        // Fallback: put the text on the clipboard and paste at the
        // cursor. This replaces the user's clipboard — the only
        // route left when the field refuses SET_TEXT.
        return if (copyText(this, text) &&
            node.performAction(AccessibilityNodeInfo.ACTION_PASTE)) {
            "ok"
        } else {
            "failed"
        }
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
     *
     * Cross-app fix (device proof 2026-12-17: in-app dump PASS,
     * after openApp Clock/Termux dump empty): right after an app
     * switch rootInActiveWindow is null, childless, or label-less
     * while the new window settles, and a single-shot read returns
     * "". So poll for up to [DUMP_POLL_MS] until a candidate root
     * renders non-empty, trying rootInActiveWindow AND the
     * getWindows() active/focused application window (needs
     * flagRetrieveInteractiveWindows in the service config).
     * Own overlay/bubble windows are excluded — they are never
     * the screen the user means. MUST be called off the main
     * thread (it sleeps between polls); MainActivity does that.
     * Format is unchanged.
     */
    fun dumpScreen(): String {
        val deadline = System.currentTimeMillis() + DUMP_POLL_MS
        while (true) {
            for (root in candidateRoots()) {
                val dump = renderDump(root)
                if (dump.isNotBlank()) return dump
            }
            if (System.currentTimeMillis() >= deadline) return ""
            try {
                Thread.sleep(DUMP_POLL_INTERVAL_MS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return ""
            }
        }
    }

    /**
     * The best single root right now, or null: the active/focused
     * application window from getWindows(), else
     * rootInActiveWindow. Used by foregroundPackage / clickText /
     * typeText, which share dumpScreen's stale-root failure right
     * after an app switch.
     */
    private fun bestRoot(): AccessibilityNodeInfo? =
        candidateRoots().firstOrNull()

    /**
     * Candidate roots in preference order, de-duplicated by
     * package+window: (1) getWindows() application windows that
     * are active, then focused — another app's window before our
     * own, so a stale MindLoca window never shadows the app just
     * opened; (2) rootInActiveWindow. Background windows,
     * accessibility/magnification overlays, and our own bubble
     * overlay (never active/focused) are excluded.
     */
    private fun candidateRoots(): List<AccessibilityNodeInfo> {
        val own = packageName
        val windows = try {
            windows.orEmpty()
        } catch (e: Exception) {
            Log.w(TAG, "getWindows failed", e)
            emptyList()
        }
        fun usable(w: AccessibilityWindowInfo): Boolean =
            w.type == AccessibilityWindowInfo.TYPE_APPLICATION ||
                // A focused input-method window is not the screen;
                // system windows (status shade) only when active.
                (w.type == AccessibilityWindowInfo.TYPE_SYSTEM && w.isActive)
        val appWindows = windows.filter { usable(it) }
        val ordered = appWindows.sortedWith(
            compareByDescending<AccessibilityWindowInfo> { it.isActive }
                .thenByDescending { it.isFocused }
                .thenBy { it.root?.packageName?.toString() == own }
                .thenByDescending { it.layer }
        )
        val roots = mutableListOf<AccessibilityNodeInfo>()
        val seen = mutableSetOf<String>()
        fun add(root: AccessibilityNodeInfo?) {
            if (root == null) return
            val key = "${root.packageName}|${root.windowId}"
            if (seen.add(key)) roots.add(root)
        }
        // Active/focused windows first (another app before own).
        // Non-active background windows are deliberately NOT
        // candidates: if the foreground renders empty (secure
        // window, still settling) the poll waits and finally
        // returns "" honestly instead of dumping a background
        // app and claiming it is the screen. This also excludes
        // our own bubble overlay, which is never active/focused.
        ordered.filter { it.isActive || it.isFocused }
            .forEach { add(it.root) }
        add(rootInActiveWindow)
        return roots
    }

    /** Renders one root in the dump format; "" when label-less. */
    private fun renderDump(root: AccessibilityNodeInfo): String {
        val density = resources.displayMetrics.density
        val out = StringBuilder()
        var count = 0

        fun visit(node: AccessibilityNodeInfo?) {
            if (node == null || count >= MAX_DUMP_NODES || out.length > MAX_DUMP_CHARS) return
            val label = if (node.isPassword) {
                "(password field)"
            } else {
                (node.text?.toString()?.trim().orEmpty())
                    .ifEmpty { node.contentDescription?.toString()?.trim().orEmpty() }
                    .ifEmpty { if (node.isEditable) "(editable field)" else "" }
            }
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
                if (node.isPassword) out.append(" password")
                out.append('\n')
                count++
            }
            for (i in 0 until node.childCount) visit(node.getChild(i))
        }

        visit(root)
        return out.toString()
    }

    /**
     * Phase 4 vision fallback: one screenshot of the foreground
     * screen via AccessibilityService.takeScreenshot (API 30+).
     * [onResult] receives PNG bytes + pixel size, or null bytes +
     * an honest error code (unsupported / secure window / rate
     * limited). The bytes go to the Dart side only — analysed by
     * a loaded local vision model there, never uploaded, never
     * written to disk here.
     */
    fun takeScreenshotPng(
        onResult: (ByteArray?, Int, Int, Double, String?) -> Unit,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            onResult(null, 0, 0, 1.0, "unsupported_api")
            return
        }
        val density = resources.displayMetrics.density.toDouble()
        try {
            takeScreenshot(
                0, // DEFAULT_DISPLAY
                Executors.newSingleThreadExecutor(),
                object : TakeScreenshotCallback {
                    override fun onSuccess(result: ScreenshotResult) {
                        try {
                            val buffer = result.hardwareBuffer
                            val wrapped = Bitmap.wrapHardwareBuffer(
                                buffer, result.colorSpace)
                            val bitmap = wrapped?.copy(
                                Bitmap.Config.ARGB_8888, false)
                            buffer.close()
                            if (bitmap == null) {
                                onResult(null, 0, 0, density, "decode_failed")
                                return
                            }
                            val out = ByteArrayOutputStream()
                            bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                            val bytes = out.toByteArray()
                            val w = bitmap.width
                            val h = bitmap.height
                            bitmap.recycle()
                            Log.d(TAG, "screenshot captured " + w + "x" + h +
                                " bytes=" + bytes.size)
                            onResult(bytes, w, h, density, null)
                        } catch (e: Exception) {
                            Log.w(TAG, "screenshot decode failed", e)
                            onResult(null, 0, 0, density, "decode_failed")
                        }
                    }

                    override fun onFailure(errorCode: Int) {
                        Log.w(TAG, "screenshot failed code=" + errorCode)
                        onResult(null, 0, 0, density, "error_" + errorCode)
                    }
                },
            )
        } catch (e: Exception) {
            Log.w(TAG, "takeScreenshot failed", e)
            onResult(null, 0, 0, density, "exception")
        }
    }

    // ── Cursor + ink overlay (Joyride-style, non-touch-stealing) ──

    private var cursorView: CursorInkView? = null
    private var cursorAnimator: ValueAnimator? = null

    /**
     * Shows the gem cursor gliding to the tap target with a ring
     * around the element bounds (dp). TYPE_ACCESSIBILITY_OVERLAY,
     * NOT_TOUCHABLE: it can never steal the user's touches.
     * Clears on window change and after the act.
     */
    fun showCursor(
        xDp: Float, yDp: Float,
        leftDp: Float, topDp: Float, rightDp: Float, bottomDp: Float,
    ): Boolean {
        return try {
            val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
            val density = resources.displayMetrics.density
            var view = cursorView
            if (view == null) {
                view = CursorInkView(this)
                val params = WindowManager.LayoutParams(
                    WindowManager.LayoutParams.MATCH_PARENT,
                    WindowManager.LayoutParams.MATCH_PARENT,
                    WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                        WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                    PixelFormat.TRANSLUCENT,
                ).apply { gravity = Gravity.TOP or Gravity.START }
                wm.addView(view, params)
                cursorView = view
            }
            val tx = xDp * density
            val ty = yDp * density
            view.setRing(
                leftDp * density, topDp * density,
                rightDp * density, bottomDp * density)
            val sx = if (view.cursorX < 0f) tx else view.cursorX
            val sy = if (view.cursorY < 0f) ty else view.cursorY
            cursorAnimator?.cancel()
            cursorAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 380L
                interpolator = DecelerateInterpolator()
                addUpdateListener { a ->
                    val f = a.animatedValue as Float
                    view.cursorX = sx + (tx - sx) * f
                    view.cursorY = sy + (ty - sy) * f
                    view.invalidate()
                }
                start()
            }
            true
        } catch (e: Exception) {
            Log.w(TAG, "showCursor failed", e)
            false
        }
    }

    fun clearCursor() {
        try {
            cursorAnimator?.cancel()
            val view = cursorView ?: return
            cursorView = null
            val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
            wm.removeView(view)
        } catch (_: Exception) {
            cursorView = null
        }
    }

    /** Full-screen ink: ring around target + hexagonal gem cursor. */
    private class CursorInkView(context: Context) : View(context) {
        var cursorX = -1f
        var cursorY = -1f
        private var ring: Rect? = null
        private val ringPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            strokeWidth = 5f
            color = Color.parseColor("#3FA37A")
        }
        private val gemPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = Color.parseColor("#1D5C43")
        }
        private val corePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = Color.WHITE
        }

        fun setRing(l: Float, t: Float, r: Float, b: Float) {
            ring = Rect(l.toInt(), t.toInt(), r.toInt(), b.toInt())
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            super.onDraw(canvas)
            ring?.let {
                val pad = 10f
                canvas.drawRoundRect(
                    it.left - pad, it.top - pad,
                    it.right + pad, it.bottom + pad,
                    28f, 28f, ringPaint)
            }
            if (cursorX < 0f) return
            val r = 26f
            val path = Path()
            for (i in 0 until 6) {
                val angle = Math.toRadians(60.0 * i - 90.0)
                val px = cursorX + (r * Math.cos(angle)).toFloat()
                val py = cursorY + (r * Math.sin(angle)).toFloat()
                if (i == 0) path.moveTo(px, py) else path.lineTo(px, py)
            }
            path.close()
            canvas.drawPath(path, gemPaint)
            canvas.drawCircle(cursorX, cursorY, 8f, corePaint)
        }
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
        private val generation = java.util.concurrent.atomic.AtomicLong(0)
        @Volatile private var lastWindowClass: String? = null
        private val FORBIDDEN_PACKAGES = setOf(
            "com.google.android.permissioncontroller",
            "com.android.permissioncontroller",
            "com.android.packageinstaller",
            "com.google.android.packageinstaller",
            "com.samsung.android.packageinstaller",
        )
        private const val TAP_MS = 100L
        private const val MAX_DUMP_NODES = 80
        private const val MAX_DUMP_CHARS = 6000
        // Cross-app dump poll: a just-opened app's window can
        // take a beat to become the active, labelled root.
        private const val DUMP_POLL_MS = 2000L
        private const val DUMP_POLL_INTERVAL_MS = 150L

        /** The running service, or null when the user has not enabled it. */
        @Volatile
        var instance: PrivateLmAccessibilityService? = null
            private set

        /** When the bound service last died/was unbound (0 = alive
         *  or never connected). Dart announces enabled-but-dead. */
        @Volatile
        var diedAtMillis: Long = 0L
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
         * first, then prefix, then substring, then package-name
         * substring). The package fallback matters on a non-English
         * locale: live proof 2026-12-17, "Clock" matched no label
         * (Samsung Clock is labelled in Arabic) while its package
         * com.sec.android.app.clockpackage contains "clock".
         * Returns the launched package, or null when nothing
         * matched or the launch was refused — never a guessed
         * success.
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
            } ?: packageSubstringMatch(candidates, q) ?: return null
            val pkg = match.activityInfo?.packageName ?: return null
            val intent = pm.getLaunchIntentForPackage(pkg)
                ?: Intent(Intent.ACTION_MAIN)
                    .addCategory(Intent.CATEGORY_LAUNCHER)
                    .setComponent(
                        ComponentName(pkg, match.activityInfo.name))
            return if (launch(context, intent)) pkg else null
        }

        /**
         * Last-resort openApp match: the query (spaces removed,
         * at least 3 chars) inside the package name, shortest
         * package first so the most specific app wins
         * ("clock" -> com.sec.android.app.clockpackage).
         */
        private fun packageSubstringMatch(
            candidates: List<android.content.pm.ResolveInfo>,
            q: String,
        ): android.content.pm.ResolveInfo? {
            val needle = q.lowercase().replace(" ", "")
            if (needle.length < 3 || needle.contains('.')) return null
            return candidates
                .filter {
                    it.activityInfo?.packageName
                        ?.lowercase()?.contains(needle) == true
                }
                .minByOrNull { it.activityInfo?.packageName?.length ?: Int.MAX_VALUE }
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
         * Opens a message composer for a phone-number [recipient]
         * with [text] prefilled — WhatsApp via wa.me, SMS via an
         * ACTION_SENDTO smsto: intent with the body. This only
         * OPENS the composer; it never sends. Returns the package
         * that should be in front, or null when nothing accepted
         * the intent — never a guessed success.
         */
        fun openMessageComposer(
            context: Context,
            app: String,
            recipient: String,
            text: String,
        ): String? {
            val digits = recipient.filter { it.isDigit() }
            if (digits.length < 7 || text.isBlank()) return null
            return try {
                when (app) {
                    "whatsapp" -> {
                        val uri = Uri.parse(
                            "https://wa.me/$digits?text=" +
                                Uri.encode(text))
                        val intent = Intent(Intent.ACTION_VIEW, uri)
                            .setPackage("com.whatsapp")
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(intent)
                        "com.whatsapp"
                    }
                    "sms" -> {
                        val number =
                            if (recipient.trim().startsWith("+")) {
                                "+$digits"
                            } else {
                                digits
                            }
                        val intent = Intent(
                            Intent.ACTION_SENDTO,
                            Uri.parse("smsto:$number"),
                        ).apply {
                            putExtra("sms_body", text)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        context.startActivity(intent)
                        // The default SMS app's package, when it
                        // resolves; the Dart side re-reads the real
                        // foreground either way.
                        val resolve = context.packageManager
                            .resolveActivity(intent, 0)
                        resolve?.activityInfo?.packageName
                            ?: "com.google.android.apps.messaging"
                    }
                    else -> null
                }
            } catch (e: Exception) {
                Log.w(TAG, "openMessageComposer failed", e)
                null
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
