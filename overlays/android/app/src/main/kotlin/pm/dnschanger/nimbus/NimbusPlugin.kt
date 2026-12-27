package pm.dnschanger.nimbus

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.net.VpnService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors

object NimbusPlugin {
    private const val METHODS = "nimbus.vpn/engine"
    private const val EVENTS = "nimbus.vpn/events"
    private val sinks = CopyOnWriteArrayList<EventChannel.EventSink>()
    private var activity: Activity? = null

    /** Application context for every non-UI operation (starting/stopping
     *  services, package queries, prefs): holding the Activity for those
     *  leaked it across rotation/recreation. The Activity itself is only
     *  kept for the genuinely-UI calls (VPN consent, settings screens,
     *  the notification-permission request) and cleared in [detach]. */
    private var appContext: Context? = null
    private var methodChannel: MethodChannel? = null
    private var eventChannel: EventChannel? = null
    private var vpnResult: MethodChannel.Result? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    /** listApps and friends: PackageManager scans must not run on the
     *  platform (main) thread — hundreds of apps is an ANR. */
    private val background = Executors.newSingleThreadExecutor { r ->
        Thread(r, "nimbus-plugin").apply { isDaemon = true }
    }

    fun attach(activity: Activity, engine: FlutterEngine) {
        this.activity = activity
        val ctx = activity.applicationContext
        appContext = ctx
        methodChannel = MethodChannel(engine.dartExecutor.binaryMessenger, METHODS)
        methodChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "prepareVpn" -> prepare(activity, result)
                "start" -> {
                    ensureNotificationPermission(activity)
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                    val intent = Intent(ctx, NimbusVpnService::class.java)
                        .setAction(NimbusVpnService.ACTION_START)
                    intent.putStringArrayListExtra(
                        NimbusVpnService.EXTRA_ENV,
                        ArrayList((args["env"] as? List<*>)?.map { "$it" } ?: emptyList())
                    )
                    intent.putStringArrayListExtra(
                        NimbusVpnService.EXTRA_ARGS,
                        ArrayList((args["args"] as? List<*>)?.map { "$it" } ?: emptyList())
                    )
                    intent.putExtra(NimbusVpnService.EXTRA_PROTOCOL, "${args["protocol"] ?: "masque"}")
                    intent.putExtra(NimbusVpnService.EXTRA_TRANSPORT, "${args["transport"] ?: "h3"}")
                    intent.putExtra(NimbusVpnService.EXTRA_MODE, "${args["mode"] ?: "vpn"}")
                    intent.putExtra(NimbusVpnService.EXTRA_DNS, args["privateDns"] != false)
                    intent.putExtra(NimbusVpnService.EXTRA_SPLIT_MODE, "${args["splitMode"] ?: "off"}")
                    intent.putStringArrayListExtra(
                        NimbusVpnService.EXTRA_SPLIT_APPS,
                        ArrayList((args["splitApps"] as? List<*>)?.map { "$it" } ?: emptyList())
                    )
                    fun num(key: String, d: Int): Int {
                        val v = args[key]
                        return when (v) {
                            is Number -> v.toInt()
                            else -> v?.toString()?.toIntOrNull() ?: d
                        }
                    }
                    intent.putExtra(NimbusVpnService.EXTRA_SOCKS_PORT, num("socksPort", 1819))
                    intent.putExtra(
                        NimbusVpnService.EXTRA_DEVICE_PORT,
                        num("devicePort", num("socksPort", 1819)),
                    )
                    intent.putExtra(NimbusVpnService.EXTRA_MTU, num("tunMtu", 1500))
                    intent.putExtra(NimbusVpnService.EXTRA_KILL, args["killSwitch"] != false)
                    intent.putExtra(NimbusVpnService.EXTRA_BYPASS_LAN, args["bypassLan"] != false)
                    intent.putExtra(NimbusVpnService.EXTRA_IPV6, args["ipv6Tunnel"] == true)
                    intent.putExtra(NimbusVpnService.EXTRA_LAN_SHARE, args["lanShare"] == true)
                    intent.putExtra("autoConnect", args["autoConnect"] == true)
                    if (Build.VERSION.SDK_INT >= 26) {
                        ctx.startForegroundService(intent)
                    } else {
                        ctx.startService(intent)
                    }
                    result.success(null)
                }
                "stop" -> {
                    ctx.startService(
                        Intent(ctx, NimbusVpnService::class.java)
                            .setAction(NimbusVpnService.ACTION_STOP)
                    )
                    result.success(null)
                }
                "status" -> result.success(NimbusVpnService.statusMap())
                "listApps" -> {
                    // Background scan, main-thread completion.
                    background.execute {
                        val apps = try {
                            listApps(ctx)
                        } catch (_: Exception) {
                            emptyList()
                        }
                        mainHandler.post {
                            try {
                                result.success(apps)
                            } catch (_: Exception) {
                            }
                        }
                    }
                }
                "recover" -> result.success(null)
                "isWifi" -> result.success(isWifi(ctx))
                "verifyApk" -> {
                    val path = (call.arguments as? Map<*, *>)?.get("path")?.toString()
                    result.success(path != null && verifyApkSigner(ctx, path))
                }
                "savePrefs" -> {
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                    ctx.getSharedPreferences(NimbusVpnService.PREFS, Context.MODE_PRIVATE)
                        .edit()
                        .putBoolean("autoConnect", args["autoConnect"] == true)
                        .putBoolean(NimbusVpnService.EXTRA_LAN_SHARE, args["lanShare"] == true)
                        // A retired build: the tunnel must stay down even when
                        // started from the tile or the boot receiver.
                        .putBoolean("blocked", args["blocked"] == true)
                        .apply()
                    result.success(null)
                }
                "installApk" -> {
                    val path = (call.arguments as? Map<*, *>)?.get("path")?.toString()
                    if (path.isNullOrBlank()) {
                        result.error("path", "missing apk path", null)
                    } else if (!verifyApkSigner(ctx, path)) {
                        // Phase 3.7: never hand an APK to the installer
                        // unless its signer is ours — verified here, at
                        // the last step, not only earlier in the flow.
                        result.error("signer", "APK signer does not match this app", null)
                    } else if (!installApk(ctx, path)) {
                        result.error("path", "APK path is outside the updates directory", null)
                    } else {
                        result.success(true)
                    }
                }
                "openBattery" -> {
                    try {
                        val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                        activity.startActivity(intent)
                    } catch (_: Exception) {
                        activity.startActivity(Intent(Settings.ACTION_SETTINGS))
                    }
                    result.success(null)
                }
                "openVpnSettings" -> {
                    try {
                        activity.startActivity(Intent("android.net.vpn.SETTINGS"))
                    } catch (_: Exception) {
                        activity.startActivity(Intent(Settings.ACTION_SETTINGS))
                    }
                    result.success(null)
                }
                // Xray engine (Android only): the Dart side talks to the
                // xray.aar core through XrayCoreManager, on this same engine
                // channel — never through the Aether "start" path above, so
                // the two engines can never run at the same time by accident.
                "startXray" -> {
                    ensureNotificationPermission(activity)
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                    val config = "${args["config"] ?: ""}"
                    val mode = "${args["mode"] ?: "vpn"}"
                    XrayCoreManager.start(ctx, config, mode, args["killSwitch"] != false, result)
                }
                "stopXray" -> {
                    XrayCoreManager.stop(ctx)
                    result.success(null)
                }
                "xrayStatus" -> result.success(XrayCoreManager.status())
                else -> result.notImplemented()
            }
        }
        eventChannel = EventChannel(engine.dartExecutor.binaryMessenger, EVENTS)
        eventChannel?.setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    sinks.add(events)
                }

                override fun onCancel(arguments: Any?) {
                    sinks.clear()
                }
            }
        )
    }

    /**
     * The engine/activity pair is going away: drop every reference that
     * would leak the Activity or deliver events into a dead sink. A
     * pending VPN-consent result is completed (as refused) rather than
     * left hanging. Called from MainActivity.cleanUpFlutterEngine.
     */
    fun detach(activity: Activity) {
        if (this.activity !== activity) return
        this.activity = null
        appContext = null
        methodChannel?.setMethodCallHandler(null)
        methodChannel = null
        eventChannel?.setStreamHandler(null)
        eventChannel = null
        sinks.clear()
        try {
            vpnResult?.success(false)
        } catch (_: Exception) {
        }
        vpnResult = null
    }

    /**
     * API 33+ hides the foreground-service notification (with its
     * Disconnect action) until POST_NOTIFICATIONS is granted. Ask once,
     * before the first connect; if the user declines, the tunnel still
     * runs and disconnect stays available in-app — never block connect
     * on a notification permission.
     */
    private fun ensureNotificationPermission(activity: Activity) {
        if (Build.VERSION.SDK_INT < 33) return
        if (activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val prefs = activity.getSharedPreferences(
            NimbusVpnService.PREFS,
            Context.MODE_PRIVATE,
        )
        if (prefs.getBoolean("notifPermRequested", false)) return
        prefs.edit().putBoolean("notifPermRequested", true).apply()
        try {
            activity.requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                25,
            )
        } catch (_: Exception) {
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int) {
        if (requestCode != 24) return
        vpnResult?.success(resultCode == Activity.RESULT_OK)
        vpnResult = null
    }

    fun emit(payload: Map<String, Any?>) {
        // Main-thread delivery without holding an Activity; dead sinks
        // are dropped instead of throwing into the service.
        mainHandler.post {
            sinks.forEach { sink ->
                try {
                    sink.success(payload)
                } catch (_: Exception) {
                    sinks.remove(sink)
                }
            }
        }
    }

    private fun prepare(activity: Activity, result: MethodChannel.Result) {
        ensureNotificationPermission(activity)
        val intent = VpnService.prepare(activity)
        if (intent == null) {
            result.success(true)
            return
        }
        // A second prepare while one is pending must not orphan the
        // first caller's result.
        try {
            vpnResult?.success(false)
        } catch (_: Exception) {
        }
        vpnResult = result
        activity.startActivityForResult(intent, 24)
    }

    private fun installApk(context: Context, path: String): Boolean {
        val file = File(path)
        // Phase 3.7: only files under our updates/ cache dirs may be
        // shared through the FileProvider (mirrors file_paths.xml).
        val canonical = file.canonicalPath
        val roots = listOfNotNull(
            File(context.cacheDir, "updates"),
            context.externalCacheDir?.let { File(it, "updates") },
        ).map { it.canonicalPath + File.separator }
        if (roots.none { canonical.startsWith(it) }) return false
        val uri = if (Build.VERSION.SDK_INT >= 24) {
            FileProvider.getUriForFile(context, "${context.packageName}.files", file)
        } else {
            Uri.fromFile(file)
        }
        val intent = Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
        intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
        return true
    }

    /**
     * The apps a user can actually open, which is what a split-tunnel list is
     * about. The old version dropped every `FLAG_SYSTEM` package, which on most
     * phones also drops the preinstalled browser — the one app people most
     * often want on the bypass list. Preinstalled apps are included now and
     * marked, so the picker can filter them while still showing the ones the
     * user has already selected.
     */
    private fun listApps(context: Context): List<Map<String, String>> {
        val pm = context.packageManager
        val launcher = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val appInfos = pm.queryIntentActivities(launcher, 0)
            .mapNotNull { it.activityInfo?.applicationInfo }
            .distinctBy { it.packageName }
            .ifEmpty { pm.getInstalledApplications(0) }
        return appInfos
            .map { info ->
                val preinstalled = info.flags and
                    (ApplicationInfo.FLAG_SYSTEM or ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0
                mapOf(
                    "package" to info.packageName,
                    "label" to (info.loadLabel(pm)?.toString() ?: info.packageName),
                    "system" to if (preinstalled) "1" else "0",
                )
            }
            .sortedBy { it["label"] }
    }

    private fun isWifi(context: Context): Boolean {
        val cm = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return false
        val capabilities = cm.getNetworkCapabilities(cm.activeNetwork) ?: return false
        return capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
    }

    private fun ownSignature(context: Context): Signature? {
        val info: PackageInfo = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                context.packageManager.getPackageInfo(
                    context.packageName,
                    PackageManager.GET_SIGNING_CERTIFICATES,
                )
            } else {
                @Suppress("DEPRECATION")
                context.packageManager.getPackageInfo(
                    context.packageName,
                    PackageManager.GET_SIGNATURES,
                )
            }
        } catch (_: PackageManager.NameNotFoundException) {
            return null
        }
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners?.firstOrNull()
        } else {
            @Suppress("DEPRECATION")
            info.signatures?.firstOrNull()
        }
    }

    private fun verifyApkSigner(context: Context, path: String): Boolean {
        val own = ownSignature(context) ?: return false
        val downloaded = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                context.packageManager.getPackageArchiveInfo(
                    path,
                    PackageManager.GET_SIGNING_CERTIFICATES,
                )
            } else {
                @Suppress("DEPRECATION")
                context.packageManager.getPackageArchiveInfo(
                    path,
                    PackageManager.GET_SIGNATURES,
                )
            }
        } catch (_: Exception) {
            return false
        } ?: return false
        val theirs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            downloaded.signingInfo?.apkContentsSigners?.firstOrNull()
        } else {
            @Suppress("DEPRECATION")
            downloaded.signatures?.firstOrNull()
        }
        return theirs != null && own.toByteArray().contentEquals(theirs.toByteArray())
    }
}
