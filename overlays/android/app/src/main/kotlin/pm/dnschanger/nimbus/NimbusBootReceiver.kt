package pm.dnschanger.nimbus

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.util.Log

class NimbusBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED &&
            action != Intent.ACTION_MY_PACKAGE_REPLACED
        ) {
            return
        }
        val prefs = context.getSharedPreferences(NimbusVpnService.PREFS, Context.MODE_PRIVATE)
        if (!prefs.getBoolean("autoConnect", false)) return
        // A retired build never reconnects itself.
        if (prefs.getBoolean("blocked", false)) return
        // Without live VPN consent the service cannot establish anyway;
        // defer to the next app open instead of starting a doomed FGS.
        if (VpnService.prepare(context) != null) {
            defer(context)
            return
        }
        if (Build.VERSION.SDK_INT >= 35) {
            // Android 15 restricts starting a specialUse foreground
            // service from BOOT_COMPLETED — attempting it can crash the
            // receiver (ForegroundServiceStartNotAllowedException).
            // Defer: MainActivity picks the flag up on next app open.
            // (System always-on VPN remains the boot-proof path; the
            // app surfaces it via openVpnSettings.)
            defer(context)
            return
        }
        val start = Intent(context, NimbusVpnService::class.java)
            .setAction(NimbusVpnService.ACTION_START)
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                context.startForegroundService(start)
            } else {
                context.startService(start)
            }
        } catch (e: Exception) {
            // FGS-start restrictions vary by OEM/API; never crash boot.
            Log.w(TAG, "Boot auto-connect could not start the service", e)
            defer(context)
        }
    }

    private fun defer(context: Context) {
        context.getSharedPreferences(NimbusVpnService.PREFS, Context.MODE_PRIVATE)
            .edit()
            .putBoolean(PENDING_AUTO_CONNECT, true)
            .apply()
    }

    companion object {
        private const val TAG = "VoidrauBoot"
        const val PENDING_AUTO_CONNECT = "pendingAutoConnect"
    }
}
