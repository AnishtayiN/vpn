/// Shared byte/rate formatting (Phase 6).
///
/// This is the canonical rounding previously duplicated in the Connect and
/// Diagnostics pages: whole KB/s, one decimal MB/s, byte counts with one
/// decimal below 10 of a unit and none above, capped at GB, and '—' for a
/// zero/unknown byte count.
///
/// Not yet adopted everywhere: SpeedPage still has its own copies, which
/// differ (KB/s keeps one decimal; byte counts show '0' instead of '—' and
/// go up to TB). Migrating it is a deliberate, visible rounding change, so
/// it should land as its own reviewed edit rather than silently here.

/// `812 B/s`, `640 KB/s`, `12.4 MB/s`.
String formatRate(double bytesPerSec) {
  if (bytesPerSec < 1024) return '${bytesPerSec.round()} B/s';
  if (bytesPerSec < 1024 * 1024) {
    return '${(bytesPerSec / 1024).toStringAsFixed(0)} KB/s';
  }
  return '${(bytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s';
}

/// `512 B`, `1.2 MB`, `340 MB`; '—' when there is nothing to show.
String formatBytes(int bytes) {
  if (bytes <= 0) return '—';
  const units = ['B', 'KB', 'MB', 'GB'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 10 || i == 0 ? 0 : 1)} ${units[i]}';
}
