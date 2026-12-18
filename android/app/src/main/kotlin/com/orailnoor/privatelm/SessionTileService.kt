package com.orailnoor.privatelm

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

/**
 * Quick Settings tile (phase 3): one tap declares a MindLoca
 * agent session — the app opens, the bubble/voice window follow
 * the user's toggles, and the one live notification shows stop /
 * pause / status. Tapping again while a session is declared
 * stops it. The tile state mirrors the real session state.
 */
class SessionTileService : TileService() {

    override fun onStartListening() {
        super.onStartListening()
        refreshTile()
    }

    override fun onClick() {
        super.onClick()
        if (BubbleService.sessionActive) {
            // Stop the declared session from the tile (same
            // process: direct call, no background service start).
            BubbleService.instance?.stopSession()
            refreshTile()
            return
        }
        val intent = Intent(this, MainActivity::class.java)
            .setAction(MainActivity.ACTION_START_SESSION)
            .putExtra("source", "qsTile")
            .addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val pending = PendingIntent.getActivity(
                this, 0, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or
                    PendingIntent.FLAG_IMMUTABLE,
            )
            startActivityAndCollapse(pending)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    private fun refreshTile() {
        val tile = qsTile ?: return
        val active = BubbleService.sessionActive
        tile.state = if (active) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = "MindLoca"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = if (active) "جلسة معلنة — كبس للإيقاف"
            else "جلسة وكيل"
        }
        tile.updateTile()
    }
}
