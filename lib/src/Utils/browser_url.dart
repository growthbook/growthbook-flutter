import 'dart:convert';

/// A URL split the way a browser's `URL` class does it.
///
/// [Uri] can't stand in for it: it decodes and re-cases percent-encoding,
/// leaves international hosts out of punycode, and accepts URLs without a host.
/// Any of these makes a targeting rule behave differently than in the JS SDK.
///
/// Not covered: IP address shorthands, and Unicode normalization of
/// international hosts beyond lowercasing.
class BrowserUrl {
  const BrowserUrl._({
    required this.origin,
    required this.host,
    required this.path,
    required String beforeQuery,
    required String? query,
    required String? fragment,
  })  : _beforeQuery = beforeQuery,
        _query = query,
        _fragment = fragment;

  /// `scheme://host`, or the string `null` for schemes that have no origin.
  final String origin;

  /// Host with its port, unless that is the scheme's default.
  final String host;
  final String path;

  final String _beforeQuery;
  final String? _query;
  final String? _fragment;

  /// The fragment with its `#`, or an empty string.
  String get hash => (_fragment ?? '').isEmpty ? '' : '#$_fragment';

  String get href => _hrefWith(_query);

  /// [href] with [params] as its query.
  String hrefWithQuery(List<MapEntry<String, String>> params) => _hrefWith([
        for (final param in params)
          '${_encodeForm(param.key)}=${_encodeForm(param.value)}',
      ].join('&'));

  String _hrefWith(String? query) => [
        _beforeQuery,
        if (query != null) '?$query',
        if (_fragment != null) '#$_fragment',
      ].join();

  static const _defaultPorts = {
    'http': 80,
    'https': 443,
    'ws': 80,
    'wss': 443,
    'ftp': 21,
  };

  static final _outerControls = RegExp(r'^[\x00-\x20]+|[\x00-\x20]+$');
  static final _lineBreaks = RegExp(r'[\t\n\r]');
  static final _scheme = RegExp(r'^[a-zA-Z][a-zA-Z0-9+.\-]*:');
  static final _leadingSlashes = RegExp(r'^/*');
  static final _hostAndPort = RegExp(r'^(\[[^\]]*\]|[^:\[\]]*)(?::([0-9]*))?$');
  static final _invalidHost = RegExp(r'[\x00-\x20#%/<>?@\\^|\x7f]');
  static final _encodedDot = RegExp('%2e', caseSensitive: false);
  static final _strayPercent = RegExp('%(?![0-9a-fA-F]{2})');

  /// Parses [input], taking `https://`[baseHost] as the base of a relative
  /// URL. Returns `null` when a browser would reject it, or when it is relative
  /// and there is no [baseHost].
  static BrowserUrl? tryParse(String input, {String? baseHost}) {
    var rest = input.replaceAll(_outerControls, '').replaceAll(_lineBreaks, '');

    String? fragment;
    (rest, fragment) = _cut(rest, '#');
    String? query;
    (rest, query) = _cut(rest, '?');

    final schemeMatch = _scheme.stringMatch(rest);
    if (schemeMatch == null && baseHost == null) return null;
    final scheme = schemeMatch == null
        ? 'https'
        : schemeMatch.substring(0, schemeMatch.length - 1).toLowerCase();
    rest = rest.substring(schemeMatch?.length ?? 0);

    final hasDefaultPort = _defaultPorts.containsKey(scheme);
    final isSpecial = hasDefaultPort || scheme == 'file';
    if (isSpecial) rest = rest.replaceAll(r'\', '/');

    // Without `//`, a URL with the scheme of its base is relative to it
    final isRelative = schemeMatch == null ||
        (baseHost != null && scheme == 'https' && !rest.startsWith('//'));

    String? authority;
    if (hasDefaultPort && (!isRelative || rest.startsWith('//'))) {
      // Any number of slashes, even none, may come before the host
      rest = rest.replaceFirst(_leadingSlashes, '');
      (authority, rest) = _splitAuthority(rest);
    } else if (rest.startsWith('//')) {
      (authority, rest) = _splitAuthority(rest.substring(2));
    } else if (isRelative) {
      authority = baseHost;
    } else if (scheme == 'file') {
      authority = '';
    }

    var userInfo = '';
    var host = '';
    if (authority != null) {
      final at = authority.lastIndexOf('@');
      if (at > 0) userInfo = _encodeUserInfo(authority.substring(0, at));
      final parsed =
          _parseHost(authority.substring(at + 1), scheme, isSpecial: isSpecial);
      if (parsed == null) return null;
      if (parsed.isEmpty && (hasDefaultPort || at >= 0)) return null;
      host = parsed;
    }

    final String path;
    if (authority == null && !rest.startsWith('/')) {
      // No hierarchy to resolve, as in `mailto:`
      path = _encode(rest, '');
    } else if (rest.isEmpty && !isSpecial) {
      path = '';
    } else {
      path = _resolveDots(_encode(rest, ' "<>^`{}'));
    }

    return BrowserUrl._(
      origin: hasDefaultPort ? '$scheme://$host' : 'null',
      host: host,
      path: path,
      beforeQuery: [
        '$scheme:',
        if (authority != null) '//$userInfo$host',
        path,
      ].join(),
      query:
          query == null ? null : _encode(query, isSpecial ? ' "<>\'' : ' "<>'),
      fragment: fragment == null ? null : _encode(fragment, ' "<>`'),
    );
  }

  /// The decoded query parameters in order, duplicates included.
  List<MapEntry<String, String>> get queryParams => [
        for (final param in (_query ?? '').split('&'))
          if (param.isNotEmpty)
            if (_cut(param, '=') case (final name, final value))
              MapEntry(_decode(name), _decode(value ?? '')),
      ];

  static String _decode(String part) =>
      Uri.decodeQueryComponent(part.replaceAll(_strayPercent, '%25'),
          encoding: const Utf8Codec(allowMalformed: true));

  /// Encodes [text] as a browser's `URLSearchParams` does.
  static String _encodeForm(String text) =>
      _encode(text, ' !"#\$%&\'()+,/:;<=>?@[\\]^`{|}~').replaceAll('%20', '+');

  static (String, String?) _cut(String text, String separator) {
    final i = text.indexOf(separator);
    return i < 0 ? (text, null) : (text.substring(0, i), text.substring(i + 1));
  }

  static (String, String) _splitAuthority(String text) {
    final i = text.indexOf('/');
    return i < 0 ? (text, '') : (text.substring(0, i), text.substring(i));
  }

  static String? _parseHost(String text, String scheme,
      {required bool isSpecial}) {
    final match = _hostAndPort.firstMatch(text);
    if (match == null) return null;

    final portText = match[2] ?? '';
    final port = portText.isEmpty ? null : int.tryParse(portText);
    if (portText.isNotEmpty && (port == null || port > 65535)) return null;

    var host = match[1]!;
    if (isSpecial) {
      host = utf8
          .decode(_percentDecode(host), allowMalformed: true)
          .toLowerCase()
          .split('.')
          .map(_toAscii)
          .join('.');
      if (_invalidHost.hasMatch(host)) return null;
    } else {
      if (_invalidHost.hasMatch(host.replaceAll('%', ''))) return null;
      host = _encode(host, '');
    }

    return port == null || port == _defaultPorts[scheme] ? host : '$host:$port';
  }

  static String _encodeUserInfo(String text) {
    const reserved = ' "#/:;<=>?@[\\]^`{|}';
    final (user, password) = _cut(text, ':');
    final encoded = [
      _encode(user, reserved),
      if (password != null && password.isNotEmpty) _encode(password, reserved),
    ].join(':');
    return encoded.isEmpty ? '' : '$encoded@';
  }

  static List<int> _percentDecode(String text) {
    final bytes = utf8.encode(text);
    final decoded = <int>[];
    for (var i = 0; i < bytes.length; i++) {
      final code = bytes[i] == 0x25 && i + 2 < bytes.length
          ? int.tryParse(String.fromCharCodes(bytes, i + 1, i + 3), radix: 16)
          : null;
      decoded.add(code ?? bytes[i]);
      if (code != null) i += 2;
    }
    return decoded;
  }

  /// Percent-encodes controls, non-ASCII characters and [reserved]. Escapes
  /// already in [text] stay as they are.
  static String _encode(String text, String reserved) {
    final result = StringBuffer();
    for (final byte in utf8.encode(text)) {
      if (byte < 0x20 ||
          byte > 0x7e ||
          reserved.contains(String.fromCharCode(byte))) {
        result
            .write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      } else {
        result.writeCharCode(byte);
      }
    }
    return result.toString();
  }

  static String _resolveDots(String path) {
    final segments =
        (path.startsWith('/') ? path.substring(1) : path).split('/');
    final resolved = <String>[];
    for (final (i, segment) in segments.indexed) {
      final dots = segment.replaceAll(_encodedDot, '.');
      if (dots == '.' || dots == '..') {
        if (dots == '..' && resolved.isNotEmpty) resolved.removeLast();
        if (i == segments.length - 1) resolved.add('');
      } else {
        resolved.add(segment);
      }
    }
    return '/${resolved.join('/')}';
  }

  /// Converts a host label to punycode (RFC 3492) if it isn't ASCII.
  static String _toAscii(String label) {
    final runes = label.runes.toList();
    if (runes.every((r) => r < 0x80)) return label;

    const base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700;
    String digit(int d) => String.fromCharCode(d < 26 ? 97 + d : 22 + d);

    final output = StringBuffer('xn--');
    final ascii = runes.where((r) => r < 0x80).toList();
    output.write(String.fromCharCodes(ascii));
    if (ascii.isNotEmpty) output.write('-');

    var n = 0x80, delta = 0, bias = 72, handled = ascii.length;
    while (handled < runes.length) {
      final next = runes.where((r) => r >= n).reduce((a, b) => a < b ? a : b);
      delta += (next - n) * (handled + 1);
      n = next;
      for (final rune in runes) {
        if (rune < n) delta++;
        if (rune != n) continue;

        var q = delta;
        for (var k = base;; k += base) {
          final t = (k - bias).clamp(tMin, tMax);
          if (q < t) break;
          output.write(digit(t + (q - t) % (base - t)));
          q = (q - t) ~/ (base - t);
        }
        output.write(digit(q));

        delta = handled == ascii.length ? delta ~/ damp : delta ~/ 2;
        handled++;
        delta += delta ~/ handled;
        var k = 0;
        while (delta > (base - tMin) * tMax ~/ 2) {
          delta ~/= base - tMin;
          k += base;
        }
        bias = k + (base - tMin + 1) * delta ~/ (delta + skew);
        delta = 0;
      }
      delta++;
      n++;
    }
    return output.toString();
  }
}
