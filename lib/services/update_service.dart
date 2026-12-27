import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../app_info.dart';
import '../models/engine_state.dart';
import 'app_log.dart';
import 'core_update.dart';

/// Checks GitHub Releases internally to know when a new build exists,
/// but never exposes the repository link to the user — all UI surfaces
/// point to the Telegram channel [AppInfo.telegramUrl].
///
/// The result drives a *mandatory* update: any release newer than the running
/// build takes the app out of service, so every failure mode is reported
/// explicitly through [UpdateInfo.checkFailed] instead of silently looking
/// "up to date" — a network blip must never be mistaken for a green light.
class UpdateService {
  static const owner = AppInfo.owner;
  static const repo = AppInfo.repo;
  static final latestUri =
      Uri.parse('https://api.github.com/repos/$owner/$repo/releases/latest');
  // Internal fallback — but UI will always show Telegram URL instead.
  static const githubHtml = AppInfo.releasesUrl;
  static const telegramUrl = AppInfo.telegramUrl;
  static final _allowedHost = 'github.com';
  static final _allowedPrefix =
      'https://github.com/$owner/$repo/releases/download/';
  static final _objectsPrefix = 'https://objects.githubusercontent.com/';

  Future<UpdateInfo> check({Duration timeout = const Duration(seconds: 20)}) async {
    final info = await PackageInfo.fromPlatform();
    final current = info.version.isEmpty ? AppInfo.version : info.version;
    try {
      final res = await http.get(
        latestUri,
        headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'VoidrauVPN/$current',
        },
      ).timeout(timeout);
      if (res.statusCode == 404) {
        // No release published yet: nothing to enforce.
        return UpdateInfo(current: current, latest: current, htmlUrl: telegramUrl);
      }
      if (res.statusCode != 200) {
        throw HttpException('GitHub ${res.statusCode}');
      }
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final tag = (json['tag_name'] ?? '').toString();
      final latest = tag.startsWith('v') ? tag.substring(1) : tag;
      // Phase 4: a prerelease/draft must never retire every client.
      // releases/latest already excludes them, but the force-update
      // gate is exactly the wrong place to trust that alone — a
      // `-rc1` tag published as a full release, or an endpoint
      // change, would otherwise brick the installed base.
      final prerelease = json['prerelease'] == true ||
          json['draft'] == true ||
          isPrereleaseVersion(latest);
      final notes = (json['body'] ?? '').toString();
      // We read html_url from GitHub but we deliberately expose Telegram URL to the user.
      // The GitHub page is only for internal version detection.
      String? apk;
      String? exe;
      String? apkSha;
      String? exeSha;
      String? zip;
      String? zipSha;
      String? manifestUrl;
      String? sumsUrl;
      final assets = <String, String>{};
      final digests = <String, String>{};
      for (final asset in (json['assets'] as List? ?? const [])) {
        final map = Map<String, dynamic>.from(asset as Map);
        final name = '${map['name']}';
        final url = '${map['browser_download_url']}';
        if (!_allowedUrl(url)) continue;
        assets[name.toLowerCase()] = url;
        final digest = '${map['digest'] ?? ''}'.replaceFirst('sha256:', '');
        if (digest.length == 64) digests[name.toLowerCase()] = digest;
        if (name.toLowerCase() == 'sha256sums.txt') sumsUrl = url;
        if (name.toLowerCase().endsWith('.apk') &&
            name.toLowerCase().contains('universal')) {
          apk = url;
          if (digest.length == 64) apkSha = digest;
        }
        if (name.toLowerCase().endsWith('.apk') && apk == null) {
          apk = url;
          if (digest.length == 64) apkSha = digest;
        }
        if (name.toLowerCase().contains('installer') &&
            name.toLowerCase().endsWith('.exe')) {
          exe = url;
          if (digest.length == 64) exeSha = digest;
        }
        if (name.toLowerCase().endsWith('.exe') &&
            name.toLowerCase().contains('windows') &&
            exe == null) {
          exe = url;
          if (digest.length == 64) exeSha = digest;
        }
        // The portable zip feeds core-only updates (Windows): only the
        // tunnel core files are refreshed from it, in place.
        if (name.toLowerCase().endsWith('.zip') &&
            name.toLowerCase().contains('portable')) {
          zip = url;
          if (digest.length == 64) zipSha = digest;
        }
        if (name.toLowerCase() == 'core-manifest.json') {
          manifestUrl = url;
        }
      }
      if (sumsUrl != null && (apkSha == null || exeSha == null || zipSha == null)) {
        final sums = await _loadSums(sumsUrl);
        apkSha ??= _sumFor(sums, assets, apk);
        exeSha ??= _sumFor(sums, assets, exe);
        zipSha ??= _sumFor(sums, assets, zip);
      }
      // The core manifest (when the release ships one) declares whether
      // this release may be applied as a core-only refresh. Best effort:
      // a missing/unreadable manifest just means "not declared here".
      CoreUpdateManifest? manifest;
      if (manifestUrl != null) {
        try {
          final mres = await http.get(Uri.parse(manifestUrl), headers: {
            'User-Agent': 'VoidrauVPN/$current',
          }).timeout(const Duration(seconds: 15));
          if (mres.statusCode == 200) {
            manifest = CoreUpdateManifest.tryParse(mres.body);
          }
        } catch (e) {
          AppLog.report('update.manifest', e);
        }
      }
      return UpdateInfo(
        current: current,
        latest: latest.isEmpty ? current : latest,
        notes: notes,
        apkUrl: apk,
        exeUrl: exe,
        apkSha256: apkSha,
        exeSha256: exeSha,
        zipUrl: zip,
        zipSha256: zipSha,
        manifest: manifest,
        // IMPORTANT: show Telegram channel to user, not GitHub link
        htmlUrl: telegramUrl,
        available: !prerelease && _isNewer(latest, current),
      );
    } catch (_) {
      return UpdateInfo(
        current: current,
        latest: current,
        htmlUrl: telegramUrl,
        checkFailed: true,
      );
    }
  }

  Future<Map<String, String>> _loadSums(String url) async {
    try {
      final res = await http.get(Uri.parse(url), headers: {
        'User-Agent': 'VoidrauVPN/${AppInfo.version}',
      }).timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) return {};
      return parseSha256Sums(res.body);
    } catch (_) {
      return {};
    }
  }

  static String? _sumFor(
    Map<String, String> sums,
    Map<String, String> assets,
    String? url,
  ) {
    if (url == null) return null;
    final name = url.split('/').last.toLowerCase();
    return sums[name];
  }

  static Map<String, String> parseSha256Sums(String body) {
    final map = <String, String>{};
    for (final line in body.split(RegExp(r'\r?\n'))) {
      final m = RegExp(r'^([a-fA-F0-9]{64})\s+\*?(.+)$').firstMatch(line.trim());
      if (m != null) {
        map[m.group(2)!.split(RegExp(r'[/\\]')).last.toLowerCase()] =
            m.group(1)!.toLowerCase();
      }
    }
    return map;
  }

  static bool _allowedUrl(String url) {
    final u = url.toLowerCase();
    // GitHub downloads must be https; a plaintext http:// URL can be swapped
    // by an on-path attacker before we hash-verify.
    if (u.startsWith(_allowedPrefix.toLowerCase())) {
      return _allowedPrefix.toLowerCase().startsWith('https://') ||
          Uri.tryParse(url)?.scheme == 'https';
    }
    if (u.startsWith(_objectsPrefix)) {
      return Uri.tryParse(url)?.scheme == 'https';
    }
    final parsed = Uri.tryParse(url);
    return parsed != null &&
        parsed.scheme == 'https' &&
        parsed.host == _allowedHost &&
        parsed.path.contains('/$owner/$repo/');
  }

  /// Safe local filename for a downloaded update asset (Phase 3.7):
  /// basename only, `[A-Za-z0-9._-]` only, never a leading dot, never
  /// empty. A crafted asset name (`../../x`, `a&b.exe`, `x y.apk`)
  /// cannot traverse out of the updates dir or smuggle shell syntax
  /// into the installer launch. Pure, for unit tests.
  static String sanitizeAssetName(String name) {
    var base = name.split(RegExp(r'[/\\]')).last.trim();
    base = base.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    base = base.replaceAll(RegExp(r'^\.+'), '');
    if (base.isEmpty || base == '.' || base == '..') return 'update.bin';
    return base;
  }

  Future<File> download({
    required String url,
    String? expectedSha256,
    required void Function(double progress) onProgress,
  }) async {
    if (!_allowedUrl(url)) {
      throw const HttpException('update URL is not from this repository');
    }
    // Phase 3.7: downloads land in the updates/ subdir — the only
    // tree the Android FileProvider exposes (file_paths.xml).
    final tmp = await getTemporaryDirectory();
    final dir = Directory(p.join(tmp.path, 'updates'));
    await dir.create(recursive: true);
    final segments = Uri.tryParse(url)?.pathSegments ?? const <String>[];
    final rawName = segments.isNotEmpty ? segments.last : url.split('/').last;
    final file = File(p.join(dir.path, sanitizeAssetName(rawName)));
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', 'VoidrauVPN/${AppInfo.version}');
      final res = await req.close();
      if (res.statusCode != 200) {
        throw HttpException('download ${res.statusCode}');
      }
      final total = res.contentLength;
      final sink = file.openWrite();
      var got = 0;
      try {
        await for (final chunk in res) {
          sink.add(chunk);
          got += chunk.length;
          if (total > 0) onProgress(got / total);
        }
        await sink.close();
      } catch (_) {
        // Never leave a partial download or a leaked IOSink behind: a later
        // run must not trust a half-written file.
        await sink.close();
        if (await file.exists()) await file.delete();
        rethrow;
      }
      // Verify whenever a digest is provided; fail closed when it is absent
      // so a compromised manifest can never push unverified binaries.
      if (expectedSha256 == null || expectedSha256.length != 64) {
        await file.delete();
        throw const FileSystemException(
            'refusing to install update without a valid sha-256 digest');
      }
      if (!await verifySha256(file, expectedSha256)) {
        await file.delete();
        throw const FileSystemException('SHA-256 mismatch');
      }
      onProgress(1);
      return file;
    } finally {
      client.close(force: true);
    }
  }

  /// True when [file]'s SHA-256 equals [expectedSha256] (case-insensitive).
  /// A missing/short digest never verifies — fail closed. Stream-hashed:
  /// a large installer must not be read whole into RAM. Pure file IO, for
  /// unit tests (Phase 8); [download] is the only production caller.
  static Future<bool> verifySha256(File file, String? expectedSha256) async {
    if (expectedSha256 == null || expectedSha256.length != 64) return false;
    final hash = (await sha256.bind(file.openRead()).first).toString();
    return hash.toLowerCase() == expectedSha256.toLowerCase();
  }

  static bool isNewer(String latest, String current) => _isNewer(latest, current);

  /// Semver ordering for two version strings (a leading `v` and build
  /// metadata are ignored; a prerelease sorts before its release).
  /// Negative when [a] is older than [b], positive when newer.
  static int compareVersions(String a, String b) {
    List<int> parts(String v) => v
        .trim()
        .replaceFirst(RegExp(r'^[vV]'), '')
        .split('-')
        .first
        .split('+')
        .first
        .split(RegExp(r'[^0-9]+'))
        .where((e) => e.isNotEmpty)
        .map(int.parse)
        .toList();
    final pa = parts(a);
    final pb = parts(b);
    for (var i = 0; i < 3; i++) {
      final x = i < pa.length ? pa[i] : 0;
      final y = i < pb.length ? pb[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    final preA = isPrereleaseVersion(a);
    final preB = isPrereleaseVersion(b);
    if (preA != preB) return preA ? -1 : 1;
    if (!preA) return 0;
    String suffix(String v) =>
        v.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
    return suffix(a).compareTo(suffix(b));
  }

  /// True when [version] carries a semver prerelease suffix
  /// (`2.0.0-rc1`, `1.9.0-beta.2`). Build metadata (`+build`) is not
  /// a prerelease. Pure, for unit tests.
  static bool isPrereleaseVersion(String version) {
    final v = version.trim();
    final core = v.startsWith('v') ? v.substring(1) : v;
    final dash = core.indexOf('-');
    if (dash <= 0) return false;
    // Only a dash after the numeric core counts; the suffix must
    // start with an alphanumeric (semver identifier).
    return RegExp(r'^\d+(\.\d+)*-[0-9A-Za-z]').hasMatch(core);
  }

  static bool _isNewer(String latest, String current) {
    // A prerelease target never force-updates anyone (Phase 4),
    // even when its core version is higher: `2.0.0-rc1` must not
    // retire clients on 1.9.0. The reverse counts: the full
    // `1.9.0` release IS newer than a running `1.9.0-rc1`.
    if (isPrereleaseVersion(latest)) return false;
    List<int> parts(String v) => v
        .split('-')
        .first
        .split('+')
        .first
        .split(RegExp(r'[^0-9]+'))
        .where((e) => e.isNotEmpty)
        .map(int.parse)
        .toList();
    final a = parts(latest);
    final b = parts(current);
    for (var i = 0; i < 3; i++) {
      final x = i < a.length ? a[i] : 0;
      final y = i < b.length ? b[i] : 0;
      if (x != y) return x > y;
    }
    // Same core: a full release supersedes a running prerelease.
    return isPrereleaseVersion(current);
  }
}

/// Extracts the human changelog from a GitHub release body.
///
/// The release workflow wraps the author's notes in fixed boilerplate:
///
/// ```
/// ## VoidrauVPN v1.9.0
///
/// <author notes>
///
/// > **Important:** as soon as a release is published, …
///
/// ### Downloads — read this first on Android
/// …
/// ```
///
/// The "what's new" notice shows only the author notes: the version
/// header is dropped and everything from the Important blockquote (or
/// the Downloads heading) on is cut. A body without the boilerplate is
/// returned as-is (minus a leading version header), so hand-written
/// releases still read correctly.
class ReleaseNotes {
  static String userNotes(String body) {
    final lines = body.split(RegExp(r'\r?\n'));
    final out = <String>[];
    for (final line in lines) {
      final t = line.trim();
      if (t.startsWith('> **Important:**') ||
          t.startsWith('### Downloads')) {
        break;
      }
      out.add(line);
    }
    // Drop the leading "## VoidrauVPN vX.Y.Z" header (the dialog titles
    // the version itself).
    while (out.isNotEmpty && out.first.trim().isEmpty) {
      out.removeAt(0);
    }
    if (out.isNotEmpty &&
        RegExp(r'^#{1,3}\s+VoidrauVPN\s+v?\d+\.\d+\.\d+')
            .hasMatch(out.first.trim())) {
      out.removeAt(0);
    }
    return out.join('\n').trim();
  }
}
