package com.orailnoor.privatelm

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.IBinder

/**
 * Declared control session (Joyride-style transparency): while the
 * agent acts on the phone, a persistent foreground notification
 * says so in Arabic and tapping it stops the session immediately.
 * No silent background control — the user always sees the session
 * and can end it with one tap. This is transparency, never a
 * Play Protect bypass: permissions stay the user's to grant.
 */
class ControlSessionService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stoppedByUser = true
            active = false
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        stoppedByUser = false
        active = true
        startForeground(NOTIFICATION_ID, buildNotification())
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        active = false
        super.onDestroy()
    }

    private fun buildNotification(): Notification {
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
                    "يظهر أثناء تحكم الوكيل بالهاتف، والكبس يوقفه فوراً"
            }
        )
        val stopIntent = Intent(this, ControlSessionService::class.java)
            .setAction(ACTION_STOP)
        val stopPending = PendingIntent.getService(
            this, 0, stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return Notification.Builder(this, channelId)
            .setContentTitle("MindLoca يتحكم بالهاتف الآن")
            .setContentText("جلسة معلنة بموافقتك — اكبس للإيقاف فوراً")
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setOngoing(true)
            .setContentIntent(stopPending)
            .addAction(
                Notification.Action.Builder(
                    null, "إيقاف", stopPending
                ).build()
            )
            .build()
    }

    companion object {
        private const val NOTIFICATION_ID = 4711
        const val ACTION_STOP = "com.orailnoor.privatelm.STOP_CONTROL_SESSION"

        @Volatile var active: Boolean = false
            private set

        /** True after the user tapped stop; the agent checks this
         * before every act and skips with a receipt. */
        @Volatile var stoppedByUser: Boolean = false
            private set

        fun start(context: Context) {
            try {
                context.startForegroundService(
                    Intent(context, ControlSessionService::class.java)
                )
            } catch (_: Exception) {
                // Notification is transparency, not a gate: a failed
                // start never silently enables control — the Dart
                // side reports session state honestly.
            }
        }

        fun stop(context: Context) {
            active = false
            try {
                context.stopService(
                    Intent(context, ControlSessionService::class.java)
                )
            } catch (_: Exception) {
            }
        }
    }
}
