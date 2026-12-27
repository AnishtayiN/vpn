import 'dart:async';
import 'dart:io';

/// Handshake between a non-elevated instance and the elevated instance it
/// relaunches through UAC (Phase 5.12).
///
/// The old instance used to exit as soon as PowerShell returned, before
/// anyone knew whether the UAC prompt was answered or the new process
/// even started — a declined prompt or a crashing elevated build left
/// the user with no app at all. Now the relaunch passes
/// `--elevated-ready=<file>`; the new instance writes that file as its
/// first act in `main()`, and the old instance only stops and exits once
/// the file appears.
class ElevatedHandshake {
  ElevatedHandshake._();

  static const String argPrefix = '--elevated-ready=';

  /// The ready-file path carried by [args], or null for a normal launch.
  static String? readyPathFromArgs(List<String> args) {
    for (final arg in args) {
      if (arg.startsWith(argPrefix)) {
        final path = arg.substring(argPrefix.length).trim();
        if (path.isNotEmpty) return path;
      }
    }
    return null;
  }

  /// Called first thing in `main()`: when this launch is the elevated
  /// successor, tell the old instance it may exit. Best effort — a failed
  /// write only means the old instance waits out its timeout and stays.
  static void signalReady(List<String> args) {
    final path = readyPathFromArgs(args);
    if (path == null) return;
    try {
      final file = File(path);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync('ready');
    } catch (_) {
      // See above: never take the new instance down over the signal.
    }
  }

  /// Waits until [readyFile] appears, polling every [poll]. Returns false
  /// when [timeout] passes first (UAC declined, elevated build died, …) —
  /// the caller then stays alive instead of exiting into nothing.
  static Future<bool> waitForReady(
    File readyFile, {
    Duration timeout = const Duration(seconds: 45),
    Duration poll = const Duration(milliseconds: 200),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      if (await readyFile.exists()) return true;
      if (!DateTime.now().isBefore(deadline)) return false;
      await Future<void>.delayed(poll);
    }
  }
}
