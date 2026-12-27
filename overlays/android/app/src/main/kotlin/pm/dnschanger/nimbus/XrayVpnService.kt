package pm.dnschanger.nimbus

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log
import androidx.core.app.NotificationCompat
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/**
 * VpnService sibling of [NimbusVpnService] for the Xray engine only.
 *
 * It owns the TUN device and hands its file descriptor to
 * [XrayCoreManager.startController]; Xray-core itself reads packets from the
 * fd (see `xray/xray.go`, env `xray.tun.fd`). The app excludes itself from
 * the tunnel, so Xray's own sockets bypass it without `protect()` — same
 * reasoning as the Aether path.
 *
 * Lifecycle: started by [XrayCoreManager.start] with ACTION_START + the
 * config JSON; stopped by ACTION_STOP or by the manager's stop(). The
 * service goes foreground immediately (same notification channel as the
 * Aether service) so Android never kills it mid-handshake. Only one engine
 * runs at a time — the Dart side guarantees Aether is stopped first.
 *
 * NOTE: this service is deliberately small: no split tunneling. The
 * kill switch (Phase 3.1) is honored here directly — a blocking TUN
 * while the core runs, and on a fatal core-start failure the TUN stays
 * up (packets die inside it) until the user disconnects, instead of
 * closing the interface onto the raw line. There is no Dart-side
 * Android kill switch; earlier comments claiming one were wrong.
 */
class XrayVpnService : VpnService() {

    /** The TUN fd, owned by this service for its whole life. The Go core
     *  only borrows the fd number (env xray.tun.fd) and never closes it;
     *  we close it here, after the core has stopped, so the number can
     *  never be reused under a still-reading core. */
    @Volatile
    private var tun: ParcelFileDescriptor? = null

    /** Config the live TUN/core pair was started with; null when down
     *  (including the kill-switch-blocked state, so a retry restarts). */
    @Volatile
    private var activeConfig: String? = null

    /** Bumped on every start/stop/revoke/destroy. An establish task that
     *  finds its generation stale tears down what it just made instead
     *  of resurrecting a tunnel the user already stopped. */
    private val generation = AtomicLong(0)

    /** Establish/restart work is serialized here: two rapid START intents
     *  can never establish two TUNs or race the fd handover. */
    private val work = Executors.newSingleThreadExecutor { r ->
        Thread(r, "xray-vpn").apply {
            isDaemon = true
            setUncaughtExceptionHandler { _, e ->
                Log.e(TAG, "Xray VPN worker died", e)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Promote synchronously on EVERY path, before any dispatch: the
        // caller used startForegroundService(), and Android kills the
        // process (ForegroundServiceDidNotStartInTimeException) if
        // startForeground() is not reached in time — including the
        // blank-config and stop paths that return immediately.
        promote()
        when (intent?.action) {
            ACTION_STOP -> {
                generation.incrementAndGet()
                stopSelf()
            }
            ACTION_START -> {
                val config = intent.getStringExtra(EXTRA_CONFIG) ?: ""
                val killSwitch = intent.getBooleanExtra(EXTRA_KILL, true)
                if (config.isBlank()) {
                    Log.w(TAG, "XrayVpnService started without a config")
                    stopSelf()
                    return START_NOT_STICKY
                }
                val gen = generation.incrementAndGet()
                try {
                    work.execute { establishAndStart(config, killSwitch, gen) }
                } catch (_: Exception) {
                    // Executor already shut down (destroy raced us).
                    stopSelf()
                }
            }
            else -> {
                // Null intent (system restart) or unknown action: we have
                // no config and no fresh consent to reconnect with.
                Log.w(TAG, "XrayVpnService started without ACTION_START; stopping")
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    private fun promote() {
        try {
            startForegroundCompat()
        } catch (e: Exception) {
            Log.e(TAG, "Could not promote XrayVpnService to foreground", e)
        }
    }

    private fun isStale(gen: Long): Boolean = generation.get() != gen

    private fun establishAndStart(config: String, killSwitch: Boolean, gen: Long) {
        if (isStale(gen)) return
        if (config == activeConfig && tun != null && XrayCoreManager.running) {
            // Re-entry with the same config: a second establish would
            // create a TUN nobody reads (the core is already running on
            // the first fd) and leak the first fd.
            Log.i(TAG, "Xray already running with this config; ignoring re-start")
            return
        }
        if (tun != null || activeConfig != null) {
            // Config change (or retry from the blocked state): stop the
            // core before closing its TUN, then establish afresh.
            XrayCoreManager.stopController()
            closeTun()
        }
        val builder = Builder()
            .setSession("VoidrauVPN")
            .setMtu(1400)
            .setBlocking(killSwitch)
            .addAddress("198.18.0.1", 30)
            .addRoute("0.0.0.0", 0)
            // Phase 3.2: always capture IPv6 (ULA identity + ::/0) so
            // dual-stack traffic cannot leak around the tunnel; Xray
            // forwards or drops it inside the core (fail closed).
            .addAddress("fc00::1", 126)
            .addRoute("::", 0)
            .addDnsServer("1.1.1.1")
            .addDnsServer("1.0.0.1")
        try {
            builder.addDisallowedApplication(packageName)
        } catch (_: Exception) {
        }
        val descriptor = try {
            builder.establish()
        } catch (e: Exception) {
            Log.e(TAG, "Android refused the VPN interface: ${e.message}")
            stopSelf()
            return
        }
        if (descriptor == null) {
            Log.e(TAG, "Android could not create the VPN interface")
            stopSelf()
            return
        }
        if (isStale(gen)) {
            // Stopped while establishing: this TUN is ours alone, close
            // it rather than handing it to a core nobody wants anymore.
            try {
                descriptor.close()
            } catch (_: Exception) {
            }
            return
        }
        val fd = try {
            descriptor.detachFd()
        } catch (e: Exception) {
            Log.e(TAG, "Could not detach the TUN fd: ${e.message}")
            try {
                descriptor.close()
            } catch (_: Exception) {
            }
            stopSelf()
            return
        }
        // Ownership of the detached fd moves back into a ParcelFileDescriptor
        // so closeTun() can really close it (close() after detachFd() on
        // the original descriptor is a no-op and would leak the fd).
        tun = try {
            ParcelFileDescriptor.fromFd(fd)
        } catch (e: Exception) {
            Log.e(TAG, "Could not adopt the TUN fd: ${e.message}")
            try {
                // adoptFd+close is the raw-fd close (Os.close takes a
                // FileDescriptor, not the int detachFd returned).
                ParcelFileDescriptor.adoptFd(fd).close()
            } catch (_: Exception) {
            }
            stopSelf()
            return
        }
        if (isStale(gen)) {
            closeTun()
            return
        }
        if (!XrayCoreManager.startController(config, fd)) {
            if (killSwitch) {
                // Fail closed: keep the blocking TUN and the foreground
                // service; traffic dies inside the TUN until the user
                // disconnects (ACTION_STOP) instead of leaking direct.
                // activeConfig stays null so a retry restarts cleanly.
                Log.e(TAG, "Xray core failed — kill switch keeps TUN blocking")
                return
            }
            closeTun()
            stopSelf()
            return
        }
        if (isStale(gen)) {
            // Stop raced the core start: undo both, in fd-safe order.
            XrayCoreManager.stopController()
            closeTun()
            XrayCoreManager.onStopped()
            return
        }
        activeConfig = config
        XrayCoreManager.onConnected()
        Log.i(TAG, "Xray TUN established, fd=$fd")
    }

    private fun closeTun() {
        try {
            tun?.close()
        } catch (_: Exception) {
        }
        tun = null
        activeConfig = null
    }

    override fun onRevoke() {
        // The system (or another VPN app) took the tunnel away: tear
        // down instead of leaving a core reading a dead fd.
        Log.w(TAG, "VPN revoked by the system; stopping Xray")
        generation.incrementAndGet()
        stopSelf()
        super.onRevoke()
    }

    override fun onDestroy() {
        generation.incrementAndGet()
        // Core first, fd second: never close the TUN under a live core.
        XrayCoreManager.stopController()
        closeTun()
        work.shutdown()
        XrayCoreManager.onStopped()
        super.onDestroy()
    }

    private fun startForegroundCompat() {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(
                NotificationChannel(
                    NimbusVpnService.CHANNEL,
                    "VoidrauVPN",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val pi = PendingIntent.getActivity(
            this, 0, launch, PendingIntent.FLAG_IMMUTABLE,
        )
        val stop = PendingIntent.getService(
            this,
            1,
            Intent(this, XrayVpnService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val notification: Notification = NotificationCompat.Builder(this, NimbusVpnService.CHANNEL)
            .setContentTitle("VoidrauVPN")
            .setContentText("Protected (Xray)")
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentIntent(pi)
            .addAction(0, "Disconnect", stop)
            .setOngoing(true)
            .build()
        if (Build.VERSION.SDK_INT >= 34) {
            startForeground(
                NOTIF,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(NOTIF, notification)
        }
    }

    companion object {
        const val TAG = "VoidrauXrayVpn"
        const val NOTIF = 1820
        const val ACTION_START = "pm.dnschanger.nimbus.XRAY_START"
        const val ACTION_STOP = "pm.dnschanger.nimbus.XRAY_STOP"
        const val EXTRA_CONFIG = "xrayConfig"
        const val EXTRA_KILL = "killSwitch"
    }
}
