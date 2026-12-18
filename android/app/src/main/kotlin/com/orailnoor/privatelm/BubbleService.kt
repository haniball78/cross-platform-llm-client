package com.orailnoor.privatelm

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.graphics.Color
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
import android.content.res.ColorStateList
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ProgressBar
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

    private enum class Mode { IDLE, WORKING, PANEL }

    private var windowManager: WindowManager? = null
    private var root: LinearLayout? = null
    private var params: WindowManager.LayoutParams? = null
    private val handler = Handler(Looper.getMainLooper())
    private var longPressRunnable: Runnable? = null
    private var mode: Mode = Mode.IDLE
    private var prePanelX: Int? = null

    // Views rebuilt per mode (cheap, tiny trees).
    private var statusView: TextView? = null
    private var commandField: EditText? = null

    override fun onCreate() {
        super.onCreate()
        if (!Settings.canDrawOverlays(this)) {
            Log.w(TAG, "no overlay permission, stopping")
            stopSelf()
            return
        }
        isRunning = true
        instance = this
        startForeground(NOTIFICATION_ID, buildNotification())
        showBubble()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        refreshFromStatics()
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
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

    // ── Window ────────────────────────────────────────────────────

    private fun showBubble() {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        windowManager = wm
        val view = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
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
        mode = if (agentWorking) Mode.WORKING else Mode.IDLE
        render(animate = false)
        clampParams()
        try {
            wm.addView(view, layoutParams)
        } catch (e: Exception) {
            Log.w(TAG, "addView failed", e)
            isRunning = false
            stopSelf()
        }
    }

    /** Dart pushed new status/labels: repaint in place, no restart.
     *  A working agent never leaves the panel open over the app it
     *  is controlling — sending/stopping already shrank it. */
    fun refreshFromStatics() {
        handler.post {
            if (root == null) return@post
            if (mode != Mode.PANEL) {
                val next = if (agentWorking) Mode.WORKING else Mode.IDLE
                if (next != mode) {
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
        if (next == Mode.PANEL) prePanelX = params?.x
        mode = next
        // The panel needs focus for its text field/keyboard; the
        // dot/pill must never steal touches or focus from the app
        // underneath beyond its own tiny bounds.
        params?.flags = if (next == Mode.PANEL) {
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL
        } else {
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
        }
        render(animate = true)
        root?.let { windowManager?.updateViewLayout(it, params) }
        if (next != Mode.PANEL) prePanelX?.let { params?.x = it; prePanelX = null }
        clampParams()
        root?.let { windowManager?.updateViewLayout(it, params) }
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
            Mode.PANEL -> view.addView(panelView())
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

    private fun gemBackground(): GradientDrawable = GradientDrawable(
        GradientDrawable.Orientation.TL_BR,
        if (agentWorking || serverRunning)
            intArrayOf(0xFF3FA37A.toInt(), 0xFF1D5C43.toInt())
        else
            intArrayOf(0xFF2E7D5B.toInt(), 0xFF14402E.toInt())
    ).apply {
        shape = GradientDrawable.OVAL
        setStroke(dp(2), 0xE6FFFFFF.toInt())
    }

    private fun gemView(): TextView = TextView(this).apply {
        text = "◆"
        setTextColor(Color.WHITE)
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 17f)
        gravity = Gravity.CENTER
        background = gemBackground()
        layoutParams = LinearLayout.LayoutParams(dp(46), dp(46))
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
        pill.addView(ProgressBar(this).apply {
            isIndeterminate = true
            indeterminateTintList = ColorStateList.valueOf(Color.WHITE)
            layoutParams = LinearLayout.LayoutParams(dp(22), dp(22))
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

    private fun panelView(): LinearLayout {
        val panel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(24).toFloat()
                setColor(0xF7FFFFFF.toInt())
                setStroke(dp(1), 0xFF1D5C43.toInt())
            }
            setPadding(dp(16), dp(12), dp(16), dp(14))
            layoutParams = LinearLayout.LayoutParams(minOf(dp(296), (displaySize().first - dp(24)).coerceAtLeast(dp(220))), LinearLayout.LayoutParams.WRAP_CONTENT)
        }
        // Header: gem + status + shrink.
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(TextView(this).apply {
            text = "◆"
            setTextColor(0xFF1D5C43.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16f)
        })
        val status = TextView(this).apply {
            text = statusText()
            setTextColor(0xFF1A1F1C.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            maxLines = 2
            ellipsize = android.text.TextUtils.TruncateAt.END
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
            setPadding(dp(8), 0, dp(4), 0)
        }
        statusView = status
        header.addView(status)
        header.addView(smallButton("✕") { shrink() })
        panel.addView(header)

        val field = EditText(this).apply {
            hint = labels["commandHint"] ?: "New command…"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            maxLines = 2
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(14).toFloat()
                setColor(0xFFF4F1EA.toInt())
                setStroke(dp(1), 0xFFD8DED9.toInt())
            }
            setPadding(dp(12), dp(9), dp(12), dp(9))
        }
        commandField = field
        panel.addView(field)

        val row1 = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        row1.addView(smallButton(labels["send"] ?: "Send", primary = true) {
            val text = field.text.toString().trim()
            if (text.isNotEmpty()) {
                onCommand?.invoke(text)
                field.text.clear()
                agentWorking = true
                agentStatus = labels["working"] ?: "Working…"
                setMode(Mode.WORKING)
            }
        })
        row1.addView(smallButton(labels["voice"] ?: "Voice") {
            // Voice needs the app in front for the mic/STT session:
            // open MindLoca and start listening there.
            onVoice?.invoke()
            openApp()
            shrink()
        })
        panel.addView(row1)

        val row2 = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        row2.addView(smallButton(labels["stop"] ?: "Stop agent") {
            onStop?.invoke()
            agentWorking = false
            agentStatus = labels["idle"] ?: "Ready"
            setMode(Mode.IDLE)
        })
        row2.addView(smallButton(labels["openApp"] ?: "Open MindLoca") {
            openApp()
            shrink()
        })
        row2.addView(smallButton(labels["dismiss"] ?: "Hide") { stopSelf() })
        panel.addView(row2)
        return panel
    }

    private fun smallButton(
        text: String,
        primary: Boolean = false,
        onClick: () -> Unit
    ): Button = Button(this).apply {
        this.text = text
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
        isAllCaps = false
        minWidth = 0
        minimumWidth = 0
        minHeight = dp(40)
        setPadding(dp(12), dp(6), dp(12), dp(6))
        minimumHeight = 0
        layoutParams = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            dp(42)
        ).apply { setMargins(dp(2), dp(4), dp(2), 0) }
        background = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(999).toFloat()
            setColor(if (primary) 0xFF1D5C43.toInt() else 0xFFEAF2ED.toInt())
        }
        if (primary) setTextColor(Color.WHITE) else setTextColor(0xFF1D5C43.toInt())
        setOnClickListener { onClick() }
    }

    private fun shrink() =
        setMode(if (agentWorking) Mode.WORKING else Mode.IDLE)

    private fun stepText(): String =
        agentStatus.ifBlank { labels["working"] ?: "Working…" }

    private fun statusText(): String =
        if (agentWorking) stepText() else labels["idle"] ?: "Ready"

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
                    val stop = Runnable { stopSelf() }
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
                    if (!moved && held < LONG_PRESS_MS) setMode(Mode.PANEL)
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

        const val ACTION_STOP = "com.orailnoor.privatelm.STOP_BUBBLE"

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
