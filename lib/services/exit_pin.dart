// Exit-pin cache — AetherGUI-style endpoint reuse for the exit search.
//
// The problem: the core picks its own gateway, so every connect is a fresh
// gamble on the exit country. When the search finally lands a non-IR exit,
// that gateway pair is thrown away and the next connect gambles again.
//
// The fix (same shape as Aethon's gool-endpoints.json): when a tunnel is
// accepted, remember the endpoint+protocol that produced it. The next search
// *starts* from that pin — same probes, never a shortcut — and a pin that
// comes back rejected (wrong country) or fails to connect is invalidated at
// once instead of being retried until the stall timeout.
//
// Storage is one JSON record in SharedPreferences, keyed by network so a pin
// picked on Wi-Fi is not replayed on mobile data (different path, different
// gateway pool — Aethon learned this the hard way: cache hit rate zero).
import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';

/// One accepted tunnel's dial facts.
class ExitPin {
  ExitPin({
    required this.endpoint,
    required this.protocol,
    required this.country,
    required this.network,
    required this.savedAtMs,
  });

  final String endpoint;
  final String protocol;
  final String country;
  final String network;
  final int savedAtMs;

  /// Cloudflare rotates edge capacity; a pin older than six hours is more
  /// likely slow than absent, so the search ignores it and scans fresh.
  static const maxAgeMs = 6 * 60 * 60 * 1000;

  bool get fresh =>
      endpoint.isNotEmpty &&
      DateTime.now().millisecondsSinceEpoch - savedAtMs < maxAgeMs;

  Map<String, dynamic> toJson() => {
        'endpoint': endpoint,
        'protocol': protocol,
        'country': country,
        'network': network,
        'savedAtMs': savedAtMs,
      };

  static ExitPin? fromJson(Map<String, dynamic> json) {
    final endpoint = '${json['endpoint'] ?? ''}'.trim();
    final protocol = '${json['protocol'] ?? ''}'.trim();
    if (endpoint.isEmpty || protocol.isEmpty) return null;
    final saved = json['savedAtMs'];
    return ExitPin(
      endpoint: endpoint,
      protocol: protocol,
      country: '${json['country'] ?? ''}'.trim(),
      network: '${json['network'] ?? ''}'.trim(),
      savedAtMs: saved is int ? saved : 0,
    );
  }
}

/// Which network the device is on right now, as a coarse fingerprint:
/// `wifi`, `mobile`, `ethernet`, a `+`-joined combination, or '' when it
/// cannot be told (the pin then applies to every network — still better
/// than no pin at all).
///
/// Implemented from the OS interface list (Phase 5.11; the old stub always
/// returned '', so the network keying documented above never happened).
/// Only interface *kinds* are used, never addresses, so the stored value
/// identifies no network. Our own tunnel interfaces are ignored — the pin
/// is saved while the tunnel is up, and `tun0` must not become the key.
Future<String> currentNetworkKind() async {
  try {
    final interfaces = await NetworkInterface.list(
      includeLoopback: false,
      includeLinkLocal: false,
    );
    return networkKindOfNames(interfaces.map((i) => i.name));
  } catch (e) {
    AppLog.report('exit_pin.currentNetworkKind', e);
    return '';
  }
}

/// Pure classifier behind [currentNetworkKind], for unit tests.
String networkKindOfNames(Iterable<String> names) {
  final kinds = <String>{};
  for (final raw in names) {
    final name = raw.trim().toLowerCase();
    if (name.isEmpty) continue;
    // Our own capture (and other VPNs'): never the underlying network.
    if (name.startsWith('tun') ||
        name.startsWith('utun') ||
        name.startsWith('wg') ||
        name.startsWith('ppp') ||
        name.contains('voidrau') ||
        name.contains('wintun')) {
      continue;
    }
    if (name.contains('wi-fi') ||
        name.contains('wifi') ||
        name.startsWith('wlan') ||
        name.startsWith('wl') ||
        name == 'en0') {
      kinds.add('wifi');
    } else if (name.startsWith('rmnet') ||
        name.startsWith('ccmni') ||
        name.startsWith('pdp') ||
        name.contains('cellular') ||
        name.contains('mobile')) {
      kinds.add('mobile');
    } else if (name.contains('ethernet') ||
        name.startsWith('eth') ||
        name.startsWith('en')) {
      kinds.add('ethernet');
    }
  }
  final sorted = kinds.toList()..sort();
  return sorted.join('+');
}

/// Loads the stored pin for [network]; null when absent, stale, or for a
/// different network.
Future<ExitPin?> loadExitPin(String network) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('exitPin');
    if (raw == null || raw.isEmpty) return null;
    final pin = ExitPin.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    if (pin == null) return null;
    if (!pin.fresh) {
      await prefs.remove('exitPin');
      return null;
    }
    if (pin.network.isNotEmpty && network.isNotEmpty && pin.network != network) {
      return null;
    }
    return pin;
  } catch (e) {
    AppLog.report('exit_pin.load', e);
    return null;
  }
}

/// Stores [pin] for the accepted tunnel. Called only after the exit probe has
/// *verified* the country — a listener that merely opened is not a pin.
Future<void> storeExitPin(ExitPin pin) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('exitPin', jsonEncode(pin.toJson()));
  } catch (e) {
    // A failed write costs one extra scan next time; never fatal, but
    // no longer silent either.
    AppLog.report('exit_pin.store', e);
  }
}

/// Removes the pin. Called when a pinned dial connects into a blocked country
/// (the gateway is no longer good) or when the tunnel dies outright.
Future<void> invalidateExitPin() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('exitPin');
  } catch (e) {
    AppLog.report('exit_pin.invalidate', e);
  }
}
