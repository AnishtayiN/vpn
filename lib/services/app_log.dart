import 'dart:developer' as developer;

/// The one log sink for failures that used to vanish into `catch (_) {}`.
///
/// Services deep below the controller (settings, exit pin, probes) have no
/// access to the Diagnostics log, so they report here instead of swallowing
/// the error: the controller installs [sink] at boot and every report lands
/// in the same log the user can read on the Diagnostics page. Before boot
/// (and in unit tests) reports go to the developer log, so they are never
/// silently dropped either.
///
/// Reports are throttled per site: a cleanup catch inside a retry loop must
/// not flood the log (or rebuild the UI through the controller's listener)
/// with the same failure hundreds of times.
class AppLog {
  AppLog._();

  /// Installed by `VpnController` (its `_log`). Null before boot.
  static void Function(String line)? sink;

  static const _throttle = Duration(seconds: 10);
  static final Map<String, DateTime> _lastReport = {};

  /// Records that [where] failed with [error]. [where] is a short site
  /// label (`settings.saveChainSecrets`, `exit_pin.load`, …) — never put a
  /// secret (a proxy link, a key, a token) in it or in the error text.
  static void report(String where, Object error) {
    final now = DateTime.now();
    final key = '$where:${error.runtimeType}';
    final last = _lastReport[key];
    if (last != null && now.difference(last) < _throttle) return;
    _lastReport[key] = now;
    var text = '$error';
    if (text.length > 200) text = '${text.substring(0, 200)}…';
    final line = '$where failed: $text';
    final s = sink;
    if (s != null) {
      s(line);
    } else {
      developer.log(line, name: 'voidrau');
    }
  }

  /// Test hook: forget throttle state and any installed sink.
  static void resetForTest() {
    sink = null;
    _lastReport.clear();
  }
}
