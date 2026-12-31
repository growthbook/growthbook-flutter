import '../Model/experiment.dart';
import '../Model/experiment_result.dart';
import 'browser_url.dart';
import 'logger.dart';
import 'url_targeting.dart';

/// URL redirect experiments, ported from the auto experiment flow of the JS
/// SDK. Only resolves the URL; navigating there is up to the app.
class UrlRedirects {
  const UrlRedirects._();

  /// Runs the redirect experiments among [experiments] in order until the user
  /// is in one, and returns the URL it redirects to from [currentUrl], or
  /// `null` when it doesn't redirect or there is no such experiment.
  ///
  /// Other experiments are never run: that would track an exposure to changes
  /// this SDK doesn't apply, such as those of the visual editor.
  static String? resolve(
    Iterable<GBExperiment> experiments,
    String? currentUrl,
    GBExperimentResult Function(GBExperiment experiment) run,
  ) {
    final current = BrowserUrl.tryParse(currentUrl ?? '');
    if (current == null) return null;

    for (final experiment in experiments) {
      if (experiment.manual == true || !_isValidRedirect(experiment)) continue;

      final result = run(experiment);
      if (!result.inExperiment) continue;

      // The first experiment the user is in decides, redirect or not
      return _redirectUrl(experiment, result, current);
    }
    return null;
  }

  static String? _redirectUrl(
      GBExperiment experiment, GBExperimentResult result, BrowserUrl current) {
    final target = _urlRedirect(result.value);
    if (target == null) return null;

    final url = experiment.persistQueryString == true
        ? mergeQueryStrings(current, target)
        : target;
    if (UrlTargeting.isUrlTargeted(url, experiment.urlPatterns!)) {
      logger.d('Skip redirect because the redirect URL is targeted too');
      return null;
    }
    return url;
  }

  /// Adds the query parameters of [current] to [redirectUrl], except those it
  /// already sets.
  static String mergeQueryStrings(BrowserUrl current, String redirectUrl) {
    final redirect = BrowserUrl.tryParse(redirectUrl);
    if (redirect == null) return redirectUrl;

    final params = redirect.queryParams;
    final names = {for (final param in params) param.key};
    final added = [
      for (final param in current.queryParams)
        if (names.add(param.key)) param,
    ];
    return added.isEmpty
        ? redirect.href
        : redirect.hrefWithQuery([...params, ...added]);
  }

  /// Whether [experiment] redirects, and only to absolute URLs.
  static bool _isValidRedirect(GBExperiment experiment) {
    if (experiment.urlPatterns == null) return false;
    final redirects = experiment.variations
        .where((v) => v is Map && v.containsKey('urlRedirect'));
    return redirects.isNotEmpty &&
        redirects
            .map(_urlRedirect)
            .nonNulls
            .every((url) => BrowserUrl.tryParse(url) != null);
  }

  static String? _urlRedirect(Object? variation) {
    final url = variation is Map ? variation['urlRedirect'] : null;
    return url is String && url.isNotEmpty ? url : null;
  }
}
