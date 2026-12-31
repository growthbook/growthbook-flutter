import '../Model/url_target.dart';
import 'browser_url.dart';

/// Experiment URL targeting, ported from `isURLTargeted` in the JS SDK.
///
/// A rule that cannot be evaluated never matches, so this never throws.
class UrlTargeting {
  const UrlTargeting._();

  // `*` is not valid in a host, so patterns carry this instead while parsed
  static const _wildcard = '_____';

  static final _bareHost = RegExp(r'^([^:/?]*)\.');
  static final _outerSlash = RegExp(r'^/|/$');

  /// Whether [url] is targeted by [targets]: no exclude rule matches, and an
  /// include rule matches or there are none.
  static bool isUrlTargeted(String? url, List<GBUrlTarget> targets) {
    if (targets.isEmpty) return false;

    final actual = BrowserUrl.tryParse(url ?? '', baseHost: '_');
    var hasIncludeRules = false;
    var isIncluded = false;

    for (final target in targets) {
      final match = actual != null && _matches(actual, target);
      if (!target.include) {
        if (match) return false;
      } else {
        hasIncludeRules = true;
        if (match) isIncluded = true;
      }
    }

    return isIncluded || !hasIncludeRules;
  }

  static bool _matches(BrowserUrl actual, GBUrlTarget target) {
    final pattern = target.pattern;
    if (pattern == null) return false;
    return switch (target.type) {
      GBUrlTargetType.simple => _matchesSimple(actual, pattern),
      GBUrlTargetType.regex => _matchesRegex(actual, pattern),
      GBUrlTargetType.unknown => false,
    };
  }

  static bool _matchesRegex(BrowserUrl actual, String pattern) {
    try {
      final regex = RegExp(pattern);
      final href = actual.href;
      if (regex.hasMatch(href)) return true;
      // By length, as in the JS SDK: the origin is "null" for custom schemes,
      // and may then be longer than the URL
      final originLength = actual.origin.length;
      return regex.hasMatch(
          originLength < href.length ? href.substring(originLength) : '');
    } on FormatException {
      return false;
    }
  }

  static bool _matchesSimple(BrowserUrl actual, String pattern) {
    // With a host but no scheme, assume https
    final expected = BrowserUrl.tryParse(
      pattern
          .replaceFirstMapped(_bareHost, (m) => 'https://${m[1]}.')
          .replaceAll('*', _wildcard),
      baseHost: _wildcard,
    );
    if (expected == null) return false;

    if (!_matchesPart(actual.host, expected.host) ||
        !_matchesPart(actual.path, expected.path, isPath: true)) {
      return false;
    }

    // The hash only counts when the pattern has one
    if (expected.hash.isNotEmpty && !_matchesPart(actual.hash, expected.hash)) {
      return false;
    }

    final actualParams = actual.queryParams;
    return expected.queryParams.every((param) {
      final value = actualParams
          .where((p) => p.key == param.key)
          .map((p) => p.value)
          .firstOrNull;
      return _matchesPart(value ?? '', param.value);
    });
  }

  static bool _matchesPart(String actual, String pattern,
      {bool isPath = false}) {
    var source = RegExp.escape(pattern).replaceAll(_wildcard, '.*');
    if (isPath) {
      // Leading and trailing slashes are optional in paths
      source = '/?${source.replaceAll(_outerSlash, '')}/?';
    }
    return RegExp('^$source\$', caseSensitive: false).hasMatch(actual);
  }
}
