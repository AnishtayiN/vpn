import 'dart:convert';

/// A parsed proxy share link: `vless://`, `vmess://`, `trojan://`, `ss://`,
/// `socks://`, `http://`, `wireguard://`, `hysteria2://`.
///
/// The parsing rules follow the share-link formats every V2Ray-style client
/// accepts (the same link shapes BPB-VPN's `proxy_uri.dart` parses, under
/// GPLv3 — re-implemented here in our own code; see README/CHANGELOG).
class ProxyUri {
  /// Xray protocol name: vless, vmess, trojan, shadowsocks, socks, http,
  /// wireguard, hysteria2.
  final String protocol;
  final String server;
  final int port;
  final Map<String, String> params;
  final String remark;

  const ProxyUri({
    required this.protocol,
    required this.server,
    required this.port,
    this.params = const {},
    this.remark = '',
  });

  String? operator [](String key) {
    final v = params[key];
    return v == null || v.isEmpty ? null : v;
  }

  static const supportedSchemes = {
    'vless',
    'vmess',
    'trojan',
    'ss',
    'socks',
    'socks5',
    'http',
    'wireguard',
    'wg',
    'hysteria2',
    'hy2',
  };

  /// Parses [input]; throws [FormatException] when it is not a supported link.
  factory ProxyUri.parse(String input) {
    final text = input.trim();
    final schemeEnd = text.indexOf('://');
    if (schemeEnd <= 0) throw const FormatException('Not a proxy link');
    final scheme = text.substring(0, schemeEnd).toLowerCase();
    if (!supportedSchemes.contains(scheme)) {
      throw FormatException('Unsupported protocol: $scheme');
    }

    var body = text.substring(schemeEnd + 3);
    var remark = '';
    final hash = body.indexOf('#');
    if (hash >= 0) {
      remark = _tryDecode(body.substring(hash + 1));
      body = body.substring(0, hash);
    }

    if (scheme == 'vmess') return _parseVmess(body, remark);
    // WireGuard keys are base64: a literal "+" in the query is part of a key,
    // not a space.
    if (scheme == 'wireguard' || scheme == 'wg') {
      body = body.replaceAll('+', '%2B');
    }

    // ss:// may carry the whole "method:password@host:port" base64-encoded.
    if (scheme == 'ss' && !body.contains('@')) {
      final query = body.indexOf('?');
      final encoded = query >= 0 ? body.substring(0, query) : body;
      body = decodeBase64Loose(encoded) +
          (query >= 0 ? body.substring(query) : '');
    }

    body = _encodeUserInfo(body);
    final uri = Uri.parse('$scheme://$body');
    if (uri.host.isEmpty ||
        !uri.hasPort ||
        uri.port < 1 ||
        uri.port > 65535) {
      throw const FormatException('Link is missing host or port');
    }

    final params = Map<String, String>.of(uri.queryParameters);
    final userInfo = Uri.decodeComponent(uri.userInfo);
    final protocol = switch (scheme) {
      'ss' => 'shadowsocks',
      'socks5' => 'socks',
      'wg' => 'wireguard',
      'hy2' => 'hysteria2',
      _ => scheme,
    };

    switch (protocol) {
      case 'vless':
        params['uuid'] = userInfo;
      case 'trojan':
        params['password'] = userInfo;
      case 'wireguard':
        // wireguard://<private key>@host:port?publickey=…&address=…&mtu=…
        //   &presharedkey=…&dns=…&keepalive=…#name
        if (userInfo.isEmpty || params['publickey'] == null) {
          throw const FormatException('WireGuard link is missing its keys');
        }
        params['privateKey'] = userInfo;
      case 'hysteria2':
        // hysteria2://<auth>@host:port?sni=…&obfs=salamander
        //   &obfs-password=…&pinSHA256=…&mport=…#name
        params['auth'] = userInfo;
      case 'shadowsocks':
        final creds =
            userInfo.contains(':') ? userInfo : decodeBase64Loose(userInfo);
        final sep = creds.indexOf(':');
        if (sep < 0) {
          throw const FormatException('Invalid shadowsocks credentials');
        }
        params['method'] = creds.substring(0, sep);
        params['password'] = creds.substring(sep + 1);
      case 'socks':
      case 'http':
        if (userInfo.isNotEmpty) {
          var creds = userInfo;
          if (!creds.contains(':')) {
            try {
              creds = decodeBase64Loose(creds);
            } on FormatException {
              // Plain username without a password.
            }
          }
          final sep = creds.indexOf(':');
          params['user'] = sep < 0 ? creds : creds.substring(0, sep);
          if (sep >= 0) params['pass'] = creds.substring(sep + 1);
        }
    }

    return ProxyUri(
      protocol: protocol,
      server: uri.host,
      port: uri.port,
      params: params,
      remark: remark,
    );
  }

  /// Percent-encodes the base64 characters `/` and `=` (and `+`) inside the
  /// userinfo, so a WireGuard private key or a base64 shadowsocks credential
  /// containing them cannot terminate the URI authority early and turn the
  /// rest of the key into a path. The split is at the *last* `@` before the
  /// query, so an unencoded `@` inside a password survives too. Already
  /// percent-encoded userinfo is untouched (`%2F` carries no raw `/`).
  static String _encodeUserInfo(String body) {
    final query = body.indexOf('?');
    final authority = query >= 0 ? body.substring(0, query) : body;
    final at = authority.lastIndexOf('@');
    if (at <= 0) return body;
    // Only when what follows the last `@` really is host:port (a path may
    // follow it): otherwise the `@` belongs to a path, not to userinfo.
    final hostPort = authority.substring(at + 1).split('/').first;
    if (!RegExp(r':\d+$').hasMatch(hostPort)) return body;
    final userInfo = authority
        .substring(0, at)
        .replaceAll('/', '%2F')
        .replaceAll('=', '%3D')
        .replaceAll('+', '%2B');
    return userInfo + body.substring(at);
  }

  static ProxyUri _parseVmess(String body, String remark) {
    final json = jsonDecode(decodeBase64Loose(body)) as Map<String, dynamic>;
    String s(String k) => json[k]?.toString() ?? '';
    final port = int.tryParse(s('port')) ?? 0;
    if (s('add').isEmpty || port < 1 || port > 65535) {
      throw const FormatException('VMess link is missing host or port');
    }
    final aid = s('aid');
    if (aid.isNotEmpty && (int.tryParse(aid) ?? -1) < 0) {
      throw const FormatException('VMess link has an invalid alterId');
    }
    return ProxyUri(
      protocol: 'vmess',
      server: s('add'),
      port: port,
      remark: remark.isNotEmpty ? remark : s('ps'),
      params: {
        'uuid': s('id'),
        'type': s('net'),
        'headerType': s('type'),
        'serviceName': s('path'),
        'authority': s('authority'),
        'path': s('path'),
        'host': s('host'),
        'security': s('tls'),
        'sni': s('sni'),
        'fp': s('fp'),
        'alpn': s('alpn'),
        'pcs': s('pcs'),
        'vcn': s('vcn'),
        // alterId (`aid`) and the VMess cipher (`scy`) used to be dropped,
        // so a link asking for a non-default cipher silently ran `auto`.
        'aid': aid,
        'alterId': aid,
        'scy': s('scy'),
        'cipher': s('scy'),
      },
    );
  }

  static String _tryDecode(String s) {
    try {
      return Uri.decodeComponent(s);
    } catch (_) {
      return s;
    }
  }
}

/// Decodes standard or URL-safe base64, with or without padding.
String decodeBase64Loose(String input) {
  var s = input
      .trim()
      .replaceAll(RegExp(r'\s'), '')
      .replaceAll('-', '+')
      .replaceAll('_', '/');
  final pad = s.length % 4;
  if (pad == 1) throw const FormatException('Invalid base64');
  if (pad > 0) s += '=' * (4 - pad);
  return utf8.decode(base64.decode(s), allowMalformed: true);
}
