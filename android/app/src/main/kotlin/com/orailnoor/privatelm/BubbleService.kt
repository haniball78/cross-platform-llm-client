package com.orailnoor.privatelm

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.provider.Settings
import android.text.InputType
import android.util.Log
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.animation.DecelerateInterpolator
import android.view.WindowManager
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/**
 * Adaptive floating agent bubble over other apps — small footprint,
 * brand-green gem style:
 *  - idle: a tiny gem dot;
 *  - working: gem + progress ring + one tiny step line;
 *  - tap: a small panel (status, new command text/voice,
 *    stop/takeover, open app, dismiss) that shrinks back as soon as
 *    a command is sent, the agent is stopped, or it is closed.
 * Draggable in dot/pill form (position remembered), long-press
 * dismisses. Never starts without the draw-over-apps permission.
 * Panel actions route to Dart through [onCommand]/[onStop]/[onVoice]
 * (set by MainActivity); status/labels arrive the same way.
 */
class BubbleService : Service() {

    private enum class Mode { IDLE, WORKING, FAN, INPUT }

    private var windowManager: WindowManager? = null
    private var root: FrameLayout? = null
    private var params: WindowManager.LayoutParams? = null
    private val handler = Handler(Looper.getMainLooper())
    private var longPressRunnable: Runnable? = null
    private var mode: Mode = Mode.IDLE
    private var preFanX: Int? = null
    private var preFanY: Int? = null

    // Views rebuilt per mode (cheap, tiny trees).
    private var statusView: TextView? = null
    private var commandField: EditText? = null

    override fun onCreate() {
        super.onCreate()
        // Merged foreground service (phase 3/5): one service, one
        // notification for bubble + declared session. Session-only
        // mode needs no overlay permission; bubble mode does.
        if (!Settings.canDrawOverlays(this) && !sessionActive) {
            Log.w(TAG, "no overlay permission and no session, stopping")
            stopSelf()
            return
        }
        instance = this
        startForegroundTyped()
        if (overlayWanted && Settings.canDrawOverlays(this)) showBubble()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> { // bubble dismissed / stopBubble
                dismissBubble()
                return START_NOT_STICKY
            }
            ACTION_SESSION_STOP -> {
                stopSession()
                return START_NOT_STICKY
            }
            ACTION_SESSION_PAUSE -> {
                sessionPaused = !sessionPaused
                onSessionPause?.invoke()
                refreshNotification()
                return START_STICKY
            }
            ACTION_SESSION_SHOW -> {
                sessionActive = true
                stoppedByUser = false
                refreshNotification()
                return START_STICKY
            }
            ACTION_SHOW_BUBBLE -> {
                overlayWanted = true
                if (root == null && Settings.canDrawOverlays(this)) {
                    showBubble()
                }
                refreshNotification()
                return START_STICKY
            }
        }
        refreshFromStatics()
        return START_STICKY
    }

    /** Bubble off; a live declared session keeps the one
     *  notification (notification-only mode), else service ends. */
    private fun dismissBubble() {
        overlayWanted = false
        root?.let {
            try { windowManager?.removeView(it) } catch (_: Exception) {}
        }
        root = null
        isRunning = false
        if (sessionActive) refreshNotification() else stopSelf()
    }

    /** User stop (notification action or QS tile): session ends,
     *  bubble (if up) stays as idle gem, else service ends. */
    fun stopSession() {
        stoppedByUser = true
        sessionActive = false
        sessionPaused = false
        onSessionStop?.invoke()
        if (overlayWanted && root != null) refreshNotification()
        else stopSelf()
    }

    fun refreshNotification() {
        startForegroundTyped()
    }

    /**
     * Foreground with the microphone type included, Joyride-style:
     * a declared session that listens must say so, or Android
     * treats RECORD_AUDIO as while-in-use and recognition over
     * other apps hears silence (2026-12-19). Falls back to
     * specialUse alone if the platform refuses the mic type
     * (e.g. started from a restricted background state) — the
     * session still shows, and Dart announces voice errors.
     */
    private fun startForegroundTyped() {
        val notification = buildNotification()
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(
                    NOTIFICATION_ID, notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE,
                )
                return
            }
            if (Build.VERSION.SDK_INT >= 30) {
                startForeground(
                    NOTIFICATION_ID, notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE,
                )
                return
            }
            startForeground(NOTIFICATION_ID, notification)
        } catch (e: Exception) {
            Log.w(TAG, "mic FGS refused, specialUse only", e)
            try {
                if (Build.VERSION.SDK_INT >= 34) {
                    startForeground(
                        NOTIFICATION_ID, notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
                    )
                } else {
                    startForeground(NOTIFICATION_ID, notification)
                }
            } catch (_: Exception) {}
        }
    }

    override fun onDestroy() {
        isRunning = false
        sessionActive = false
        if (instance === this) instance = null
        longPressRunnable?.let { handler.removeCallbacks(it) }
        try {
            root?.let { windowManager?.removeView(it) }
        } catch (e: Exception) {
            Log.w(TAG, "removeView failed", e)
        }
        root = null
        windowManager = null
        stopForeground(true)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun buildNotification(): Notification {
        if (sessionActive) return buildSessionNotification()
        val channelId = "privatelm_bubble"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                channelId,
                "MindLoca bubble",
                NotificationManager.IMPORTANCE_LOW
            )
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
                .createNotificationChannel(channel)
        }
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val pending = launchIntent?.let {
            PendingIntent.getActivity(
                this, 0, it,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }
        val stopIntent = Intent(this, BubbleService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPending = PendingIntent.getService(
            this, 1, stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return Notification.Builder(this, channelId)
            .setContentTitle("MindLoca bubble")
            .setContentText("Tap the bubble for the agent panel")
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .apply { if (pending != null) setContentIntent(pending) }
            .addAction(
                android.R.drawable.ic_menu_close_clear_cancel,
                "Stop bubble",
                stopPending
            )
            .build()
    }

    /** The one live session notification: status + stop + pause.
     *  Arabic, persistent while declared, tap opens the app. */
    private fun buildSessionNotification(): Notification {
        val channelId = "mindloca_control_session"
        val manager =
            getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        manager.createNotificationChannel(
            NotificationChannel(
                channelId,
                "جلسة تحكم MindLoca",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description =
                    "يظهر أثناء جلسة الوكيل المعلنة، مع إيقاف وإيقاف مؤقت"
            }
        )
        fun servicePending(action: String, code: Int): PendingIntent =
            PendingIntent.getService(
                this, code,
                Intent(this, BubbleService::class.java).setAction(action),
                PendingIntent.FLAG_UPDATE_CURRENT or
                    PendingIntent.FLAG_IMMUTABLE,
            )
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val openPending = launchIntent?.let {
            PendingIntent.getActivity(
                this, 0, it,
                PendingIntent.FLAG_UPDATE_CURRENT or
                    PendingIntent.FLAG_IMMUTABLE,
            )
        }
        val title = sessionLabel.ifEmpty { "MindLoca — جلسة معلنة" }
        val text = sessionStatus.ifEmpty {
            "جلسة معلنة بموافقتك — الإيقاف من هنا فوراً"
        }
        return Notification.Builder(this, channelId)
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setOngoing(true)
            .apply { if (openPending != null) setContentIntent(openPending) }
            .addAction(
                Notification.Action.Builder(
                    null,
                    if (sessionPaused) "استئناف" else "إيقاف مؤقت",
                    servicePending(ACTION_SESSION_PAUSE, 2),
                ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    null, "إيقاف",
                    servicePending(ACTION_SESSION_STOP, 3),
                ).build()
            )
            .build()
    }

    // ── Window ────────────────────────────────────────────────────

    private fun showBubble() {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        windowManager = wm
        val view = FrameLayout(this).apply {
            setOnTouchListener { _, event ->
                if (event.action == MotionEvent.ACTION_OUTSIDE &&
                    (mode == Mode.FAN || mode == Mode.INPUT)) shrink()
                false
            }
        }
        root = view
        val layoutParams = WindowManager.LayoutParams(
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
            PixelFormat.TRANSLUCENT
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            val prefs = getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            x = prefs.getInt(KEY_X, 0)
            y = prefs.getInt(KEY_Y, dp(300))
        }
        params = layoutParams
        isRunning = true
        mode = if (agentWorking) Mode.WORKING else Mode.IDLE
        render(animate = false)
        clampParams()
        try {
            wm.addView(view, layoutParams)
        } catch (e: Exception) {
            Log.w(TAG, "addView failed", e)
            isRunning = false
            if (!sessionActive) stopSelf()
        }
    }

    /** Dart pushed new status/labels: repaint in place, no restart.
     *  A working agent never leaves the panel open over the app it
     *  is controlling — sending/stopping already shrank it. */
    fun refreshFromStatics() {
        handler.post {
            if (root == null) return@post
            if (mode != Mode.FAN && mode != Mode.INPUT) {
                val next = if (agentWorking) Mode.WORKING else Mode.IDLE
                if (next != mode || listening) {
                    mode = next
                    render(animate = true)
                } else {
                    statusView?.text = stepText()
                }
            } else {
                statusView?.text = statusText()
            }
        }
    }

    private fun setMode(next: Mode) {
        if (mode == next) return
        val p = params ?: return
        if ((next == Mode.FAN || next == Mode.INPUT) && mode != Mode.FAN && mode != Mode.INPUT) {
            preFanX = p.x; preFanY = p.y
            // Expand around the gem so it stays under the finger.
            val shift = dp(FAN_SIZE / 2 - 26)
            p.x -= shift; p.y -= shift
        }
        mode = next
        p.flags = when (next) {
            Mode.INPUT -> WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH
            Mode.FAN -> WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH
            else -> WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        }
        render(animate = true)
        clampParams()
        root?.let { windowManager?.updateViewLayout(it, p) }
        if (next != Mode.FAN && next != Mode.INPUT) {
            preFanX?.let { p.x = it }; preFanY?.let { p.y = it }
            preFanX = null; preFanY = null
            clampParams()
            root?.let { windowManager?.updateViewLayout(it, p) }
        }
    }

    /** Rebuilds the tiny view tree for [mode] with a soft
     *  scale/fade so expanding/shrinking feels smooth, not jumpy. */
    private fun render(animate: Boolean) {
        val view = root ?: return
        view.removeAllViews()
        statusView = null
        commandField = null
        when (mode) {
            Mode.IDLE -> view.addView(gemView())
            Mode.WORKING -> view.addView(workingPill())
            Mode.FAN -> view.addView(fanView())
            Mode.INPUT -> view.addView(inputView())
        }
        view.elevation = dp(10).toFloat()
        if (animate) {
            view.alpha = 0.3f
            view.scaleX = 0.8f
            view.scaleY = 0.8f
            view.pivotX = if ((params?.x ?: 0) > displaySize().first / 2) view.width.toFloat() else 0f
            view.animate().alpha(1f).scaleX(1f).scaleY(1f)
                .setInterpolator(DecelerateInterpolator(1.6f))
                .setDuration(220).start()
        }
    }

    /** Hexagonal gem matching the MindLoca logo: pointy-top hex,
     *  faceted gradient, white core, progress ring + pulse while working. */
    private inner class HexGemView : View(this@BubbleService) {
        private val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        private val stroke = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; color = 0xE6FFFFFF.toInt()
        }
        private val facet = Paint(Paint.ANTI_ALIAS_FLAG)
        private val core = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        private val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeCap = Paint.Cap.ROUND
            color = 0xFFBFE8D4.toInt()
        }
        private var phase = 0f
        private var animator: android.animation.ValueAnimator? = null

        override fun onAttachedToWindow() {
            super.onAttachedToWindow()
            if (agentWorking || serverRunning || listening) startPulse()
        }
        override fun onDetachedFromWindow() { animator?.cancel(); super.onDetachedFromWindow() }
        private fun startPulse() {
            animator?.cancel()
            animator = android.animation.ValueAnimator.ofFloat(0f, 1f).apply {
                duration = 1400; repeatCount = android.animation.ValueAnimator.INFINITE
                addUpdateListener { phase = it.animatedValue as Float; invalidate() }
                start()
            }
        }
        private fun hexPath(cx: Float, cy: Float, r: Float): Path {
            val path = Path()
            for (i in 0..5) {
                val a = Math.toRadians(-90.0 + i * 60.0)
                val x = cx + r * kotlin.math.cos(a).toFloat()
                val y = cy + r * kotlin.math.sin(a).toFloat()
                if (i == 0) path.moveTo(x, y) else path.lineTo(x, y)
            }
            path.close(); return path
        }
        override fun onDraw(canvas: Canvas) {
            val cx = width / 2f; val cy = height / 2f
            val pulse = if (animator?.isRunning == true)
                1f + 0.035f * kotlin.math.sin(phase * 2 * Math.PI).toFloat() else 1f
            val r = (minOf(width, height) / 2f - dp(4)) * pulse
            // soft shadow hex
            facet.color = 0x401D5C43
            canvas.drawPath(hexPath(cx, cy + dp(2), r), facet)
            fill.shader = LinearGradient(cx - r, cy - r, cx + r, cy + r,
                intArrayOf(0xFF4FB98A.toInt(), 0xFF3FA37A.toInt(), 0xFF1D5C43.toInt(), 0xFF123E2C.toInt()),
                floatArrayOf(0f, 0.35f, 0.75f, 1f), Shader.TileMode.CLAMP)
            val hex = hexPath(cx, cy, r)
            canvas.drawPath(hex, fill)
            // facets: light top-left triangle, dark bottom-right
            facet.color = 0x33FFFFFF
            canvas.drawPath(Path().apply {
                moveTo(cx, cy - r); lineTo(cx - r * 0.87f, cy - r / 2); lineTo(cx, cy); close()
            }, facet)
            facet.color = 0x26000000
            canvas.drawPath(Path().apply {
                moveTo(cx, cy + r); lineTo(cx + r * 0.87f, cy + r / 2); lineTo(cx, cy); close()
            }, facet)
            stroke.strokeWidth = dp(2).toFloat()
            canvas.drawPath(hex, stroke)
            canvas.drawPath(hexPath(cx, cy, r * 0.4f), core)
            if (listening) {
                // Visible mic indicator: green dot, top-right of gem.
                facet.color = Color.WHITE
                canvas.drawCircle(cx + r * 0.78f, cy - r * 0.78f, dp(6).toFloat(), facet)
                facet.color = 0xFF2ECC71.toInt()
                canvas.drawCircle(cx + r * 0.78f, cy - r * 0.78f, dp(4).toFloat(), facet)
            }
            if (agentWorking || serverRunning || listening) {
                ring.strokeWidth = dp(3).toFloat()
                val rr = r + dp(2)
                canvas.drawArc(RectF(cx - rr, cy - rr, cx + rr, cy + rr),
                    -90f + phase * 360f, 100f, false, ring)
            }
        }
    }

    private fun gemView(): View = HexGemView().apply {
        layoutParams = FrameLayout.LayoutParams(dp(52), dp(52))
        setOnTouchListener(BubbleTouchListener())
        contentDescription = "MindLoca agent"
    }

    private fun workingPill(): LinearLayout {
        val pill = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = GradientDrawable(
                GradientDrawable.Orientation.LEFT_RIGHT,
                intArrayOf(0xF23FA37A.toInt(), 0xF21D5C43.toInt())
            ).apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(999).toFloat()
                setStroke(dp(1), 0x99FFFFFF.toInt())
            }
            setPadding(dp(8), dp(6), dp(12), dp(6))
            setOnTouchListener(BubbleTouchListener())
        }
        pill.addView(HexGemView().apply {
            layoutParams = LinearLayout.LayoutParams(dp(34), dp(34))
        })
        val step = TextView(this).apply {
            text = stepText()
            setTextColor(Color.WHITE)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
            maxWidth = dp(170)
            setPadding(dp(7), 0, 0, 0)
        }
        statusView = step
        pill.addView(step)
        return pill
    }

    /** Radial fan: translucent glass buttons arc around the gem,
     *  flipping toward screen centre near edges. No full panel. */
    private fun fanView(): FrameLayout {
        val size = dp(FAN_SIZE)
        val fan = FrameLayout(this).apply {
            layoutParams = FrameLayout.LayoutParams(size, size)
        }
        val (screenW, screenH) = displaySize()
        val gemCx = (params?.x ?: 0) + size / 2
        val gemCy = (params?.y ?: 0) + size / 2
        // Arc opens toward the roomier side; vertical bias away from edges.
        val base = when {
            gemCx < screenW / 3 -> 0.0          // fan right
            gemCx > screenW * 2 / 3 -> Math.PI  // fan left
            gemCy < screenH / 3 -> Math.PI / 2  // fan down
            else -> -Math.PI / 2                // fan up
        }
        data class Act(val icon: Icon, val label: String, val run: () -> Unit)
        val acts = listOf(
            Act(Icon.PENCIL, labels["command"] ?: "Command") { setMode(Mode.INPUT) },
            Act(Icon.MIC, labels["voice"] ?: "Voice") {
                // Voice stays in the overlay session: never open the
                // app UI (only the gear does). Dart (re)starts the
                // 160 s direct-listening window on this request.
                onVoice?.invoke(); shrink()
            },
            Act(Icon.GEAR, labels["openApp"] ?: "Open MindLoca") { openApp(); shrink() },
            Act(Icon.STOP, labels["stop"] ?: "Stop agent") {
                onStop?.invoke(); agentWorking = false
                agentStatus = labels["idle"] ?: "Ready"; setMode(Mode.IDLE)
            },
            Act(Icon.CLOSE, labels["dismiss"] ?: "Hide") { dismissBubble() }
        )
        val radius = dp(78).toDouble()
        val btn = dp(48)
        acts.forEachIndexed { i, act ->
            val angle = base + Math.toRadians(-80.0 + i * 40.0)
            val cx = size / 2 + (radius * kotlin.math.cos(angle)).toInt()
            val cy = size / 2 + (radius * kotlin.math.sin(angle)).toInt()
            val b = glassButton(act.icon, act.label, act.run)
            b.layoutParams = FrameLayout.LayoutParams(btn, btn).apply {
                leftMargin = cx - btn / 2; topMargin = cy - btn / 2
            }
            fan.addView(b)
            // Staggered pop from the gem outward.
            b.alpha = 0f; b.scaleX = 0.4f; b.scaleY = 0.4f
            b.translationX = (size / 2 - cx).toFloat()
            b.translationY = (size / 2 - cy).toFloat()
            b.animate().alpha(1f).scaleX(1f).scaleY(1f)
                .translationX(0f).translationY(0f)
                .setStartDelay(i * 45L)
                .setInterpolator(android.view.animation.OvershootInterpolator(1.4f))
                .setDuration(260).start()
        }
        // Centre gem collapses the fan; status as tiny caption under it.
        val gem = gemView().apply {
            setOnTouchListener(null)
            setOnClickListener { shrink() }
            layoutParams = FrameLayout.LayoutParams(dp(52), dp(52)).apply {
                leftMargin = size / 2 - dp(26); topMargin = size / 2 - dp(26)
            }
        }
        fan.addView(gem)
        val status = TextView(this).apply {
            text = statusText()
            setTextColor(0xFF1D5C43.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
            gravity = Gravity.CENTER
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
            background = glassBackground(dp(999).toFloat())
            setPadding(dp(8), dp(2), dp(8), dp(2))
            layoutParams = FrameLayout.LayoutParams(dp(84), dp(22)).apply {
                // Opposite the arc opening so it never sits under a button.
                val ox = (-kotlin.math.cos(base) * dp(72)).toInt()
                val oy = (-kotlin.math.sin(base) * dp(72)).toInt()
                leftMargin = (size / 2 - dp(42) + ox).coerceIn(dp(2), size - dp(86))
                topMargin = (size / 2 - dp(11) + oy).coerceIn(dp(2), size - dp(24))
            }
        }
        statusView = status
        fan.addView(status)
        return fan
    }

    private fun glassBackground(radius: Float): GradientDrawable =
        GradientDrawable(
            GradientDrawable.Orientation.TL_BR,
            intArrayOf(0xD9FFFFFF.toInt(), 0xA6EAF2ED.toInt())
        ).apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = radius
            setStroke(dp(1), 0x801D5C43.toInt())
        }

    private enum class Icon { PENCIL, MIC, GEAR, STOP, CLOSE, SEND }

    /** Clean vector-drawn icon on glass — no emoji glyphs. */
    private inner class IconView(private val icon: Icon, private val tint: Int) :
        View(this@BubbleService) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = tint; style = Paint.Style.STROKE
            strokeCap = Paint.Cap.ROUND; strokeJoin = Paint.Join.ROUND
        }
        private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = tint }
        override fun onDraw(canvas: Canvas) {
            val u = minOf(width, height) / 24f
            paint.strokeWidth = 1.9f * u
            fun x(v: Float) = width / 2f + (v - 12f) * u
            fun y(v: Float) = height / 2f + (v - 12f) * u
            when (icon) {
                Icon.PENCIL -> {
                    canvas.drawPath(Path().apply {
                        moveTo(x(4f), y(20f)); lineTo(x(5.2f), y(15.8f))
                        lineTo(x(16.5f), y(4.5f)); lineTo(x(19.5f), y(7.5f))
                        lineTo(x(8.2f), y(18.8f)); close()
                    }, paint)
                    canvas.drawLine(x(14.5f), y(6.5f), x(17.5f), y(9.5f), paint)
                }
                Icon.MIC -> {
                    canvas.drawRoundRect(RectF(x(9f), y(3f), x(15f), y(14f)),
                        3f * u, 3f * u, paint)
                    canvas.drawArc(RectF(x(5.5f), y(8f), x(18.5f), y(18f)),
                        0f, 180f, false, paint)
                    canvas.drawLine(x(12f), y(18f), x(12f), y(21f), paint)
                    canvas.drawLine(x(8.5f), y(21f), x(15.5f), y(21f), paint)
                }
                Icon.GEAR -> {
                    for (i in 0..7) {
                        val a = Math.toRadians(i * 45.0)
                        canvas.drawLine(
                            x(12f) + 5.2f * u * kotlin.math.cos(a).toFloat(),
                            y(12f) + 5.2f * u * kotlin.math.sin(a).toFloat(),
                            x(12f) + 8f * u * kotlin.math.cos(a).toFloat(),
                            y(12f) + 8f * u * kotlin.math.sin(a).toFloat(), paint)
                    }
                    canvas.drawCircle(x(12f), y(12f), 5.4f * u, paint)
                    canvas.drawCircle(x(12f), y(12f), 2f * u, fillPaint)
                }
                Icon.STOP -> canvas.drawRoundRect(
                    RectF(x(6.5f), y(6.5f), x(17.5f), y(17.5f)), 2f * u, 2f * u, fillPaint)
                Icon.CLOSE -> {
                    canvas.drawLine(x(6f), y(6f), x(18f), y(18f), paint)
                    canvas.drawLine(x(18f), y(6f), x(6f), y(18f), paint)
                }
                Icon.SEND -> {
                    canvas.drawPath(Path().apply {
                        moveTo(x(4f), y(12f)); lineTo(x(20f), y(4f)); lineTo(x(13f), y(20f))
                        lineTo(x(10.5f), y(14f)); close()
                    }, paint)
                    canvas.drawLine(x(10.5f), y(14f), x(20f), y(4f), paint)
                }
            }
        }
    }

    private fun glassButton(icon: Icon, label: String, onClick: () -> Unit): FrameLayout =
        FrameLayout(this).apply {
            background = glassBackground(dp(999).toFloat())
            elevation = dp(6).toFloat()
            contentDescription = label
            addView(IconView(icon, 0xFF1D5C43.toInt()).apply {
                layoutParams = FrameLayout.LayoutParams(dp(26), dp(26), Gravity.CENTER)
            })
            setOnClickListener { onClick() }
            // Long-press names the action in the status pill.
            setOnLongClickListener { statusView?.text = label; true }
        }

    /** Compact command input only — the one thing needing a field. */
    private fun inputView(): LinearLayout {
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = glassBackground(dp(26).toFloat())
            setPadding(dp(10), dp(8), dp(8), dp(8))
            layoutParams = FrameLayout.LayoutParams(
                minOf(dp(280), (displaySize().first - dp(24)).coerceAtLeast(dp(220))),
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { gravity = Gravity.CENTER }
        }
        val field = EditText(this).apply {
            hint = labels["commandHint"] ?: "New command\u2026"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            maxLines = 2
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(16).toFloat()
                setColor(0xB3F4F1EA.toInt())
                setStroke(dp(1), 0xFFD8DED9.toInt())
            }
            setPadding(dp(12), dp(9), dp(12), dp(9))
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        commandField = field
        bar.addView(field)
        bar.addView(glassButton(Icon.SEND, labels["send"] ?: "Send") {
            val text = field.text.toString().trim()
            if (text.isNotEmpty()) {
                onCommand?.invoke(text)
                field.text.clear()
                agentWorking = true
                agentStatus = labels["working"] ?: "Working\u2026"
                setMode(Mode.WORKING)
            }
        }.apply {
            background = GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                intArrayOf(0xFFDFF2E7.toInt(), 0xFFBFE8D4.toInt())
            ).apply { shape = GradientDrawable.OVAL; setStroke(dp(1), 0xFF1D5C43.toInt()) }
            layoutParams = FrameLayout.LayoutParams(dp(46), dp(46))
                .apply { setMargins(dp(8), 0, 0, 0) }
        })
        bar.addView(glassButton(Icon.CLOSE, labels["dismiss"] ?: "Hide") { shrink() }.apply {
            layoutParams = LinearLayout.LayoutParams(dp(40), dp(40))
                .apply { setMargins(dp(6), 0, 0, 0) }
        })
        field.requestFocus()
        return bar
    }

    private fun shrink() =
        setMode(if (agentWorking) Mode.WORKING else Mode.IDLE)

    private fun stepText(): String =
        agentStatus.ifBlank { labels["working"] ?: "Working…" }

    private fun statusText(): String = when {
        agentWorking -> stepText()
        listening -> labels["listening"] ?: "Listening\u2026"
        else -> labels["idle"] ?: "Ready"
    }

    // ── Geometry / drag ───────────────────────────────────────────

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP, value.toFloat(), resources.displayMetrics
        ).toInt()

    private fun displaySize(): Pair<Int, Int> {
        val wm = windowManager ?: return 0 to 0
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            bounds.width() to bounds.height()
        } else {
            @Suppress("DEPRECATION")
            val size = android.graphics.Point()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getSize(size)
            size.x to size.y
        }
    }

    /** Keeps the bubble fully on screen (also clamps a restored position). */
    private fun clampParams() {
        val p = params ?: return
        val (w, h) = displaySize()
        val bw = root?.width?.takeIf { it > 0 } ?: dp(60)
        val bh = root?.height?.takeIf { it > 0 } ?: dp(60)
        p.x = p.x.coerceIn(0, (w - bw).coerceAtLeast(0))
        p.y = p.y.coerceIn(0, (h - bh).coerceAtLeast(0))
    }

    /** Glide to the nearest screen edge after a drag, one-hand friendly. */
    private fun snapToEdge() {
        val p = params ?: return
        val (w, _) = displaySize()
        val bw = root?.width?.takeIf { it > 0 } ?: dp(46)
        val targetX = if (p.x + bw / 2 < w / 2) dp(8) else (w - bw - dp(8)).coerceAtLeast(dp(8))
        val startX = p.x
        val animator = android.animation.ValueAnimator.ofInt(startX, targetX)
        animator.duration = 200
        animator.interpolator = DecelerateInterpolator(1.8f)
        animator.addUpdateListener {
            p.x = it.animatedValue as Int
            root?.let { r -> windowManager?.updateViewLayout(r, p) }
        }
        animator.addListener(object : android.animation.AnimatorListenerAdapter() {
            override fun onAnimationEnd(animation: android.animation.Animator) = savePosition()
        })
        animator.start()
    }

    private fun savePosition() {
        val p = params ?: return
        getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putInt(KEY_X, p.x)
            .putInt(KEY_Y, p.y)
            .apply()
    }

    private fun openApp() {
        val intent = packageManager.getLaunchIntentForPackage(packageName)
        if (intent != null) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
        }
    }

    private inner class BubbleTouchListener : View.OnTouchListener {
        private var downX = 0f
        private var downY = 0f
        private var startX = 0
        private var startY = 0
        private var downTime = 0L
        private var moved = false

        override fun onTouch(v: View, event: MotionEvent): Boolean {
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    downX = event.rawX
                    downY = event.rawY
                    startX = params?.x ?: 0
                    startY = params?.y ?: 0
                    downTime = System.currentTimeMillis()
                    moved = false
                    v.animate().scaleX(0.92f).scaleY(0.92f).setDuration(90).start()
                    val stop = Runnable { dismissBubble() }
                    longPressRunnable = stop
                    handler.postDelayed(stop, LONG_PRESS_MS)
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (event.rawX - downX).toInt()
                    val dy = (event.rawY - downY).toInt()
                    if (!moved && (kotlin.math.abs(dx) > DRAG_PX || kotlin.math.abs(dy) > DRAG_PX)) {
                        moved = true
                        longPressRunnable?.let { handler.removeCallbacks(it) }
                    }
                    if (moved) {
                        params?.x = startX + dx
                        params?.y = startY + dy
                        clampParams()
                        root?.let { windowManager?.updateViewLayout(it, params) }
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    longPressRunnable?.let { handler.removeCallbacks(it) }
                    longPressRunnable = null
                    v.animate().scaleX(1f).scaleY(1f)
                        .setInterpolator(DecelerateInterpolator()).setDuration(140).start()
                    if (moved) snapToEdge() else savePosition()
                    val held = System.currentTimeMillis() - downTime
                    if (!moved && held < LONG_PRESS_MS) setMode(Mode.FAN)
                }
            }
            return true
        }
    }

    companion object {
        private const val TAG = "BubbleService"
        private const val NOTIFICATION_ID = 101
        private const val LONG_PRESS_MS = 600L
        private const val DRAG_PX = 15
        private const val FAN_SIZE = 216

        const val ACTION_STOP = "com.orailnoor.privatelm.STOP_BUBBLE"
        const val ACTION_SHOW_BUBBLE =
            "com.orailnoor.privatelm.SHOW_BUBBLE"
        const val ACTION_SESSION_SHOW =
            "com.orailnoor.privatelm.SESSION_SHOW"
        const val ACTION_SESSION_STOP =
            "com.orailnoor.privatelm.STOP_CONTROL_SESSION"
        const val ACTION_SESSION_PAUSE =
            "com.orailnoor.privatelm.PAUSE_CONTROL_SESSION"

        // ── Declared session (merged into this service) ──
        @Volatile var sessionActive: Boolean = false
        @Volatile var sessionPaused: Boolean = false
        @Volatile var stoppedByUser: Boolean = false
        @Volatile var sessionLabel: String = ""
        @Volatile var sessionStatus: String = ""
        @Volatile var overlayWanted: Boolean = false

        @Volatile var onSessionStop: (() -> Unit)? = null
        @Volatile var onSessionPause: (() -> Unit)? = null

        /** Dart session sync: show/update/hide the live
         *  notification. Starting the FGS from the app process
         *  while it is in use; failures are reported by Dart
         *  state, never faked here. */
        fun updateSession(
            context: Context,
            show: Boolean,
            label: String,
            status: String,
            paused: Boolean,
        ) {
            sessionLabel = label
            sessionStatus = status
            sessionPaused = paused
            if (show) {
                sessionActive = true
                stoppedByUser = false
                val inst = instance
                if (inst != null) {
                    // Already foreground: repaint the one
                    // notification in place, no service restart.
                    inst.refreshNotification()
                } else {
                    try {
                        context.startForegroundService(
                            Intent(context, BubbleService::class.java)
                                .setAction(ACTION_SESSION_SHOW)
                        )
                    } catch (_: Exception) {
                        // Background FGS start refused: Dart state
                        // stays honest; next foreground declare
                        // raises the notification.
                    }
                }
            } else {
                sessionActive = false
                val inst = instance
                if (inst != null) {
                    if (overlayWanted && inst.root != null) {
                        inst.refreshNotification()
                    } else {
                        inst.stopSelf()
                    }
                }
            }
        }

        private const val PREFS = "privatelm_bubble"
        private const val KEY_X = "bubble_x"
        private const val KEY_Y = "bubble_y"

        /** True while the local API server is serving a model. Set from Dart. */
        @Volatile
        var serverRunning: Boolean = false

        /** True while the bubble is on screen. Read from Dart. */
        @Volatile
        var isRunning: Boolean = false

        /** Live agent status/step + working flag. Set from Dart. */
        @Volatile
        var agentStatus: String = ""

        @Volatile
        var agentWorking: Boolean = false

        /** Voice wake mode is listening (mic live). Set from Dart. */
        @Volatile
        var listening: Boolean = false

        /** Localized panel labels. Set from Dart. */
        @Volatile
        var labels: Map<String, String> = emptyMap()

        /** Panel actions -> Dart, wired by MainActivity. */
        @Volatile
        var onCommand: ((String) -> Unit)? = null

        @Volatile
        var onStop: (() -> Unit)? = null

        @Volatile
        var onVoice: (() -> Unit)? = null

        @Volatile
        var instance: BubbleService? = null
    }
}
