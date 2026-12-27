import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:voidrauvpn/services/install_layout.dart';
import 'package:voidrauvpn/services/log_buffer.dart';

/// Phase 7 architecture refactor: the pure decisions factored out of
/// the engines/controller, pinned so the split stays behavior-equal.
void main() {
  group('InstallLayout.runtimeDirPath', () {
    test('LOCALAPPDATA wins over APPDATA and temp', () {
      expect(
        InstallLayout.runtimeDirPath(
          {'LOCALAPPDATA': '/local', 'APPDATA': '/roaming'},
          '/tmp',
        ),
        p.join('/local', 'VoidrauVPN'),
      );
    });

    test('APPDATA is the fallback, then temp', () {
      expect(
        InstallLayout.runtimeDirPath({'APPDATA': '/roaming'}, '/tmp'),
        p.join('/roaming', 'VoidrauVPN'),
      );
      expect(
        InstallLayout.runtimeDirPath(const {}, '/tmp'),
        p.join('/tmp', 'VoidrauVPN'),
      );
    });
  });

  group('InstallLayout.binaryPath', () {
    test('installed layout wins over the dev sidecar', () {
      final path = InstallLayout.binaryPath(
        'aether.exe',
        exeDir: '/install',
        cwd: '/repo',
        exists: (_) => true,
      );
      expect(path, p.join('/install', 'aether.exe'));
    });

    test('sidecar is used when the install has no core', () {
      final path = InstallLayout.binaryPath(
        'xray.exe',
        exeDir: '/install',
        cwd: '/repo',
        exists: (path) => path.contains('third_party'),
      );
      expect(
        path,
        p.join('/repo', 'third_party', 'windows', 'xray.exe'),
      );
    });

    test('null when neither exists', () {
      expect(
        InstallLayout.binaryPath(
          'aether.exe',
          exeDir: '/install',
          cwd: '/repo',
          exists: (_) => false,
        ),
        isNull,
      );
    });
  });

  group('LogBuffer', () {
    test('keeps only the newest capacity lines', () {
      final buffer = LogBuffer(capacity: 3);
      for (var i = 0; i < 5; i++) {
        buffer.add('line $i');
      }
      expect(buffer.length, 3);
      expect(buffer.lines.map((l) => l.text),
          ['line 2', 'line 3', 'line 4']);
    });

    test('clear empties the buffer', () {
      final buffer = LogBuffer()..add('x');
      buffer.clear();
      expect(buffer.length, 0);
    });
  });
}
