package pm.dnschanger.nimbus

import android.app.PendingIntent
import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.Log
import androidx.annotation.RequiresApi

@RequiresApi(24)
class NimbusTileService : TileService() {
    override fun onStartListening() {
        refreshTile()
    }

    /** Tile state always mirrors the service's real state; the service
     *  asks for a re-listen (publishChrome) when that state changes. */
    private fun refreshTile() {
        qsTile?.state =
            if (NimbusVpnService.running.get()) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        qsTile?.label = "VoidrauVPN"
        qsTile?.updateTile()
    }

    private fun openAppAndCollapse() {
        val intent = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= 34) {
            // The Intent overload is deprecated and throws on API 34+;
            // the PendingIntent overload is required there.
            val pi = PendingIntent.getActivity(
                this,
                0,
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            startActivityAndCollapse(pi)
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }

    override fun onClick() {
        // Retired build: no tunnel from here — bring the update screen up so
        // the user sees where the new version is.
        if (getSharedPreferences(NimbusVpnService.PREFS, MODE_PRIVATE)
                .getBoolean("blocked", false)
        ) {
            openAppAndCollapse()
            return
        }
        val up = NimbusVpnService.running.get()
        val intent = Intent(this, NimbusVpnService::class.java)
            .setAction(if (up) NimbusVpnService.ACTION_STOP else NimbusVpnService.ACTION_START)
        try {
            if (!up && Build.VERSION.SDK_INT >= 26) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
        } catch (e: Exception) {
            // FGS-start restrictions (or consent gone): open the app so
            // the user can connect from there instead of crashing QS.
            Log.w("VoidrauTile", "Tile could not start the VPN service", e)
            openAppAndCollapse()
            return
        }
        // No optimistic flip: the tile keeps showing the service's real
        // state until the service publishes the change and requests a
        // re-listen. A failed start must not leave a lying "active" tile.
        refreshTile()
    }
}
