import json
from pathlib import Path
import plistlib
import re
import unittest

ROOT = Path(__file__).resolve().parents[3]


class ContractTests(unittest.TestCase):
    def test_app_and_extension_entitlements_match(self):
        for target in ('Runner', 'PacketTunnel'):
            ent = plistlib.loads((ROOT / f'overlays/ios/{target}/{target}.entitlements').read_bytes())
            self.assertEqual(ent['com.apple.developer.networking.networkextension'], ['packet-tunnel-provider'])

    def test_extension_entry_and_version(self):
        info = plistlib.loads((ROOT / 'overlays/ios/PacketTunnel/Info.plist').read_bytes())
        self.assertEqual(info['NSExtension']['NSExtensionPointIdentifier'], 'com.apple.networkextension.packet-tunnel')
        self.assertEqual(info['CFBundleVersion'], '$(FLUTTER_BUILD_NUMBER)')
        self.assertEqual(info['CFBundleShortVersionString'], '$(FLUTTER_BUILD_NAME)')

    def test_channels_agree(self):
        dart = (ROOT / 'lib/services/platform_engine.dart').read_text()
        swift = (ROOT / 'overlays/ios/Runner/VPNPlugin.swift').read_text()
        for channel in ('nimbus.vpn/engine', 'nimbus.vpn/events'):
            self.assertIn(channel, dart)
            self.assertIn(channel, swift)

    def test_core_environment_contract(self):
        dart = (ROOT / 'lib/services/core_args.dart').read_text()
        swift = (ROOT / 'overlays/ios/Shared/TunnelConfiguration.swift').read_text()
        keys = set(re.findall(r"['\"](AETHER_[A-Z0-9_]+)['\"]", dart))
        allowed = set(re.findall(r'"(AETHER_[A-Z0-9_]+)"', swift))
        # Phase 3.7: Psiphon/Tor keys are rejected on iOS (no binaries in
        # the bundle, fork/exec forbidden in extensions; IosPolicy turns
        # hops off so Dart never emits them there). Every other Dart key
        # must be in the Swift allowlist.
        forbidden = {k for k in keys
                     if k.startswith(('AETHER_PSIPHON', 'AETHER_TOR'))
                     # 2.5.0: handshake-via starts Psiphon; upstream is
                     # the Tor local-proxy path. Same iOS rejection.
                     or k in ('AETHER_HANDSHAKE_VIA', 'AETHER_UPSTREAM')}
        self.assertTrue(forbidden, 'expected Dart to name psiphon/tor keys')
        self.assertFalse(forbidden & allowed,
                         f'Swift validator must reject: {forbidden & allowed}')
        self.assertTrue(keys - forbidden <= allowed,
                        f'Swift validator is missing: {keys - forbidden - allowed}')

    def test_hev_stack_covers_splice_buffer(self):
        # Upstream rule (mirrored on Android): the TCP splice buffer lives on
        # the worker stack, so stack >= tcp-buffer + 20480 or the extension
        # dies with a native stack overflow under load.
        swift = (ROOT / 'overlays/ios/PacketTunnel/PacketTunnelProvider.swift').read_text()
        stack = int(re.search(r'task-stack-size: (\d+)', swift).group(1))
        buf = int(re.search(r'tcp-buffer-size: (\d+)', swift).group(1))
        self.assertGreaterEqual(stack, buf + 20480)

    def test_native_sources_are_revision_pinned(self):
        pins = json.loads((ROOT / 'scripts/pins.json').read_text())
        for key in ('ios_aether_revision', 'ios_hev_revision'):
            self.assertRegex(pins[key], r'^[0-9a-f]{40}$')

    def test_no_private_tun_descriptor_lookup(self):
        code = '\n'.join(p.read_text() for p in (ROOT / 'overlays/ios').rglob('*.swift'))
        self.assertNotIn('value(forKey:', code)
        self.assertNotIn('valueForKey', code)
        self.assertIn('flow.readPackets', code)
        self.assertIn('flow.writePackets', code)
        self.assertIn('socketpair(AF_UNIX, SOCK_DGRAM', code)

    def test_hev_extension_process_policy_patch(self):
        patch = (ROOT / 'scripts/ios/hev-ios.patch').read_text()
        self.assertIn('hev-exec.c', patch)
        self.assertIn('hev-utils.c', patch)
        self.assertEqual(patch.count('TARGET_OS_TV || TARGET_OS_IOS'), 1)
        self.assertEqual(patch.count('TARGET_OS_TV) && !(TARGET_OS_IOS'), 1)
        build = (ROOT / 'scripts/ios/build_native.sh').read_text()
        self.assertIn('scripts/ios/hev-ios.patch', build)

    def test_privacy_manifest_is_valid(self):
        manifest = plistlib.loads((ROOT / 'overlays/ios/Runner/PrivacyInfo.xcprivacy').read_bytes())
        self.assertFalse(manifest['NSPrivacyTracking'])
        self.assertTrue(manifest['NSPrivacyAccessedAPITypes'])

    def test_ios_release_publishing_stays_opt_in_and_prerelease(self):
        """The iOS workflow publishes an IPA, and the in-app updater reads
        `releases/latest`: publishing must stay opt-in, dispatch-only and
        pre-release, or an iOS build would retire Android/Windows installs."""
        workflow = (ROOT / '.github/workflows/ios.yml').read_text()
        self.assertIn('name: Publish GitHub Release', workflow)
        self.assertRegex(
            workflow,
            r"if: \$\{\{ github\.event_name == 'workflow_dispatch' && inputs\.publish_release \}\}",
        )
        self.assertIn('--prerelease', workflow)
        self.assertIn('publish_release needs upload_testflight', workflow)
        # The published files must be the ones the build job uploaded.
        self.assertIn('name: ${{ needs.build.outputs.artifact }}', workflow)

    @staticmethod
    def _segment(text, start, end):
        begin = text.index(start)
        return text[begin:text.index(end, begin)]

    def _provider(self):
        return (ROOT / 'overlays/ios/PacketTunnel/PacketTunnelProvider.swift').read_text()

    def test_connect_deadline_60s_checked_before_probe_guard(self):
        swift = self._provider()
        self.assertIn('addingTimeInterval(60)', swift)
        self.assertNotIn('addingTimeInterval(195)', swift)
        tick = self._segment(swift, 'private func tick', 'private func handlePathChange')
        # An in-flight probe must not mask deadline expiry...
        self.assertLess(tick.index('Date() > deadline'), tick.index('probe == nil'))
        # ...but the deadline only applies while connecting.
        self.assertIn('phase == "connecting", Date() > deadline', tick)

    def test_lan_bypass_excludes_cgnat_link_local_and_benchmarking(self):
        swift = self._provider()
        for dest, mask in (
            ('10.0.0.0', '255.0.0.0'),
            ('172.16.0.0', '255.240.0.0'),
            ('192.168.0.0', '255.255.0.0'),
            ('100.64.0.0', '255.192.0.0'),
            ('169.254.0.0', '255.255.0.0'),
            ('198.18.0.0', '255.254.0.0'),
        ):
            self.assertIn(
                f'NEIPv4Route(destinationAddress: "{dest}", subnetMask: "{mask}")', swift)
        self.assertEqual(swift.count('NEIPv4Route(destinationAddress:'), 6)

    def test_path_change_reasserts_and_periodic_probe_fails_after_two(self):
        swift = self._provider()
        start = self._segment(swift, 'override func startTunnel', 'private func coreError')
        self.assertIn(r'observe(\.defaultPath', start)
        path = self._segment(swift, 'private func handlePathChange',
                             'private func runConnectedProbe')
        self.assertIn('phase == "connected"', path)
        self.assertIn('reasserting = true', path)
        self.assertIn('runConnectedProbe(generation: generation)', path)
        probe = self._segment(swift, 'private func runConnectedProbe',
                              'private func cancelInFlightProbe')
        self.assertIn('TunnelProbe(port: config.port, queue: control)', probe)
        self.assertIn('reasserting = false', probe)
        self.assertIn('consecutiveProbeFailures >= 2', probe)
        self.assertIn('self.fail(', probe)
        tick = self._segment(swift, 'private func tick', 'private func handlePathChange')
        self.assertIn('connectedTicks % 30 == 0', tick)
        self.assertIn('runConnectedProbe(generation: generation)', tick)
        stop = self._segment(swift, 'private func beginStop', 'private func finishStop')
        self.assertIn('pathObservation?.invalidate()', stop)

    def test_memory_pressure_lowers_session_cap_without_disconnecting(self):
        swift = self._provider()
        start = self._segment(swift, 'override func startTunnel', 'private func coreError')
        self.assertIn('makeMemoryPressureSource(eventMask: [.warning, .critical]', start)
        self.assertIn('memory.resume()', start)
        handler = self._segment(swift, 'private func handleMemoryPressure',
                                'private func installNetwork')
        self.assertIn('sessionCap = 32', handler)
        self.assertIn('cancelInFlightProbe()', handler)
        self.assertIn('Memory pressure', handler)
        for disconnect in ('fail(', 'beginStop(', 'cancelTunnelWithError'):
            self.assertNotIn(disconnect, handler)
        self.assertIn('private var sessionCap = 128', swift)
        self.assertIn(r'max-session-count: \(self.sessionCap)', swift)
        stop = self._segment(swift, 'private func beginStop', 'private func finishStop')
        self.assertIn('memoryPressureSource?.cancel()', stop)

    def test_rust_env_validated_first_and_removed_after_full_join(self):
        rust = (ROOT / 'native/ios-core/src/lib.rs').read_text()
        # Every entry validated before any environment mutation.
        self.assertLess(rust.index('for (key, value) in &env'),
                        rust.index('std::env::set_var'))
        self.assertLess(rust.index('for (key, value) in &env'),
                        rust.index('std::env::remove_var'))
        # Pinned keys are set and tracked like the rest.
        for pinned in ('("AETHER_PERF_PROFILE", "low")',
                       '("AETHER_NETSTACK_TCP_RX", "16384")',
                       '("AETHER_NETSTACK_TCP_TX", "16384")'):
            self.assertIn(pinned, rust)
        self.assertIn('keys.push(key.to_string())', rust)
        # Runtime fully joined, not timed out.
        self.assertNotIn('shutdown_timeout', rust)
        self.assertIn('drop(rt);', rust)
        stop = self._segment(rust, 'pub extern "C" fn voidrau_core_stop',
                             'pub extern "C" fn voidrau_core_error')
        self.assertLess(stop.index('s.worker.join()'), stop.index('std::env::remove_var'))
        self.assertIn('keys.drain(..)', stop)

    def test_probe_accepts_http_204_alongside_200(self):
        probe = (ROOT / 'overlays/ios/PacketTunnel/TunnelProbe.swift').read_text()
        for status in ('HTTP/1.1 200', 'HTTP/1.0 200', 'HTTP/1.1 204', 'HTTP/1.0 204'):
            self.assertIn(f'hasPrefix("{status}")', probe)


if __name__ == '__main__':
    unittest.main()
