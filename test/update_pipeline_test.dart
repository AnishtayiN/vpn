import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voidrauvpn/services/update_service.dart';

/// Update pipeline gates (Phase 8): the SHA256SUMS parser (moved from
/// the old widget_test.dart), hash verification, and the download URL
/// allowlist. Prerelease handling is already pinned in
/// phase4_reliability_test.dart (isPrereleaseVersion / isNewer) and
/// phase5_correctness_test.dart (compareVersions), so it is not
/// duplicated here.
void main() {
  test('SHA256SUMS parser', () {
    const body = '''
aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  VoidrauVPN-v1.2.3-Android-Universal.apk
bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb *VoidrauVPN-v1.2.3-Windows-x64-Installer.exe
''';
    final map = UpdateService.parseSha256Sums(body);
    expect(map['voidrauvpn-v1.2.3-android-universal.apk'], startsWith('aaaa'));
    expect(map['voidrauvpn-v1.2.3-windows-x64-installer.exe'], startsWith('bbbb'));
  });

  group('parseSha256Sums edges', () {
    test('malformed lines are ignored, paths reduce to basenames', () {
      final good = 'c' * 64;
      final map = UpdateService.parseSha256Sums(
        'not a sums line\n'
        'abc123  short-hash.apk\n'
        '$good  releases/VoidrauVPN-v9.9.9.apk\n'
        '${'D' * 64}  UPPER.apk\n',
      );
      expect(map.length, 2);
      expect(map['voidrauvpn-v9.9.9.apk'], good);
      // Hashes are normalised to lowercase for comparison.
      expect(map['upper.apk'], 'd' * 64);
    });
  });

  group('verifySha256', () {
    late Directory tmp;
    late File file;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('update_pipeline_test');
      file = File('${tmp.path}/asset.bin');
      await file.writeAsBytes(const [1, 2, 3, 4, 5]);
    });

    tearDown(() async {
      await tmp.delete(recursive: true);
    });

    test('accepts the matching digest, any case', () async {
      final digest = sha256.convert(const [1, 2, 3, 4, 5]).toString();
      expect(await UpdateService.verifySha256(file, digest), isTrue);
      expect(
          await UpdateService.verifySha256(file, digest.toUpperCase()),
          isTrue);
    });

    test('rejects a hash mismatch', () async {
      final wrong = sha256.convert(const [9, 9, 9]).toString();
      expect(await UpdateService.verifySha256(file, wrong), isFalse);
      // One flipped byte in the file also fails against the true digest.
      final digest = sha256.convert(const [1, 2, 3, 4, 5]).toString();
      await file.writeAsBytes(const [1, 2, 3, 4, 6]);
      expect(await UpdateService.verifySha256(file, digest), isFalse);
    });

    test('fails closed on a missing or short digest', () async {
      expect(await UpdateService.verifySha256(file, null), isFalse);
      expect(await UpdateService.verifySha256(file, ''), isFalse);
      expect(await UpdateService.verifySha256(file, 'abc123'), isFalse);
    });
  });

  group('download URL allowlist', () {
    // download() checks the allowlist before any network or platform
    // call, so rejection is testable without a server. Acceptance is
    // deliberately not exercised here: an allowed URL would start a
    // real download.
    Future<void> expectRejected(String url) async {
      await expectLater(
        UpdateService().download(url: url, onProgress: (_) {}),
        throwsA(isA<HttpException>()),
      );
    }

    test('rejects plaintext http even for the real repository', () async {
      await expectRejected(
          'http://github.com/AnishtayiN/vpn/releases/download/v9.9.9/app.apk');
    });

    test('rejects a foreign host carrying the repository path', () async {
      await expectRejected(
          'https://evil.example/AnishtayiN/vpn/releases/download/v9.9.9/app.apk');
      await expectRejected(
          'https://github.com.evil.example/AnishtayiN/vpn/releases/download/v9.9.9/app.apk');
    });

    test('rejects another GitHub repository', () async {
      await expectRejected(
          'https://github.com/someone-else/vpn/releases/download/v9.9.9/app.apk');
      await expectRejected(
          'https://github.com/AnishtayiN/other/releases/download/v9.9.9/app.apk');
    });

    test('rejects non-URL and empty input', () async {
      await expectRejected('not a url');
      await expectRejected('');
    });
  });
}
