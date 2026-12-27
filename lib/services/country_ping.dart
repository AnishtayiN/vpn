import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'app_log.dart';

/// One real latency measurement for one exit country: the HTTP request
/// round trip the dashboard probe actually measured while a tunnel was
/// exiting there. It is *not* an ICMP ping — no ping is ever sent — and
/// the UI labels it as the HTTP round trip it is (Phase 5.20).
class CountryPing {
  const CountryPing({required this.ms, required this.at});

  /// Round trip in milliseconds, as measured through the tunnel.
  final int ms;

  /// When the measurement was taken.
  final DateTime at;
}

/// The last real HTTP round trip measured for each exit country,
/// persisted across restarts.
///
/// This app has no per-country servers to ping before connecting — the core
/// picks its own gateway and the exit country is only known once a tunnel is
/// up — so the only honest per-country latency is the one measured on a real
/// connection that actually exited there. The country picker shows these
/// last measurements (and "—" where none exists yet) instead of inventing a
/// number for a country the app has never carried traffic through.
///
/// A measurement is recorded only where the probe returns the exit country
/// and the round trip together (see `SocksProbe.exitInfo`), so a ping can
/// never be filed under the wrong country's flag.
class CountryPingStore {
  static const String _key = 'countryPings';

  final Map<String, CountryPing> _byCode = {};

  /// When each country's measurement was last written to disk. The
  /// dashboard refreshes the exit every ~20 s and used to rewrite the
  /// whole SharedPreferences value every time (Phase 5.20): in-memory
  /// values still update on every measurement, but a country is
  /// persisted at most once per [persistInterval] (its first measurement
  /// always persists). [flush] forces any pending write, e.g. on
  /// disconnect, so throttling never loses the last reading.
  final Map<String, DateTime> _persistedAt = {};
  bool _dirty = false;

  static const Duration persistInterval = Duration(minutes: 5);

  /// The last measurement for [code] (any case), or null when this country
  /// has never been measured — the picker shows that as unavailable.
  CountryPing? of(String code) => _byCode[code.trim().toUpperCase()];

  /// All recorded measurements, keyed by upper-case ISO code.
  Map<String, CountryPing> get all => Map.unmodifiable(_byCode);

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      _byCode.clear();
      json.forEach((code, v) {
        if (v is Map) {
          final ms = int.tryParse('${v['ms'] ?? ''}');
          final atMs = int.tryParse('${v['at'] ?? ''}');
          if (ms != null && ms > 0 && atMs != null) {
            final at = DateTime.fromMillisecondsSinceEpoch(atMs);
            _byCode[code.toUpperCase()] = CountryPing(ms: ms, at: at);
            _persistedAt[code.toUpperCase()] = at;
          }
        }
      });
    } catch (e) {
      // A corrupt store must never block boot: the picker just shows "—".
      AppLog.report('country_ping.load', e);
      _byCode.clear();
      _persistedAt.clear();
    }
  }

  /// Files a real measurement under its exit country. Non-positive
  /// values and empty codes are dropped — a failed probe is recorded as
  /// nothing, never as a number.
  ///
  /// Returns true when the measurement was persisted now; false when it
  /// only updated memory and the disk write is throttled (see
  /// [_persistedAt]) or the value was dropped.
  Future<bool> record(String code, int ms, {DateTime? at}) async {
    final c = code.trim().toUpperCase();
    if (c.length != 2 || ms <= 0) return false;
    final when = at ?? DateTime.now();
    _byCode[c] = CountryPing(ms: ms, at: when);
    final last = _persistedAt[c];
    if (last != null && when.difference(last) < persistInterval) {
      _dirty = true;
      return false;
    }
    return _persist(when);
  }

  /// Writes any throttled measurement now. Call on disconnect so the
  /// last reading survives even inside the throttle window.
  Future<void> flush() async {
    if (!_dirty) return;
    await _persist(DateTime.now());
  }

  Future<bool> _persist(DateTime when) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode({
          for (final e in _byCode.entries)
            e.key: {'ms': e.value.ms, 'at': e.value.at.millisecondsSinceEpoch},
        }),
      );
      for (final code in _byCode.keys) {
        _persistedAt[code] = when;
      }
      _dirty = false;
      return true;
    } catch (e) {
      AppLog.report('country_ping.persist', e);
      _dirty = true;
      return false;
    }
  }
}
