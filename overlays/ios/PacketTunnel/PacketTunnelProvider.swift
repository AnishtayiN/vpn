import Foundation
import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let control = DispatchQueue(label: "pm.dnschanger.voidrau.control")
    private let worker = DispatchQueue(label: "pm.dnschanger.voidrau.hev", qos: .userInitiated)
    private var pump: PacketPump?
    private var bridgeRunning = false
    private var stopping = false
    private var monitor: DispatchSourceTimer?
    private var probe: TunnelProbe?
    private var startReply: ((Error?) -> Void)?
    private var stopReply: (() -> Void)?
    private var config: TunnelConfiguration?
    private var phase = "disconnected"
    private var message = ""
    private var deadline = Date()
    private var generation = 0
    private var pathObservation: NSKeyValueObservation?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var sessionCap = 128
    private var connectedTicks = 0
    private var consecutiveProbeFailures = 0

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        control.async {
            guard self.phase == "disconnected", !self.bridgeRunning else {
                completionHandler(TunnelFailure.message("Tunnel already active")); return
            }
            self.startReply = completionHandler
            self.stopping = false
            self.generation += 1
            let generation = self.generation
            self.sessionCap = 128
            self.connectedTicks = 0
            self.consecutiveProbeFailures = 0
            self.reasserting = false
            // A default-path change while connected (Wi-Fi <-> cellular,
            // captive portal, ...) can silently strand the tunnel: flag
            // reasserting and re-prove it. Cancelled in beginStop().
            self.pathObservation = self.observe(\.defaultPath, options: [.new]) { [weak self] _, _ in
                guard let self = self else { return }
                self.control.async { self.handlePathChange(generation: generation) }
            }
            // Shed load under memory pressure instead of being jetsammed:
            // lower the session cap and drop any in-flight probe, but
            // never auto-disconnect. Cancelled in beginStop().
            let memory = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical],
                                                                   queue: self.control)
            memory.setEventHandler { [weak self] in self?.handleMemoryPressure() }
            self.memoryPressureSource = memory
            memory.resume()
            do {
                guard let proto = self.protocolConfiguration as? NETunnelProviderProtocol,
                      let values = proto.providerConfiguration else {
                    throw TunnelFailure.message("Missing VPN configuration")
                }
                let config = try TunnelConfiguration(values)
                self.config = config
                var root = try FileManager.default.url(for: .applicationSupportDirectory,
                    in: .userDomainMask, appropriateFor: nil, create: true)
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                     ofItemAtPath: root.path)
                var resourceValues = URLResourceValues()
                resourceValues.isExcludedFromBackup = true
                try root.setResourceValues(resourceValues)
                var env = config.environment
                env["AETHER_CONFIG"] = root.appendingPathComponent("aether.toml").path
                let json = try JSONSerialization.data(withJSONObject: env)
                let rc = String(decoding: json, as: UTF8.self).withCString { voidrau_core_start($0) }
                guard rc == 0 else { throw TunnelFailure.message(self.coreError()) }
                self.phase = "connecting"
                self.message = "Scanning and proving the tunnel…"
                self.deadline = Date().addingTimeInterval(60)
                let timer = DispatchSource.makeTimerSource(queue: self.control)
                timer.schedule(deadline: .now(), repeating: 1)
                timer.setEventHandler { [weak self] in self?.tick(generation: generation) }
                self.monitor = timer
                timer.resume()
            } catch { self.fail(error) }
        }
    }

    private func coreError() -> String {
        guard let ptr = voidrau_core_error() else { return "Unknown core failure" }
        defer { voidrau_core_string_free(ptr) }
        return String(cString: ptr)
    }

    private func tick(generation: Int) {
        guard !stopping, self.generation == generation else { return }
        let error = coreError()
        if !error.isEmpty { fail(TunnelFailure.message(error)); return }
        // Deadline above the probe-nil guard: an in-flight probe must not
        // mask expiry. Connecting only — a connected tunnel has no deadline.
        if phase == "connecting", Date() > deadline {
            fail(TunnelFailure.message("Tunnel readiness timed out")); return
        }
        if phase == "connected" {
            connectedTicks += 1
            if connectedTicks % 30 == 0 { runConnectedProbe(generation: generation) }
            return
        }
        guard phase == "connecting", probe == nil, let config = config else { return }
        let probe = TunnelProbe(port: config.port, queue: control)
        self.probe = probe
        probe.run { [weak self] success in
            guard let self = self, self.probe === probe else { return }
            self.probe = nil
            guard !self.stopping, self.generation == generation, success else { return }
            self.phase = "preparing"
            self.installNetwork(config, generation: generation)
        }
    }

    private func handlePathChange(generation: Int) {
        guard !stopping, self.generation == generation, phase == "connected" else { return }
        reasserting = true
        message = "Network path changed; re-checking tunnel…"
        // A probe started before the change proves nothing about the new path.
        cancelInFlightProbe()
        runConnectedProbe(generation: generation)
    }

    private func runConnectedProbe(generation: Int) {
        guard !stopping, self.generation == generation, phase == "connected",
              probe == nil, let config = config else { return }
        let probe = TunnelProbe(port: config.port, queue: control)
        self.probe = probe
        probe.run { [weak self] success in
            guard let self = self, self.probe === probe else { return }
            self.probe = nil
            guard !self.stopping, self.generation == generation, self.phase == "connected" else { return }
            if success {
                self.consecutiveProbeFailures = 0
                self.reasserting = false
                self.message = "iOS packet tunnel active"
            } else {
                self.consecutiveProbeFailures += 1
                if self.consecutiveProbeFailures >= 2 {
                    self.fail(TunnelFailure.message("Tunnel health check failed"))
                } else {
                    self.message = "Tunnel health check failed; retrying…"
                }
            }
        }
    }

    private func cancelInFlightProbe() {
        // Clear identity first: TunnelProbe.cancel() reports failure
        // synchronously, and a deliberate cancel is not a health failure.
        let inFlight = probe
        probe = nil
        inFlight?.cancel()
    }

    private func handleMemoryPressure() {
        guard !stopping else { return }
        // Shed load, never auto-disconnect. sessionCap feeds the HEV
        // max-session-count built in installNetwork(); an in-flight
        // probe is expendable.
        sessionCap = 32
        cancelInFlightProbe()
        message = "Memory pressure: session limit lowered to 32"
    }

    private func installNetwork(_ config: TunnelConfiguration, generation: Int) {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
        settings.mtu = NSNumber(value: config.mtu)
        let ipv4 = NEIPv4Settings(addresses: ["198.18.0.1"], subnetMasks: ["255.255.255.0"])
        ipv4.includedRoutes = [NEIPv4Route.default()]
        if config.bypassLAN {
            ipv4.excludedRoutes = [
                NEIPv4Route(destinationAddress: "10.0.0.0", subnetMask: "255.0.0.0"),
                NEIPv4Route(destinationAddress: "172.16.0.0", subnetMask: "255.240.0.0"),
                NEIPv4Route(destinationAddress: "192.168.0.0", subnetMask: "255.255.0.0"),
                // CGNAT (100.64.0.0/10), link-local (169.254.0.0/16) and
                // benchmarking (198.18.0.0/15) space also stay on the LAN.
                NEIPv4Route(destinationAddress: "100.64.0.0", subnetMask: "255.192.0.0"),
                NEIPv4Route(destinationAddress: "169.254.0.0", subnetMask: "255.255.0.0"),
                NEIPv4Route(destinationAddress: "198.18.0.0", subnetMask: "255.254.0.0")
            ]
        }
        settings.ipv4Settings = ipv4
        // Capture IPv6 even when disabled: discard it in the pump rather than
        // leaking it through the underlying interface.
        let ipv6 = NEIPv6Settings(addresses: ["fd00:1819::1"], networkPrefixLengths: [64])
        ipv6.includedRoutes = [NEIPv6Route.default()]
        settings.ipv6Settings = ipv6
        let dns = NEDNSSettings(servers: ["1.1.1.1", "1.0.0.1"])
        dns.matchDomains = [""]
        settings.dnsSettings = dns
        setTunnelNetworkSettings(settings) { error in
            self.control.async {
                guard !self.stopping, self.generation == generation else { return }
                if let error = error { self.fail(error); return }
                do {
                    let pump = PacketPump(flow: self.packetFlow)
                    try pump.start(forwardIPv6: config.values["ipv6Tunnel"] as? Bool ?? false)
                    self.pump = pump
                    let yaml = """
                    tunnel:
                      mtu: \(config.mtu)
                      ipv4: 198.18.0.1
                      ipv6: 'fd00:1819::1'
                    socks5:
                      address: 127.0.0.1
                      port: \(config.port)
                      udp: udp
                    misc:
                      task-stack-size: 36864
                      tcp-buffer-size: 16384
                      max-session-count: \(self.sessionCap)
                      log-level: warn
                    """
                    self.bridgeRunning = true
                    let fd = pump.engineSocket
                    self.worker.async {
                        let bytes = Array(yaml.utf8)
                        let rc = bytes.withUnsafeBufferPointer {
                            hev_socks5_tunnel_main_from_str($0.baseAddress, UInt32($0.count), fd)
                        }
                        self.control.async {
                            self.bridgeRunning = false
                            if self.stopping { self.finishStop() }
                            else { self.fail(TunnelFailure.message("Packet bridge exited (\(rc))")) }
                        }
                    }
                    self.phase = "connected"
                    self.connectedTicks = 0
                    self.consecutiveProbeFailures = 0
                    self.reasserting = false
                    self.message = "iOS packet tunnel active"
                    let reply = self.startReply
                    self.startReply = nil
                    reply?(nil)
                } catch { self.fail(error) }
            }
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        control.async {
            self.stopReply = completionHandler
            self.beginStop()
        }
    }

    private func fail(_ error: Error) {
        message = error.localizedDescription
        phase = "error"
        let reply = startReply
        startReply = nil
        reply?(error)
        beginStop()
        cancelTunnelWithError(error)
    }

    private func beginStop() {
        stopping = true
        generation += 1
        monitor?.cancel()
        monitor = nil
        pathObservation?.invalidate()
        pathObservation = nil
        memoryPressureSource?.cancel()
        memoryPressureSource = nil
        reasserting = false
        cancelInFlightProbe()
        let reply = startReply
        startReply = nil
        reply?(TunnelFailure.message("Connection cancelled"))
        // quit is safe even during HEV initialization (upstream SYNC_STOP).
        if bridgeRunning { hev_socks5_tunnel_quit() }
        else { finishStop() }
    }

    private func finishStop() {
        pump?.stop()
        pump = nil
        voidrau_core_stop()
        phase = "disconnected"
        let reply = stopReply
        stopReply = nil
        reply?()
    }

    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        control.async {
            var txPackets = 0, txBytes = 0, rxPackets = 0, rxBytes = 0
            if self.bridgeRunning && !self.stopping {
                hev_socks5_tunnel_stats(&txPackets, &txBytes, &rxPackets, &rxBytes)
            }
            let status: [String: Any] = [
                "type": "status", "phase": self.phase, "message": self.message,
                "protocol": self.config?.protocolName ?? "",
                "endpoint": self.config?.values["endpoint"] as? String ?? "",
                "download": rxBytes, "upload": txBytes
            ]
            completionHandler?(try? JSONSerialization.data(withJSONObject: status))
        }
    }
}
