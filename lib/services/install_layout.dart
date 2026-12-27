import 'dart:io';

import 'package:path/path.dart' as p;

/// Phase 7.4: the single source of truth for where this install keeps
/// its writable state and where its core binaries live on Windows.
///
/// Before this, `WindowsEngine.runtimeDir`, `XrayEngine._windowsRuntimeDir`
/// and three separate binary resolutions (Aether start, orphan-sweep
/// helper paths, Xray) each re-implemented the same layout. Drift between
/// them silently breaks the kill-switch allowlist and the orphan sweep,
/// which must name exactly the executables the engines spawn.
class InstallLayout {
  InstallLayout._();

  /// Per-user writable working directory for the cores. Identity files
  /// (aether.toml, xray.json, lastconn) must live here: writing them next
  /// to the exe under Program Files fails for non-admin users.
  static String runtimeDir() {
    final dir = Directory(runtimeDirPath(
      Platform.environment,
      Directory.systemTemp.path,
    ));
    dir.createSync(recursive: true);
    return dir.path;
  }

  /// Pure form of [runtimeDir] for tests: LOCALAPPDATA, then APPDATA,
  /// then the system temp dir, always under a `VoidrauVPN` folder.
  static String runtimeDirPath(Map<String, String> env, String tempPath) {
    final base = env['LOCALAPPDATA'] ?? env['APPDATA'] ?? tempPath;
    return p.join(base, 'VoidrauVPN');
  }

  /// Where a core binary lives: next to the app exe in an install, the
  /// dev sidecar dir in a source run. Null when neither exists.
  static File? binary(String name) {
    final path = binaryPath(
      name,
      exeDir: File(Platform.resolvedExecutable).parent.path,
      cwd: Directory.current.path,
      exists: (path) => File(path).existsSync(),
    );
    return path == null ? null : File(path);
  }

  /// Pure form of [binary] for tests.
  static String? binaryPath(
    String name, {
    required String exeDir,
    required String cwd,
    required bool Function(String path) exists,
  }) {
    final installed = p.join(exeDir, name);
    if (exists(installed)) return installed;
    final sidecar = p.join(cwd, 'third_party', 'windows', name);
    if (exists(sidecar)) return sidecar;
    return null;
  }

  /// True when the cores sit next to the app exe (a real install) rather
  /// than in the dev sidecar tree. Decides where the `pt/` helpers live.
  static bool get isInstalledLayout =>
      File(p.join(
        File(Platform.resolvedExecutable).parent.path,
        'aether.exe',
      )).existsSync();

  /// Directory holding the pluggable-transport helpers for this layout.
  static String ptDir() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    return isInstalledLayout
        ? p.join(exeDir, 'pt')
        : p.join(Directory.current.path, 'third_party', 'windows', 'pt');
  }
}
