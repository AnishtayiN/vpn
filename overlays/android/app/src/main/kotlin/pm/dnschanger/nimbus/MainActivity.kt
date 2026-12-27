package pm.dnschanger.nimbus

import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        NimbusPlugin.attach(this, flutterEngine)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        startPendingAutoConnect()
    }

    /**
     * Boot auto-connect deferred by [NimbusBootReceiver] (Android 15
     * FGS-from-boot restrictions, or consent not yet granted): the user
     * opening the app is the moment we may start the foreground service.
     * Only with autoConnect still on, the build not retired, and live
     * VPN consent — otherwise the flag stays for a later open (the Dart
     * prepare flow grants consent when the user taps Connect).
     */
    private fun startPendingAutoConnect() {
        val prefs = getSharedPreferences(NimbusVpnService.PREFS, Context.MODE_PRIVATE)
        if (!prefs.getBoolean(NimbusBootReceiver.PENDING_AUTO_CONNECT, false)) return
        if (!prefs.getBoolean("autoConnect", false) ||
            prefs.getBoolean("blocked", false) ||
            NimbusVpnService.running.get()
        ) {
            prefs.edit().remove(NimbusBootReceiver.PENDING_AUTO_CONNECT).apply()
            return
        }
        if (VpnService.prepare(this) != null) return
        prefs.edit().remove(NimbusBootReceiver.PENDING_AUTO_CONNECT).apply()
        val start = Intent(this, NimbusVpnService::class.java)
            .setAction(NimbusVpnService.ACTION_START)
        try {
            if (Build.VERSION.SDK_INT >= 26) {
                startForegroundService(start)
            } else {
                startService(start)
            }
        } catch (_: Exception) {
            // The user is in the app; a manual Connect still works.
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        NimbusPlugin.detach(this)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        NimbusPlugin.onActivityResult(requestCode, resultCode)
    }
}
