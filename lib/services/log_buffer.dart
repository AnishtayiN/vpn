import '../models/engine_state.dart';

/// Phase 7.1/7.6: the controller's log storage, split out of
/// `VpnController` so a log line no longer rebuilds the whole app.
/// The controller bumps its `logTick` notifier on each line; only the
/// diagnostics page listens to that.
class LogBuffer {
  LogBuffer({this.capacity = 800});

  final int capacity;
  final List<LogLine> lines = <LogLine>[];

  void add(String text) {
    lines.add(LogLine(text));
    if (lines.length > capacity) {
      lines.removeRange(0, lines.length - capacity);
    }
  }

  void clear() => lines.clear();

  int get length => lines.length;
}
