package pm.dnschanger.nimbus

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.VpnService
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.service.quicksettings.TileService
import android.system.Os
import android.util.Log
import androidx.core.app.NotificationCompat
import hev.htproxy.TProxyService
import java.io.BufferedReader
import java.io.File
import java.io.FileWriter
import java.io.InputStreamReader
import java.net.InetSocketAddress
import java.net.Socket
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.locks.ReentrantLock

/**
 * Device VPN / local SOCKS harness around the Tunnel core.
 *
 * Lifecycle is deliberately staged:
 *
 *  1. stale cores from an older session are reaped — one wedged instance that
 *     still owns :1819 used to make every later Connect report "connected"
 *     against a core that carries nothing;
 *  2. the core is configured through environment variables only;
 *  3. readiness means a real SOCKS5 method-selection handshake, not a bare
 *     TCP accept;
 *  4. MASQUE HTTP/3 gets a short primary window and then falls back to the
 *     HTTP/2 carrier, because networks that drop QUIC only pass TCP 443;
 *  5. "connected" is only published after a real HTTP request completes
 *     through the tunnel — the false-Connected the old build showed (no key
 *     icon, nothing working) came from skipping exactly this gate;
 *  6. a broken gateway becomes an explicit error with the core's own log
 *     lines attached, never an endless spinner.
 */
class NimbusVpnService : VpnService() {
    /** Every worker gets an uncaught-exception guard: a stray
     *  InterruptedException (or any bug) in a pool thread must be logged,
     *  never silently kill the monitor/start pipeline it was running. */
    private val io: ExecutorService = Executors.newCachedThreadPool { r ->
        Thread(r).apply {
            setUncaughtExceptionHandler { _, e ->
                Log.e(TAG, "VPN worker thread died", e)
            }
        }
    }

    /** Serializes the start pipeline against stop/revoke teardown.
     *  Stop first invalidates the generation (the pipeline checks it at
     *  every stage and aborts), then waits on this lock, so teardown can
     *  never run concurrently with establish/core-start and leak or
     *  double-own the TUN, bridge, or core. FGS promotion happens in
     *  onStartCommand, before this lock is ever taken. */
    private val pipelineLock = ReentrantLock()
    private val teardownLock = Any()
    @Volatile private var destroyed: Boolean = false
    @Volatile private var tun: ParcelFileDescriptor? = null
    @Volatile private var core: Process? = null
    // PID of the core this service instance spawned; never reaped as "orphan".
    private val childPid = java.util.concurrent.atomic.AtomicLong(-1)
    @Volatile private var download: Long = 0
    @Volatile private var upload: Long = 0
    @Volatile private var endpoint: String = ""
    @Volatile private var protocol: String = "masque"
    @Volatile private var socksPort: Int = 1819
    // The SOCKS listener device traffic goes through: the hop's own
    // listener in chain mode, else the tunnel's. The core's own listener
    // stays on [socksPort] (the hop's upstream); the TUN bridge, the LAN
    // share and the traffic validation all use this port.
    @Volatile private var devicePort: Int = 1819
    @Volatile private var tunMtu: Int = 1400
    @Volatile private var bridgeStarted: Boolean = false
    // Phase 3.1: the user's fail-closed setting. Read from every start
    // intent (and persisted for tile/boot restarts); default on.
    @Volatile private var killSwitch: Boolean = true
    @Volatile private var vpnMode: Boolean = true
    @Volatile private var h3GatewayUnavailable: Boolean = false
    @Volatile private var lastCoreError: String = ""
    private val lanProxy = LanProxyServer()
    private val generation = AtomicLong(0)

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // Promote synchronously on EVERY path, before dispatching work:
        // callers use startForegroundService(), and promotion used to
        // happen inside the io-dispatched, lock-held start pipeline —
        // a previous pipeline holding the lock (validation can take
        // minutes) or a path that never promoted meant
        // ForegroundServiceDidNotStartInTimeException and a dead process.
        promote()
        when (intent?.action) {
            ACTION_STOP -> {
                try {
                    io.execute { stopTunnelFromIntent() }
                } catch (_: Exception) {
                    stopSelf()
                }
            }
            ACTION_START, null -> {
                if (isRetired()) {
                    // A newer release exists: starting the tunnel here would
                    // keep a retired build alive without the UI ever knowing.
                    sendLog("a newer release is available — refusing to start this build")
                    stopSelf()
                    return START_NOT_STICKY
                }
                if (intent == null) {
                    // System restart with no fresh user action: only
                    // reconnect when the user opted into auto-connect AND
                    // VPN consent is still live. Never resurrect a tunnel
                    // the user revoked or never asked to auto-start.
                    val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
                    if (!prefs.getBoolean("autoConnect", false) ||
                        VpnService.prepare(this) != null
                    ) {
                        sendLog("restart without auto-connect/consent — staying down")
                        stopSelf()
                        return START_NOT_STICKY
                    }
                }
                val extras = intent?.extras ?: lastExtras ?: extrasFromPrefs()
                val mode = extras?.getString(EXTRA_MODE) ?: "vpn"
                if (mode == "vpn" && VpnService.prepare(this) != null) {
                    // Tile/widget/boot start after consent was revoked:
                    // fail cleanly instead of establishing into the void.
                    lastCoreError = "VPN permission not granted"
                    publishPhase("error", lastCoreError)
                    publishChrome()
                    stopSelf()
                    return START_NOT_STICKY
                }
                if (intent?.extras != null) lastExtras = Bundle(intent.extras!!)
                try {
                    io.execute { startTunnel(extras) }
                } catch (_: Exception) {
                    stopSelf()
                }
            }
            else -> {
                sendLog("unknown start action ${intent?.action} — staying down")
                stopSelf()
            }
        }
        // NOT_STICKY: a killed service must not auto-reconnect without
        // the consent/auto-connect gate above ever running.
        return START_NOT_STICKY
    }

    private fun promote() {
        try {
            startForegroundCompat()
        } catch (e: Exception) {
            Log.e(TAG, "Could not promote NimbusVpnService to foreground", e)
        }
    }

    override fun onRevoke() {
        // Another VPN app (or the system) took the tunnel: tear down
        // core/bridge/TUN and publish it, instead of leaving a core
        // running against a revoked interface.
        sendLog("VPN revoked by the system — tearing down")
        generation.incrementAndGet()
        running.set(false)
        publishPhase("disconnected", "")
        try {
            io.execute { stopTunnelFromIntent() }
        } catch (_: Exception) {
            stopSelf()
        }
        super.onRevoke()
    }

    override fun onDestroy() {
        destroyed = true
        generation.incrementAndGet()
        running.set(false)
        flushLogs()
        publishPhase("disconnected", "")
        publishChrome()
        if (pipelineLock.tryLock()) {
            try {
                teardownQuiet()
            } finally {
                pipelineLock.unlock()
            }
        }
        // Else a start pipeline holds the lock: the generation bump
        // makes it abort and tear down its own resources (bail()).
        // shutdown(), not shutdownNow(): queued bridge/TUN close work
        // must still run so the fd is not leaked or closed under HEV.
        io.shutdown()
        super.onDestroy()
    }

    /// Set by the app whenever the release feed reports a newer build.
    private fun isRetired(): Boolean =
        getSharedPreferences(PREFS, MODE_PRIVATE).getBoolean("blocked", false)

    private fun isCurrent(session: Long): Boolean =
        running.get() && generation.get() == session

    // ------------------------------------------------------------------
    // Start pipeline
    // ------------------------------------------------------------------

    private fun startTunnel(extras: Bundle?) {
        if (destroyed) return
        // Serialize pipelines against each other and against stop:
        // two rapid ACTION_START intents must not run two concurrent
        // bodies (they would reap each other's cores), and a stop must
        // not tear down resources a pipeline is mid-establish on.
        pipelineLock.lock()
        try {
            startTunnelLocked(extras)
        } finally {
            pipelineLock.unlock()
        }
    }

    private fun startTunnelLocked(extras: Bundle?) {
        // A stale error from a previous session must not leak into this one.
        lastCoreError = ""
        // A repeated Connect restarts cleanly instead of stacking on top of a
        // half-dead session: invalidate the old generation, tear it down
        // quietly, then take a fresh session id for this pipeline.
        generation.incrementAndGet()
        val wasRunning = running.get()
        running.set(false)
        if (wasRunning) teardownQuiet()
        val session = generation.incrementAndGet()
        running.set(true)
        publishPhase("preparing", "Preparing")
        startForegroundCompat()
        try {
            val envLines = extras?.getStringArrayList(EXTRA_ENV) ?: arrayListOf()
            val env = parseEnvironment(envLines)
            protocol = value(env, "AETHER_PROTOCOL",
                extras?.getString(EXTRA_PROTOCOL) ?: "masque")
            val transport = value(env, "AETHER_MASQUE_HTTP2", if ("h2" == extras?.getString(EXTRA_TRANSPORT)) "1" else "0")
            val mode = extras?.getString(EXTRA_MODE) ?: "vpn"
            vpnMode = mode == "vpn"
            killSwitch = extras?.getBoolean(EXTRA_KILL, true) != false
            val dns = extras?.getBoolean(EXTRA_DNS, true) != false
            val splitMode = extras?.getString(EXTRA_SPLIT_MODE) ?: "off"
            val splitApps = extras?.getStringArrayList(EXTRA_SPLIT_APPS) ?: arrayListOf()
            // Clamp like devicePort below: a stale/corrupt extra (0, negative,
            // >65535) would otherwise be baked into AETHER_SOCKS and every
            // socket connect, failing the whole session opaquely.
            socksPort = (extras?.getInt(EXTRA_SOCKS_PORT, 1819) ?: 1819)
                .takeIf { it in 1024..65535 } ?: 1819
            // The app sends this explicitly; a stale intent (QS tile / boot
            // receiver with prefs from before the chain fix) does not have
            // it, so fall back to the env the app already sends — a chain
            // hop's bind address names its listener. Never guess: anything
            // else falls back to the core's own listener.
            devicePort = extras?.getInt(EXTRA_DEVICE_PORT, -1)
                ?.takeIf { it in 1024..65535 }
                ?: devicePortFromEnv(env, socksPort)
            tunMtu = extras?.getInt(EXTRA_MTU, 1400) ?: 1400
            val bypassLan = extras?.getBoolean(EXTRA_BYPASS_LAN, true) != false
            val ipv6 = extras?.getBoolean(EXTRA_IPV6, false) == true
            val lanShare = extras?.getBoolean(EXTRA_LAN_SHARE, false) == true

            val bin = File(applicationInfo.nativeLibraryDir, "libaether.so")
            if (!bin.isFile) {
                throw IllegalStateException("Tunnel core is missing for this device architecture")
            }

            // One stale core that outlived its session still owns the SOCKS
            // port and its upstream sockets; clearing it is what makes a
            // repeated Connect deterministic.
            reapOrphanedCores()
            awaitSocksPortReleased()

            env["AETHER_CONFIG"] = File(filesDir, "aether.toml").absolutePath
            env["AETHER_SOCKS"] = "127.0.0.1:$socksPort"
            env["TMPDIR"] = cacheDir.absolutePath
            // Psiphon/Tor helper binaries: the release stages them as
            // libpsiphon.so / liblyrebird.so in the native library dir
            // (fetch_cores.sh). The core cannot find them on its own — it
            // looks next to its binary, in ./pt, or on PATH — so point at
            // them explicitly. Without psiphon-tunnel-core Psiphon dies at
            // startup ("psiphon needs the psiphon-tunnel-core console
            // client"); without lyrebird Tor can only use plain bridges.
            resolveHelper("libpsiphon.so")?.let {
                env["AETHER_PSIPHON_BIN"] = it
            }
            resolveHelper("liblyrebird.so")?.let {
                env["AETHER_TOR_PT"] = "obfs4=$it"
                env["AETHER_TOR_PT_DIR"] = File(it).parent ?: ""
            }
            // Psiphon/Tor are slow starters (Psiphon up to 180 s, Tor's
            // bootstrap plus bridges a minute or two). The plain validation
            // gives up after ~30 s and then re-rolls the core — for a
            // standalone or reverse hop there is no gateway to re-roll, and
            // restarting only resets the bootstrap clock. A chain hop is
            // slow for the same reason: the hop starts after the tunnel,
            // and "connected" is only honest once the hop itself serves.
            val slowHop = env["AETHER_PSIPHON"] == "only" ||
                env["AETHER_TOR"] == "only" ||
                env["AETHER_PSIPHON"] == "reverse" ||
                env["AETHER_TOR"] == "reverse" ||
                env["AETHER_PSIPHON"] == "chain" ||
                env["AETHER_TOR"] == "chain"
            val chainHop = env["AETHER_PSIPHON"] == "chain" ||
                env["AETHER_TOR"] == "chain"
            // Persist before any failure path so QS tile / boot auto-connect
            // reuse the last request.
            persistLast(extras, envLines)

            if (!startCoreWithMasqueFallback(bin, env, transport, session)) return bail(session)

            if (lanShare) {
                val lanPort = if (socksPort in 1..65534) socksPort + 1 else 1820
                if (lanProxy.start(lanPort, "127.0.0.1", devicePort)) {
                    emit(
                        "lan",
                        "connected",
                        "${lanProxy.address}:${lanProxy.port}|${lanProxy.username}|${lanProxy.password}",
                    )
                }
            }

            if (mode == "vpn") {
                if (!establishVpn(dns, bypassLan, ipv6, splitMode, splitApps, session, env)) {
                    return bail(session)
                }
            }

            publishPhase("securing", "Verifying the tunnel")
            // In chain mode the validation goes through the HOP's listener
            // (see validateTrafficReady): the tunnel alone proves nothing
            // about the device path. Bounded below the app's 300 s connect
            // budget — 4 attempts x 3 targets x ~12 s worst case — so a hop
            // that never comes up fails here with the slow-hop message
            // instead of the app timing out first with a bare "timeout".
            if (!validateTrafficReady(
                    session,
                    attempts = if (slowHop) {
                        if (chainHop) 4 else 10
                    } else {
                        2
                    },
                    readTimeoutMs = if (slowHop) {
                        if (chainHop) 12_000 else 15_000
                    } else {
                        8_000
                    },
                )) {
                if (slowHop) {
                    // No gateway to re-roll here: the hop itself is still
                    // bootstrapping, and restarting it only resets its clock.
                    throw IllegalStateException(
                        "Psiphon/Tor did not come up in time — it may be blocked on this network",
                    )
                }
                // The gateway answered but carries no traffic: re-roll the
                // endpoint in place once (core restart only, TUN stays).
                sendLog("Gateway cannot carry traffic; re-rolling endpoint")
                stopCoreOnly()
                awaitSocksPortReleased()
                if (!isCurrent(session)) {
                    bail(session)
                    return
                }
                if (!startCoreWithMasqueFallback(bin, env, transport, session)) return bail(session)
                if (!validateTrafficReady(session, attempts = 1)) {
                    throw IllegalStateException(
                        "Real traffic validation failed — the gateway cannot carry traffic",
                    )
                }
            }
            if (!isCurrent(session)) {
                bail(session)
                return
            }

            publishChrome()
            publishPhase(
                "connected",
                if (mode == "vpn") "Device VPN active" else "SOCKS5 127.0.0.1:$devicePort",
            )
            io.execute { monitor(session, mode) }
        } catch (e: Throwable) {
            Log.e(TAG, "start failed", e)
            lastCoreError = e.message ?: "start failed"
            if (generation.get() != session) {
                // Stopped/superseded mid-start: resources are this
                // session's (pipelineLock), tear them down quietly.
                teardownQuiet()
            } else if (running.get()) {
                emit("status", "error", lastCoreError)
                stopTunnelQuietFail(session)
            }
        }
    }

    private fun bail(session: Long) {
        if (generation.get() == session) {
            stopTunnelQuietFail(session)
        } else {
            // Stop (or a newer start) superseded this session while it
            // held pipelineLock: its TUN/bridge/core are still ours to
            // release — skipping teardown here is the stop/start leak.
            teardownQuiet()
        }
    }

    /**
     * Failure teardown from inside the start pipeline: reports the error.
     *
     * Phase 3.1 fail-closed: with the kill switch on and a TUN already
     * established, a fatal failure keeps the (blocking) TUN up and the
     * service in the foreground instead of closing the interface and
     * dropping the device onto the raw line. The dead core/bridge means
     * packets die inside the TUN. The block ends only on an explicit
     * user stop (ACTION_STOP) or the next start, which tears this TUN
     * down before re-establishing. `running` stays true so the status
     * poll reports the error phase, not a clean disconnect.
     */
    private fun stopTunnelQuietFail(session: Long) {
        if (generation.get() != session) {
            // A user stop already superseded this session: never keep a
            // kill-switch block (or publish an error) over their stop.
            teardownQuiet()
            return
        }
        if (killSwitch && vpnMode && tun != null) {
            stopCoreOnly()
            try {
                lanProxy.stop()
            } catch (_: Throwable) {
            }
            if (lastCoreError.isNotEmpty()) {
                emit("status", "error", lastCoreError)
            }
            publishPhase("error", lastCoreError)
            sendLog("kill switch: tunnel failed — traffic stays blocked " +
                "until you disconnect or reconnect")
            try {
                startForegroundCompat("Blocked — kill switch")
            } catch (_: Throwable) {
            }
            publishChrome()
            return
        }
        running.set(false)
        teardownQuiet()
        if (lastCoreError.isNotEmpty()) {
            emit("status", "error", lastCoreError)
        }
        publishPhase("disconnected", "")
        publishChrome()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun parseEnvironment(lines: List<String>): LinkedHashMap<String, String> {
        val env = LinkedHashMap<String, String>()
        for (line in lines) {
            val i = line.indexOf('=')
            if (i > 0) env[line.substring(0, i)] = line.substring(i + 1)
        }
        if (env.isEmpty()) {
            env["AETHER_PROTOCOL"] = "masque"
            env["AETHER_SCAN"] = "balanced"
            env["AETHER_IP"] = "v4"
            env["AETHER_NOIZE"] = "balanced"
            env["AETHER_LOG_LEVEL"] = "info"
            env["AETHER_QUICK_RECONNECT"] = "1"
            env["AETHER_MASQUE_HTTP2"] = "0"
            env["AETHER_MASQUE_MTU"] = tunMtu.toString()
        }
        return env
    }

    private fun value(env: Map<String, String>, key: String, fallback: String): String =
        env[key]?.takeIf { it.isNotBlank() } ?: fallback

    /**
     * Device port from the env, for intents that predate the devicePort
     * extra (QS tile / boot receiver with prefs from before the chain fix):
     * a chain hop's bind address names its listener. Anything else — a
     * reverse hop, a standalone mode, a plain tunnel — uses the core's own
     * listener, so the fallback is the SOCKS port.
     */
    private fun devicePortFromEnv(env: Map<String, String>, fallback: Int): Int {
        val bind = when {
            env["AETHER_PSIPHON"] == "chain" -> env["AETHER_PSIPHON_BIND"]
            env["AETHER_TOR"] == "chain" -> env["AETHER_TOR_BIND"]
            else -> null
        } ?: return fallback
        return bind.substringAfterLast(':').toIntOrNull()
            ?.takeIf { it in 1024..65535 } ?: fallback
    }

    // ------------------------------------------------------------------
    // Core process management
    // ------------------------------------------------------------------

    /**
     * Absolute path of a staged Psiphon/Tor helper binary, or null when this
     * install does not have it. Prefers the copy in the native library dir
     * (extracted with the APK); when that copy cannot be executed from its
     * install location, copies it into our private dir and runs it from
     * there instead.
     */
    private fun resolveHelper(name: String): String? {
        val lib = File(applicationInfo.nativeLibraryDir, name)
        if (lib.isFile) {
            try {
                lib.setExecutable(true)
            } catch (_: Exception) {
            }
            if (lib.canExecute()) return lib.absolutePath
            try {
                val dest = File(File(filesDir, "pt"), name)
                dest.parentFile?.mkdirs()
                if (!dest.isFile || dest.length() != lib.length()) {
                    lib.copyTo(dest, overwrite = true)
                }
                dest.setExecutable(true)
                if (dest.canExecute()) return dest.absolutePath
            } catch (_: Exception) {
            }
        }
        sendLog("helper binary $name is not available on this install")
        return null
    }

    private fun startCore(bin: File, env: Map<String, String>): Process {
        val builder = ProcessBuilder(bin.absolutePath)
        builder.directory(filesDir)
        builder.redirectErrorStream(true)
        val pbEnv = builder.environment()
        env.forEach { (k, v) -> pbEnv[k] = v }
        val process = builder.start()
        core = process
        childPid.set(process.aetherPid())
        sendLog("Tunnel core started (${Build.SUPPORTED_ABIS.firstOrNull() ?: "abi"})")
        val reader = Thread({ readCoreLogs(process) }, "core-log-reader")
        reader.isDaemon = true
        reader.start()
        return process
    }

    /**
     * MASQUE over HTTP/3 gets [MASQUE_H3_PRIMARY_MS] first; when QUIC cannot
     * get through — explicitly ("no usable masque gateway") or by timeout —
     * the same attempt restarts on the HTTP/2 carrier. Other protocols just
     * get the full [SOCKS_TIMEOUT_MS].
     */
    private fun startCoreWithMasqueFallback(
        bin: File,
        env: MutableMap<String, String>,
        transport: String,
        session: Long,
    ): Boolean {
        val deadline = System.currentTimeMillis() + SOCKS_TIMEOUT_MS
        val masqueH3 = "masque" == protocol && transport != "1"
        val masqueMimH3 = "mim" == protocol && transport != "1"
        h3GatewayUnavailable = false
        startCore(bin, env)
        val primary = if (masqueH3 || masqueMimH3) {
            System.currentTimeMillis() + MASQUE_H3_PRIMARY_MS
        } else {
            deadline
        }
        if (waitForSocks(primary, session)) return true
        if (!isCurrent(session)) return false
        if (!masqueH3 && !masqueMimH3) {
            if (lastCoreError.isEmpty()) {
                lastCoreError = "SOCKS5 listener did not start in time"
            }
            sendLog(lastCoreError)
            return false
        }
        sendLog(
            if (h3GatewayUnavailable) {
                "MASQUE HTTP/3 gateway scan found nothing; retrying on HTTP/2"
            } else {
                "MASQUE HTTP/3 did not establish; retrying on HTTP/2"
            },
        )
        stopCoreOnly()
        awaitSocksPortReleased()
        if (!isCurrent(session)) return false
        env["AETHER_MASQUE_HTTP2"] = "1"
        publishPhase("scanning", "MASQUE HTTP/2")
        startCore(bin, env)
        if (waitForSocks(deadline, session)) return true
        if (lastCoreError.isEmpty()) {
            lastCoreError = "SOCKS5 listener did not start in time"
        }
        sendLog(lastCoreError)
        return false
    }

    private fun readCoreLogs(process: Process) {
        try {
            BufferedReader(InputStreamReader(process.inputStream)).use { reader ->
                var line: String?
                while (reader.readLine().also { line = it } != null) {
                    val text = line ?: continue
                    emit("log", null, text)
                    val lower = text.lowercase(Locale.US)
                    if (lower.contains("no usable masque gateway found")) {
                        h3GatewayUnavailable = true
                    }
                    if (lower.contains("error") || lower.contains("failed")) {
                        lastCoreError = text
                    }
                    if (lower.contains("identity ready") || lower.contains("hunting for")) {
                        publishPhase("scanning", "Scanning for a gateway")
                    }
                    if (lower.contains("validated") || lower.contains("passed handshake")) {
                        publishPhase("securing", "Gateway verified")
                    }
                    // Phase 3.4: only the core's structured endpoint line
                    // names the upstream. A generic peer/endpoint/using
                    // heuristic lets remote-influenced log text (Tor
                    // relays, Psiphon entries) pose as our endpoint.
                    Regex("""AETHER_ENDPOINT=(\d{1,3}(?:\.\d{1,3}){3})(?::\d+)?""")
                        .find(text)?.groupValues?.get(1)?.let { ip ->
                            if (!ip.startsWith("127.") &&
                                !ip.startsWith("198.18.") &&
                                ip != "0.0.0.0" &&
                                ip.split(".").all { (it.toIntOrNull() ?: 256) <= 255 }
                            ) {
                                endpoint = ip
                            }
                        }
                }
            }
        } catch (e: Exception) {
            if (running.get()) sendLog("Tunnel-core log stream closed: ${e.message}")
        }
    }

    /** SOCKS5 greeting, the minimum honest readiness signal. */
    private fun socksHandshakeSucceeds(): Boolean {
        return try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress("127.0.0.1", socksPort), 250)
                socket.soTimeout = 600
                socket.getOutputStream().write(byteArrayOf(5, 1, 0))
                socket.getOutputStream().flush()
                val greeting = ByteArray(2)
                var off = 0
                while (off < 2) {
                    val n = socket.getInputStream().read(greeting, off, 2 - off)
                    if (n < 0) return false
                    off += n
                }
                greeting[0].toInt() == 5 && greeting[1].toInt() == 0
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun waitForSocks(deadlineMs: Long, session: Long): Boolean {
        while (isCurrent(session) && System.currentTimeMillis() < deadlineMs) {
            if (h3GatewayUnavailable) return false
            val process = core
            if (process != null && !process.isAlive) {
                // Give the log reader a moment to capture the core's own
                // error line before composing the message, or the user only
                // ever sees the bare exit code.
                try {
                    Thread.sleep(300)
                } catch (_: InterruptedException) {
                    return false
                }
                lastCoreError = "Tunnel core exited (${process.exitValueSafely()})" +
                    lastCoreError.let { if (it.isEmpty()) "" else ": $it" }
                return false
            }
            if (socksHandshakeSucceeds()) return true
            try {
                Thread.sleep(120)
            } catch (_: InterruptedException) {
                return false
            }
        }
        return false
    }

    /// PID of the spawned core process. `Process.pid()` does not exist on the
    /// Android runtime, so scan /proc for the child whose parent (stat field 4)
    /// is our own pid and whose cmdline matches this core binary.
    private fun Process.aetherPid(): Long {
        return try {
            val mine = android.os.Process.myPid()
            File("/proc").listFiles { f -> f.name.all { it.isDigit() } }
                ?.firstOrNull { dir ->
                    try {
                        val stat = File(dir, "stat").readText()
                        val ppid = stat.substringAfterLast(") ")?.trim()
                            ?.split(" ")?.getOrNull(1)?.toLongOrNull()
                        ppid == mine.toLong() &&
                            File(dir, "cmdline").readText().contains("libaether.so")
                    } catch (_: Exception) { false }
                }?.name?.toLongOrNull() ?: -1L
        } catch (_: Exception) { -1L }
    }
    private fun Process.exitValueSafely(): String =
        try {
            exitValue().toString()
        } catch (_: IllegalThreadStateException) {
            "running"
        }

    /**
     * Kills stale cores from previous sessions. They share nothing with this
     * process, so the only safe handle is /proc: every tunnel-core child's cmdline
     * is the libaether.so absolute path.
     */
    private fun reapOrphanedCores() {
        val mine = android.os.Process.myPid()
        val selfExe = try {
            File("/proc/self/exe").canonicalPath
        } catch (_: Exception) {
            ""
        }
        File("/proc").listFiles { f -> f.name.all { it.isDigit() } }?.forEach { procDir ->
            val pid = procDir.name.toIntOrNull() ?: return@forEach
            if (pid == mine) return@forEach
            // Never touch the zygote/app process itself. Check identity BEFORE
            // killing, otherwise the check is dead code and a concurrent start
            // can reap its own freshly spawned core.
            if (childPid.get() == pid.toLong()) return@forEach
            try {
                val cmdline = File(procDir, "cmdline").readText()
                if (selfExe.isNotEmpty() && cmdline.startsWith(selfExe)) return@forEach
                if (cmdline.contains("libaether.so")) {
                    Log.w(TAG, "reaping orphaned Tunnel core pid=$pid")
                    android.os.Process.killProcess(pid)
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun awaitSocksPortReleased() {
        val deadline = System.currentTimeMillis() + 5_000L
        while (System.currentTimeMillis() < deadline) {
            if (!socksHandshakeSucceeds()) return
            reapOrphanedCores()
            try {
                Thread.sleep(150)
            } catch (_: InterruptedException) {
                return
            }
        }
    }

    private fun stopCoreOnly() {
        val process = core ?: return
        core = null
        try {
            process.destroy()
        } catch (_: Exception) {
        }
        io.execute {
            try {
                if (!process.waitFor(2, TimeUnit.SECONDS)) {
                    process.destroyForcibly()
                    process.waitFor(2, TimeUnit.SECONDS)
                }
            } catch (_: Exception) {
            }
        }
    }

    // ------------------------------------------------------------------
    // TUN establishment (mirrors the reference client's Builder choices)
    // ------------------------------------------------------------------

    private fun establishVpn(
        dns: Boolean,
        bypassLan: Boolean,
        ipv6: Boolean,
        splitMode: String,
        splitApps: List<String>,
        session: Long,
        env: Map<String, String>,
    ): Boolean {
        val builder = Builder()
            .setSession("VoidrauVPN")
            .setMtu(tunMtu)
            // Phase 3.1: honor the kill switch. Blocking mode makes
            // writes to the TUN wait instead of erroring while the core
            // restarts, so apps stall inside the tunnel instead of
            // failing over to the raw line.
            .setBlocking(killSwitch)
            .addAddress("198.18.0.1", 30)
        // Phase 3.2: always capture IPv6, even when the user did not ask
        // for IPv6 forwarding. Without ::/0, dual-stack traffic (incl.
        // v6 DNS) bypasses the tunnel entirely; with it, v6 enters the
        // bridge and is forwarded or dropped there (fail closed),
        // mirroring iOS. The ULA address is the TUN's own v6 identity.
        builder.addAddress("fc00::1", 126)
        builder.addRoute("::", 0)
        if (bypassLan) {
            addPublicRoutes(builder)
        } else {
            builder.addRoute("0.0.0.0", 0)
        }
        // A Psiphon/Tor hop anywhere in the path makes the device egress
        // TCP-only: the hop's SOCKS listener has no UDP associate, so DNS
        // sent as UDP through the bridge dies while cached names keep
        // working ("some sites don't open"). HEV's mapdns answers lookups
        // locally with fake IPs and hands the bridge domain-name CONNECTs
        // instead, which ride TCP through the hop. Plain mode keeps the
        // real resolvers (UDP works there and stays untouched).
        // Active hop VALUES only (the tokens CoreLaunch sends): mere key
        // presence — "off", "", a stale pref — must not switch DNS into
        // mapdns mode. Compare values like the slowHop check does.
        val hopActive = env["AETHER_PSIPHON"] in HOP_VALUES ||
            env["AETHER_TOR"] in HOP_VALUES
        val useMapDns = hopActive
        if (useMapDns) {
            builder.addDnsServer(MAPDNS_ADDRESS)
            // Fake-IP destinations must reach the bridge even when LAN
            // bypass keeps reserved ranges out of the public routes.
            builder.addRoute(MAPDNS_NETWORK, 4)
            sendLog("DNS via HEV mapdns (TCP-only hop in path)")
        } else {
            // Tunnel DNS is forced, including in bypassLan mode: both
            // resolvers are public addresses covered by the public
            // routes, so lookups ride the tunnel. dns=false used to add
            // no resolver at all, leaving the system/LAN resolver
            // outside the tunnel in bypassLan mode — a DNS leak toggle.
            // It is retained in the extras/prefs for compatibility but
            // no longer opens that leak (fail closed).
            builder.addDnsServer("1.1.1.1")
            builder.addDnsServer("1.0.0.1")
            if (!dns) {
                sendLog("Private DNS off: tunnel DNS forced (no LAN resolver leak)")
            }
        }
        // Per-app routing. The app itself must stay out of the tunnel in
        // every mode except an explicit include-list that names it (never
        // auto-added): the core shares this UID, and routing the core's own
        // egress back into the TUN is a routing loop that looks exactly like
        // "connected but nothing works".
        if (splitMode != "include") {
            try {
                builder.addDisallowedApplication(packageName)
            } catch (_: Exception) {
            }
        }
        var included = 0
        for (pkg in splitApps.map { it.trim() }.filter { it.isNotEmpty() }) {
            if (pkg == packageName) continue
            try {
                when (splitMode) {
                    "include" -> builder.addAllowedApplication(pkg)
                    "exclude" -> builder.addDisallowedApplication(pkg)
                }
                included++
            } catch (_: Exception) {
            }
        }
        if (splitMode == "include" && included == 0) {
            lastCoreError = "Include-selected apps needs at least one valid app"
            emit("status", "error", lastCoreError)
            return false
        }

        val descriptor = try {
            builder.establish()
        } catch (e: Exception) {
            lastCoreError = "Android refused the VPN interface: ${e.message}"
            emit("status", "error", lastCoreError)
            return false
        }
        if (descriptor == null) {
            lastCoreError = "Android could not create the VPN interface"
            emit("status", "error", lastCoreError)
            return false
        }
        tun = descriptor

        // A previous bridge worker that has not finished makes upstream
        // TProxyStartService a silent no-op; never start on top of it.
        if (!awaitBridgeHandover(session)) {
            lastCoreError = "The previous tunnel bridge has not shut down yet"
            emit("status", "error", lastCoreError)
            return false
        }
        // HEV always gets the v6 identity to match the ::/0 capture
        // above (Phase 3.2), whatever the forwarding toggle says.
        val config = writeHevConfig(true, useMapDns, env)
        val started = try {
            TProxyService.TProxyStartService(config.absolutePath, descriptor.fd)
        } catch (e: UnsatisfiedLinkError) {
            lastCoreError = "The HEV JNI bridge could not be loaded"
            emit("status", "error", lastCoreError)
            return false
        }
        if (!started) {
            lastCoreError = "HEV tunnel failed to start"
            emit("status", "error", lastCoreError)
            return false
        }
        bridgeStarted = true
        sendLog("HEV TUN bridge started")
        return isCurrent(session)
    }

    private fun awaitBridgeHandover(session: Long): Boolean {
        val deadline = System.currentTimeMillis() + BRIDGE_HANDOVER_MS
        while (System.currentTimeMillis() < deadline) {
            if (!isCurrent(session)) return false
            val alive = try {
                TProxyService.TProxyIsRunning()
            } catch (_: Throwable) {
                false
            }
            if (!alive) return true
            try {
                TProxyService.TProxyStopService()
            } catch (_: Throwable) {
            }
            try {
                Thread.sleep(200)
            } catch (_: InterruptedException) {
                return false
            }
        }
        return false
    }

    /**
     * The bridge's YAML. Beyond the addresses this is where the device's own
     * throughput is decided: `tcp-buffer-size` is the splice buffer for every
     * TCP session and `udp-recv-buffer-size` the socket buffer for QUIC/DNS, so
     * the speed profile the user picked in the UI is honoured here too — the
     * core's own tier cannot help with traffic the bridge has not handed over
     * yet.
     */
    /**
     * `limit-nofile` for the bridge, clamped to this process's hard
     * RLIMIT_NOFILE. Android caps app processes at a 32768 hard limit on
     * typical devices, so the old fixed 65535 asked hev to raise the soft
     * limit past the hard cap — setrlimit cannot do that, and depending on
     * the bridge build the failure is silent or fatal. Asking for exactly
     * the hard limit gets every descriptor the OS will actually grant.
     * android.system.Os has no public getrlimit, so read the hard limit
     * from /proc/self/limits ("Max open files" row: soft, hard, units).
     * An unlimited hard limit keeps the 65535 ceiling; any parse failure
     * falls back to Android's typical 32768 hard cap.
     */
    private fun hevNoFileLimit(): Int {
        val hard = try {
            File("/proc/self/limits").readLines()
                .firstOrNull { it.startsWith("Max open files") }
                ?.split(Regex("\\s+"))
                ?.getOrNull(4)
                ?.toLongOrNull()
                ?: return 32768
        } catch (_: Throwable) {
            return 32768
        }
        return if (hard > 0) minOf(65535L, hard).toInt().coerceAtLeast(1) else 65535
    }

    private fun writeHevConfig(
        ipv6: Boolean,
        useMapDns: Boolean,
        env: Map<String, String>,
    ): File {
        val fast = env["AETHER_PERF_PROFILE"] == "high"
        val tcpBuffer = if (fast) 131072 else 65536
        // The TCP splice buffer is allocated on the worker's own stack, so the
        // stack has to grow with it (upstream's rule: size + 20480). The old
        // fixed 32768 with a 65536 buffer was an overflow waiting to happen.
        val stack = 20480 + tcpBuffer
        val udpRecv = if (fast) 1048576 else 524288
        val config = File(cacheDir, "hev.yml")
        FileWriter(config, false).use { writer ->
            writer.write("misc:\n")
            writer.write("  task-stack-size: $stack\n")
            writer.write("  tcp-buffer-size: $tcpBuffer\n")
            writer.write("  udp-recv-buffer-size: $udpRecv\n")
            writer.write("  max-session-count: 0\n")
            writer.write("  connect-timeout: 15000\n")
            writer.write("  limit-nofile: ${hevNoFileLimit()}\n")
            writer.write("  log-level: warn\n")
            writer.write("tunnel:\n")
            writer.write("  mtu: $tunMtu\n")
            writer.write("  ipv4: 198.18.0.1\n")
            if (ipv6) writer.write("  ipv6: 'fc00::1'\n")
            writer.write("  icmp: 'reply'\n")
            writer.write("socks5:\n")
            writer.write("  address: '127.0.0.1'\n")
            writer.write("  port: $devicePort\n")
            writer.write("  udp: 'udp'\n")
            if (useMapDns) {
                // Keys verified against hev-socks5-tunnel 2.17.1 (the pinned
                // build): mapdns answers A/AAAA locally from the fake-IP
                // network and the bridge CONNECTs by domain name, so DNS
                // never needs UDP through a TCP-only hop.
                writer.write("mapdns:\n")
                writer.write("  address: $MAPDNS_ADDRESS\n")
                writer.write("  port: 53\n")
                writer.write("  network: $MAPDNS_NETWORK\n")
                writer.write("  netmask: 240.0.0.0\n")
                writer.write("  cache-size: 10000\n")
            }
        }
        return config
    }

    /**
     * "0.0.0.0/0 minus local networks", the reference client's bypass-local
     * route table. The old hand-written list leaked 100.64.0.0/10 (carrier
     * NAT) and 198.18.0.0/15 (the TUN's own block!) into the tunnel.
     */
    private fun addPublicRoutes(builder: Builder) {
        val ranges = mutableListOf<Pair<Long, Long>>()
        fun add(cidr: String, prefix: Int) {
            ranges.add(cidrStart(cidr) to cidrEnd(cidr, prefix))
        }
        add("0.0.0.0", 8)
        add("10.0.0.0", 8)
        add("100.64.0.0", 10)
        add("127.0.0.0", 8)
        add("169.254.0.0", 16)
        add("172.16.0.0", 12)
        add("192.0.0.0", 24)
        add("192.168.0.0", 16)
        add("198.18.0.0", 15)
        add("224.0.0.0", 3)
        ranges.sortBy { it.first }
        var cursor = 0L
        for (range in ranges) {
            if (cursor < range.first) addRangeRoutes(builder, cursor, range.first - 1)
            cursor = maxOf(cursor, range.second + 1)
        }
        if (cursor <= 0xffffffffL) addRangeRoutes(builder, cursor, 0xffffffffL)
    }

    private fun cidrStart(ip: String): Long {
        val parts = ip.split(".")
        var value = 0L
        for (part in parts) value = (value shl 8) or (part.toLong() and 0xff)
        return value
    }

    private fun cidrEnd(ip: String, prefix: Int): Long =
        cidrStart(ip) or ((1L shl (32 - prefix)) - 1)

    private fun addRangeRoutes(builder: Builder, start: Long, end: Long) {
        var s = start
        while (s <= end) {
            val alignment = if (s == 0L) 1L shl 32 else java.lang.Long.lowestOneBit(s)
            val remaining = end - s + 1
            var block = alignment
            while (block > remaining) block = block ushr 1
            val prefix = 32 - java.lang.Long.numberOfTrailingZeros(block)
            builder.addRoute(formatIp(s), prefix)
            s += block
        }
    }

    private fun formatIp(value: Long): String =
        "${(value ushr 24) and 0xff}.${(value ushr 16) and 0xff}.${(value ushr 8) and 0xff}.${value and 0xff}"

    // ------------------------------------------------------------------
    // Proven data plane: "connected" only after real traffic
    // ------------------------------------------------------------------

    private fun validateTrafficReady(
        session: Long,
        attempts: Int,
        readTimeoutMs: Int = 8_000,
    ): Boolean {
        for (attempt in 1..attempts) {
            if (!isCurrent(session)) return false
            for (target in TRAFFIC_TARGETS) {
                if (!isCurrent(session)) return false
                if (httpThroughSocks(target.first, target.second, readTimeoutMs)) return true
            }
        }
        return false
    }

    /**
     * One SOCKS5 domain CONNECT + HTTP/1.0 GET through the tunnel. Domain
     * CONNECT means the core resolves inside the tunnel — the exact path HEV
     * forwards for apps.
     *
     * The probe goes through the DEVICE port, not the core's listener: in
     * chain mode the device path is the hop, and validating the tunnel
     * alone would publish "connected" while the hop is still starting.
     */
    private fun httpThroughSocks(name: String, path: String, readTimeoutMs: Int = 8_000): Boolean {
        return try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress("127.0.0.1", devicePort), 4_000)
                socket.soTimeout = readTimeoutMs
                val out = socket.getOutputStream()
                val input = socket.getInputStream()
                out.write(byteArrayOf(5, 1, 0))
                out.flush()
                val greeting = readExact(input, 2) ?: return false
                if (greeting[0].toInt() != 5 || greeting[1].toInt() != 0) return false
                val host = name.toByteArray(Charsets.UTF_8)
                val request = byteArrayOf(5, 1, 0, 3, host.size.toByte()) +
                    host + byteArrayOf(0, 80.toByte())
                out.write(request)
                out.flush()
                val replyHead = readExact(input, 4) ?: return false
                if (replyHead[1].toInt() != 0) return false
                when (replyHead[3].toInt()) {
                    1 -> readExact(input, 6)
                    3 -> {
                        val n = (readExact(input, 1)?.get(0)?.toInt() ?: 0) and 0xff
                        readExact(input, n + 2)
                    }
                    4 -> readExact(input, 18)
                }
                out.write(
                    ("GET $path HTTP/1.0\r\nHost: $name\r\nUser-Agent: nimbus-probe\r\n\r\n")
                        .toByteArray(Charsets.UTF_8),
                )
                out.flush()
                val head = readUntilDoubleCrlf(input, 8_192) ?: return false
                val status = head.substringBefore("\r\n")
                status.startsWith("HTTP/") &&
                    (status.contains(" 200") ||
                        status.contains(" 204") ||
                        status.contains(" 301") ||
                        status.contains(" 302"))
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun readExact(input: java.io.InputStream, n: Int): ByteArray? {
        val buffer = ByteArray(n)
        var off = 0
        while (off < n) {
            val read = input.read(buffer, off, n - off)
            if (read < 0) return null
            off += read
        }
        return buffer
    }

    private fun readUntilDoubleCrlf(input: java.io.InputStream, cap: Int): String? {
        val buffer = java.io.ByteArrayOutputStream()
        var b: Int
        var matched = 0
        val pattern = byteArrayOf(13, 10, 13, 10)
        while (buffer.size() < cap) {
            b = input.read()
            if (b < 0) break
            buffer.write(b)
            // On mismatch the byte may itself start the terminator (e.g.
            // "\r\n\r" followed by "\r\n\r\n": the second \r both breaks
            // the partial match and begins the real one). Resetting to 0
            // there misses the header end and reads on to the cap.
            matched = when {
                b.toByte() == pattern[matched] -> matched + 1
                b.toByte() == pattern[0] -> 1
                else -> 0
            }
            if (matched == 4) return buffer.toString("UTF-8")
        }
        return if (buffer.size() > 0) buffer.toString("UTF-8") else null
    }

    // ------------------------------------------------------------------
    // Monitor + health
    // ------------------------------------------------------------------

    private fun monitor(session: Long, mode: String) {
        var failures = 0
        var tick = 0
        var lastEmitMs = 0L
        var lastPhase = ""
        while (isCurrent(session)) {
            val process = core
            if (process == null) {
                // During stop/restart the core field is nulled first; that is
                // teardown in progress, not a dead core. Skip this tick.
                tick++
                try {
                    Thread.sleep(1000)
                } catch (_: InterruptedException) {
                    return
                }
                continue
            }
            val alive = try {
                process.exitValue()
                false
            } catch (_: IllegalThreadStateException) {
                true
            }
            if (!alive) {
                lastCoreError = "Tunnel core exited"
                emit("status", "error", lastCoreError)
                stopTunnelQuietFail(session)
                return
            }
            if (mode == "vpn" && bridgeStarted) {
                val hevAlive = try {
                    TProxyService.TProxyIsRunning()
                } catch (_: Throwable) {
                    true
                }
                if (!hevAlive) {
                    lastCoreError = "The TUN bridge stopped"
                    emit("status", "error", lastCoreError)
                    stopTunnelQuietFail(session)
                    return
                }
                try {
                    val stats = TProxyService.TProxyGetStats()
                    if (stats != null && stats.size >= 4) {
                        upload = stats[1]
                        download = stats[3]
                        // Keep the Dart status poll fresh without an
                        // event broadcast every tick.
                        liveUpload = upload
                        liveDownload = download
                    }
                } catch (_: Throwable) {
                }
            }
            tick++
            if (tick % 8 == 0) {
                // Periodic health probe through the tunnel itself.
                val healthy = httpThroughSocks(
                    TRAFFIC_TARGETS[0].first,
                    TRAFFIC_TARGETS[0].second,
                )
                failures = if (healthy) 0 else failures + 1
                if (failures >= 3) {
                    sendLog("Tunnel stalled; restarting the core")
                    emit("status", "reconnecting", "Tunnel stalled")
                    stopCoreOnly()
                    awaitSocksPortReleased()
                    if (!isCurrent(session)) return
                    val bin = File(applicationInfo.nativeLibraryDir, "libaether.so")
                    val env = parseEnvironment(
                        lastExtras?.getStringArrayList(EXTRA_ENV) ?: arrayListOf(),
                    )
                    env["AETHER_CONFIG"] = File(filesDir, "aether.toml").absolutePath
                    env["AETHER_SOCKS"] = "127.0.0.1:$socksPort"
                    env["TMPDIR"] = cacheDir.absolutePath
                    // Reuse the H3→H2 fallback: a bare startCore() here drops
                    // AETHER_MASQUE_HTTP2=1 and every stall recovery would
                    // retry dead H3 on QUIC-hostile networks.
                    val transport = lastExtras?.getString(EXTRA_TRANSPORT) ?: ""
                    val recovered = if (env["AETHER_PROTOCOL"] == "masque" || env["AETHER_PROTOCOL"] == "mim") {
                        startCoreWithMasqueFallback(bin, env, transport, session)
                    } else {
                        startCore(bin, env)
                        waitForSocks(System.currentTimeMillis() + SOCKS_TIMEOUT_MS, session)
                    }
                    if (!isCurrent(session)) {
                        // User stopped during recovery: do not leave the
                        // freshly restarted core running behind them.
                        stopCoreOnly()
                        return
                    }
                    if (!recovered || !validateTrafficReady(session, 1)) {
                        lastCoreError = "Tunnel did not recover"
                        emit("status", "error", lastCoreError)
                        stopTunnelQuietFail(session)
                        return
                    }
                    failures = 0
                    emit("status", "connected", "Connection restored")
                }
            }
            // State-change emits are immediate (above); the periodic
            // status is only a slow heartbeat, not a 2 s broadcast spam.
            val phase = if (running.get()) "connected" else "disconnected"
            val now = System.currentTimeMillis()
            if (phase != lastPhase || now - lastEmitMs >= 30_000L) {
                emit("status", phase, null)
                lastPhase = phase
                lastEmitMs = now
            }
            try {
                Thread.sleep(2_000)
            } catch (_: InterruptedException) {
                return
            }
        }
    }

    // ------------------------------------------------------------------
    // Stop
    // ------------------------------------------------------------------

    private fun stopTunnelFromIntent() {
        // Invalidate first: a start pipeline holding pipelineLock checks
        // the generation at every stage and aborts promptly. Then wait
        // for the lock so teardown never races establish/core-start
        // (the stop/start TUN+bridge+core leak).
        generation.incrementAndGet()
        running.set(false)
        flushLogs()
        pipelineLock.lock()
        try {
            teardownQuiet()
            publishPhase("disconnected", "")
            publishChrome()
            stopForeground(STOP_FOREGROUND_REMOVE)
        } finally {
            pipelineLock.unlock()
        }
        stopSelf()
    }

    /**
     * Releases every resource of a session, quietly. Never blocks the UI.
     * Emits nothing: a "disconnected" blip here would read as a user stop —
     * phases are published only by the explicit start/stop/fail paths.
     */
    private fun teardownQuiet() {
        // Monitor, stop, destroy, and a bailing start pipeline can all
        // reach here; serialize so the TUN capture/close happens once.
        synchronized(teardownLock) {
            teardownQuietLocked()
        }
    }

    private fun teardownQuietLocked() {
        bridgeStarted = false
        try {
            lanProxy.stop()
        } catch (_: Throwable) {
        }
        // TProxyStopService joins the tunnel worker; a native call of
        // unbounded duration never runs on the lifecycle thread. The TUN fd
        // must stay open until the worker is really gone: closing it while
        // HEV still splices on it lets the fd number be reused by an
        // unrelated socket that HEV then reads/writes. If the worker does
        // not stop within the bound we leak this one fd rather than risk
        // that reuse (fail closed).
        val closingTun = tun
        tun = null
        io.execute {
            try {
                TProxyService.TProxyStopService()
            } catch (_: Throwable) {
            }
            val deadline = System.currentTimeMillis() + BRIDGE_HANDOVER_MS
            var running = true
            while (running && System.currentTimeMillis() < deadline) {
                running = try {
                    TProxyService.TProxyIsRunning()
                } catch (_: Throwable) {
                    false
                }
                if (running) {
                    try {
                        Thread.sleep(100)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
            }
            if (!running) {
                try {
                    closingTun?.close()
                } catch (_: Exception) {
                }
            } else {
                sendLog("HEV worker still running; TUN fd kept open to avoid fd reuse")
            }
        }
        stopCoreOnly()
    }

    // ------------------------------------------------------------------
    // Plumbing (unchanged contracts with tile/widget/plugin)
    // ------------------------------------------------------------------

    /**
     * Env lines are persisted as one string joined by \u0001 (see
     * persistLast/extrasFromPrefs). A value containing that control char
     * would split into a bogus extra line on restore — at best corrupting
     * the value, at worst injecting an arbitrary KEY=value the app never
     * sent. Escape backslash first, then the delimiter as the literal
     * six characters \u0001, so the round-trip is exact. Decoding leaves
     * any other backslash sequence untouched, so prefs written before
     * escaping existed still restore as before (unless they contained a
     * doubled backslash or the literal text \u0001, neither of which a
     * real env value here carries).
     */
    private fun escapeEnvLine(line: String): String =
        line.replace("\\", "\\\\").replace("\u0001", "\\u0001")

    private fun unescapeEnvLine(line: String): String {
        if (!line.contains('\\')) return line
        val out = StringBuilder(line.length)
        var i = 0
        while (i < line.length) {
            when {
                line.startsWith("\\\\", i) -> {
                    out.append('\\')
                    i += 2
                }
                line.startsWith("\\u0001", i) -> {
                    out.append('\u0001')
                    i += 6
                }
                else -> {
                    out.append(line[i])
                    i++
                }
            }
        }
        return out.toString()
    }

    private fun persistLast(extras: Bundle?, envLines: List<String>) {
        extras ?: return
        lastExtras = Bundle(extras)
        if (!lastExtras!!.containsKey(EXTRA_ENV)) {
            lastExtras!!.putStringArrayList(EXTRA_ENV, ArrayList(envLines))
        }
        getSharedPreferences(PREFS, MODE_PRIVATE).edit()
            .putString(EXTRA_PROTOCOL, extras.getString(EXTRA_PROTOCOL, protocol))
            .putString(EXTRA_MODE, extras.getString(EXTRA_MODE, "vpn"))
            .putBoolean(EXTRA_DNS, extras.getBoolean(EXTRA_DNS, true))
            .putString(EXTRA_SPLIT_MODE, extras.getString(EXTRA_SPLIT_MODE, "off"))
            .putString(
                EXTRA_SPLIT_APPS,
                extras.getStringArrayList(EXTRA_SPLIT_APPS)?.joinToString(","),
            )
            .putInt(
                EXTRA_SOCKS_PORT,
                extras.getInt(EXTRA_SOCKS_PORT, 1819)
                    .takeIf { it in 1024..65535 } ?: 1819,
            )
            .putInt(
                EXTRA_DEVICE_PORT,
                extras.getInt(
                    EXTRA_DEVICE_PORT,
                    extras.getInt(EXTRA_SOCKS_PORT, 1819)
                        .takeIf { it in 1024..65535 } ?: 1819,
                ),
            )
            .putInt(EXTRA_MTU, extras.getInt(EXTRA_MTU, 1400))
            .putBoolean(EXTRA_KILL, extras.getBoolean(EXTRA_KILL, true))
            .putBoolean(EXTRA_BYPASS_LAN, extras.getBoolean(EXTRA_BYPASS_LAN, true))
            .putBoolean(EXTRA_IPV6, extras.getBoolean(EXTRA_IPV6, false))
            .putBoolean(EXTRA_LAN_SHARE, extras.getBoolean(EXTRA_LAN_SHARE, false))
            .putString(EXTRA_TRANSPORT, extras.getString(EXTRA_TRANSPORT, "h3"))
            .putBoolean("autoConnect", extras.getBoolean("autoConnect", false))
            .putString(
                EXTRA_ENV,
                (extras.getStringArrayList(EXTRA_ENV) ?: ArrayList(envLines))
                    .joinToString("\u0001") { escapeEnvLine(it) },
            )
            .apply()
    }

    private fun extrasFromPrefs(): Bundle {
        val p = getSharedPreferences(PREFS, MODE_PRIVATE)
        val b = Bundle()
        b.putString(EXTRA_PROTOCOL, p.getString(EXTRA_PROTOCOL, "masque"))
        b.putString(EXTRA_MODE, p.getString(EXTRA_MODE, "vpn"))
        b.putBoolean(EXTRA_DNS, p.getBoolean(EXTRA_DNS, true))
        b.putString(EXTRA_SPLIT_MODE, p.getString(EXTRA_SPLIT_MODE, "off"))
        val apps = p.getString(EXTRA_SPLIT_APPS, "") ?: ""
        b.putStringArrayList(
            EXTRA_SPLIT_APPS,
            ArrayList(apps.split(",").filter { it.isNotEmpty() }),
        )
        b.putInt(
            EXTRA_SOCKS_PORT,
            p.getInt(EXTRA_SOCKS_PORT, 1819)
                .takeIf { it in 1024..65535 } ?: 1819,
        )
        b.putInt(
            EXTRA_DEVICE_PORT,
            p.getInt(
                EXTRA_DEVICE_PORT,
                p.getInt(EXTRA_SOCKS_PORT, 1819)
                    .takeIf { it in 1024..65535 } ?: 1819,
            ),
        )
        b.putInt(EXTRA_MTU, p.getInt(EXTRA_MTU, 1400))
        b.putBoolean(EXTRA_KILL, p.getBoolean(EXTRA_KILL, true))
        b.putBoolean(EXTRA_BYPASS_LAN, p.getBoolean(EXTRA_BYPASS_LAN, true))
        b.putBoolean(EXTRA_IPV6, p.getBoolean(EXTRA_IPV6, false))
        b.putBoolean(EXTRA_LAN_SHARE, p.getBoolean(EXTRA_LAN_SHARE, false))
        b.putString(EXTRA_TRANSPORT, p.getString(EXTRA_TRANSPORT, "h3"))
        b.putBoolean("autoConnect", p.getBoolean("autoConnect", false))
        val env = (p.getString(EXTRA_ENV, "") ?: "").split("\u0001")
            .map { unescapeEnvLine(it) }
            .filter { it.contains('=') }
        b.putStringArrayList(EXTRA_ENV, ArrayList(env))
        return b
    }

    private fun startForegroundCompat(text: String = "Protected") {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL, "VoidrauVPN", NotificationManager.IMPORTANCE_LOW),
            )
        }
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val pi = PendingIntent.getActivity(
            this, 0, launch, PendingIntent.FLAG_IMMUTABLE,
        )
        val stop = PendingIntent.getService(
            this,
            1,
            Intent(this, NimbusVpnService::class.java).setAction(ACTION_STOP),
            PendingIntent.FLAG_IMMUTABLE,
        )
        val notification: Notification = NotificationCompat.Builder(this, CHANNEL)
            .setContentTitle("VoidrauVPN")
            .setContentText(text)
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

    private fun publishChrome() {
        try {
            val mgr = AppWidgetManager.getInstance(this)
            val ids = mgr.getAppWidgetIds(ComponentName(this, NimbusWidgetProvider::class.java))
            val upd = Intent(this, NimbusWidgetProvider::class.java)
                .setAction(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
            upd.putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
            sendBroadcast(upd)
        } catch (_: Exception) {
        }
        // QS tile mirrors real service state; ask it to re-listen now
        // that the state changed (it never flips optimistically).
        try {
            TileService.requestListeningState(
                this,
                ComponentName(this, NimbusTileService::class.java),
            )
        } catch (_: Exception) {
        }
    }

    private fun publishPhase(phase: String, message: String) {
        currentPhase = phase
        currentMessage = message
        emit("status", phase, message)
    }

    private fun sendLog(line: String) {
        emit("log", null, line)
        Log.i(TAG, line)
    }

    // Log batching: core log lines can arrive in bursts; coalesce them
    // into one event per 500 ms (or 20 lines) instead of one broadcast +
    // channel event per line. Status events flush pending logs first so
    // ordering is preserved.
    private val logLock = Any()
    private val logBuffer = java.util.ArrayDeque<String>()
    private val logHandler = Handler(Looper.getMainLooper())
    private val logFlush = Runnable { flushLogs() }

    private fun flushLogs() {
        val joined: String
        synchronized(logLock) {
            if (logBuffer.isEmpty()) return
            joined = logBuffer.joinToString("\n")
            logBuffer.clear()
        }
        logHandler.removeCallbacks(logFlush)
        emitNow("log", null, joined)
    }

    private fun emit(type: String, phase: String?, message: String?) {
        if (type == "log" && message != null) {
            val full: Boolean
            synchronized(logLock) {
                logBuffer.addLast(message)
                full = logBuffer.size >= 20
                if (logBuffer.size == 1) {
                    logHandler.postDelayed(logFlush, 500)
                }
            }
            if (full) flushLogs()
            return
        }
        flushLogs()
        emitNow(type, phase, message)
    }

    private fun emitNow(type: String, phase: String?, message: String?) {
        // Mirror what the event carries into the companion, so the Dart
        // side's status *poll* is as complete as the event stream: the live
        // meter reads whichever arrives first.
        liveDownload = download
        liveUpload = upload
        liveEndpoint = endpoint
        liveProtocol = protocol
        liveSocksPort = socksPort
        // No sendBroadcast(ACTION_EVENT): nothing in the app registers a
        // receiver for it — it was pure per-event spam. The plugin event
        // channel + status poll are the delivery paths.
        NimbusPlugin.emit(
            mapOf(
                "type" to type,
                "phase" to (phase ?: ""),
                "message" to (message ?: ""),
                "endpoint" to endpoint,
                "protocol" to protocol,
                "download" to download,
                "upload" to upload,
            ),
        )
    }

    companion object {
        const val TAG = "NimbusVpn"
        const val CHANNEL = "nimbus_vpn"
        const val NOTIF = 1819
        const val ACTION_START = "pm.dnschanger.nimbus.START"
        const val ACTION_STOP = "pm.dnschanger.nimbus.STOP"
        const val ACTION_EVENT = "pm.dnschanger.nimbus.EVENT"
        const val EXTRA_ARGS = "args" // legacy, kept for stored-pref compat
        const val EXTRA_ENV = "env"
        const val EXTRA_PROTOCOL = "protocol"
        const val EXTRA_TRANSPORT = "transport"
        const val EXTRA_MODE = "mode"
        const val EXTRA_DNS = "dns"
        const val EXTRA_SPLIT_MODE = "splitMode"
        const val EXTRA_SPLIT_APPS = "splitApps"
        const val EXTRA_SOCKS_PORT = "socksPort"
        const val EXTRA_DEVICE_PORT = "devicePort"
        const val EXTRA_MTU = "tunMtu"
        const val EXTRA_KILL = "killSwitch"
        const val EXTRA_BYPASS_LAN = "bypassLan"
        const val EXTRA_IPV6 = "ipv6Tunnel"
        const val EXTRA_LAN_SHARE = "lanShare"
        const val PREFS = "nimbus_vpn"

        /** HEV mapdns listener (inside the TUN's /30) and its fake-IP
         *  network. 240.0.0.0/4 is reserved space that is never routed on
         *  the internet, so a fake address can never collide with a real
         *  destination. */
        const val MAPDNS_ADDRESS = "198.18.0.2"
        const val MAPDNS_NETWORK = "240.0.0.0"

        /** AETHER_PSIPHON / AETHER_TOR values that mean a hop is in path. */
        private val HOP_VALUES = setOf("only", "chain", "reverse")

        private const val SOCKS_TIMEOUT_MS = 60_000L
        private const val MASQUE_H3_PRIMARY_MS = 20_000L
        private const val BRIDGE_HANDOVER_MS = 10_000L

        /** Independent operators, plain HTTP through the tunnel. */
        private val TRAFFIC_TARGETS = listOf(
            "www.cloudflare.com" to "/cdn-cgi/trace",
            "detectportal.firefox.com" to "/success.txt",
            "connectivitycheck.gstatic.com" to "/generate_204",
        )

        val running = AtomicBoolean(false)
        @Volatile var lastExtras: Bundle? = null
        @Volatile var currentPhase: String = "disconnected"
            private set
        @Volatile var currentMessage: String = ""
            private set

        /** Last values the running service published; the Dart poll reads these
         *  while the event stream carries the same numbers as they change. */
        @Volatile var liveDownload: Long = 0
        @Volatile var liveUpload: Long = 0
        @Volatile var liveEndpoint: String = ""
        @Volatile var liveProtocol: String = "masque"
        @Volatile var liveSocksPort: Int = 1819

        fun statusMap(): Map<String, Any?> = mapOf(
            "phase" to (if (running.get()) currentPhase else "disconnected"),
            "message" to currentMessage,
            "endpoint" to liveEndpoint,
            "protocol" to liveProtocol,
            "socksPort" to liveSocksPort,
            "download" to liveDownload,
            "upload" to liveUpload,
        )
    }
}
