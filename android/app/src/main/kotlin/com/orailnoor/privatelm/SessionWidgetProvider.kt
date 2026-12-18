package com.orailnoor.privatelm

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.widget.RemoteViews

/**
 * Home-screen widget (phase 3): one tap declares a MindLoca
 * agent session (bubble + voice window per the user's toggles,
 * one live stop/pause notification). Nothing listens or acts
 * until this tap — the widget itself is inert.
 */
class SessionWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        manager: AppWidgetManager,
        ids: IntArray,
    ) {
        for (id in ids) {
            val views = RemoteViews(context.packageName, R.layout.widget_session)
            val intent = Intent(context, MainActivity::class.java)
                .setAction(MainActivity.ACTION_START_SESSION)
                .putExtra("source", "widget")
                .addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP
                )
            val pending = PendingIntent.getActivity(
                context, id, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or
                    PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(R.id.widget_session_root, pending)
            manager.updateAppWidget(id, views)
        }
    }
}
