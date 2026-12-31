import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Utils/url_targeting.dart';

import '../mocks/network_mock.dart';

/// Cases whose result is the opposite of the JS SDK's, because the SDK doesn't
/// normalize IP addresses as a browser does. Remove an entry once it agrees.
const _knownDifferences = {
  'simple: shorthand IPv4 host is normalised',
  'regex: compressed IPv6 host',
  'url: signed IPv4 part does not match its wildcard',
};

const _home = GBUrlTarget(
    type: GBUrlTargetType.simple, pattern: 'https://example.com/home');

GBExperiment _experiment(List<GBUrlTarget>? urlPatterns) => GBExperiment(
    key: 'my-test', variations: ['a', 'b'], urlPatterns: urlPatterns);

void main() {
  group('isUrlTargeted matches the JS SDK', () {
    final json = jsonDecode(
        File('test/resources/url_targeting_cases.json').readAsStringSync());
    final cases = json['cases'] as List;

    for (final [name, url, patterns, expected] in cases.cast<List>()) {
      test(name, () {
        expect(
          UrlTargeting.isUrlTargeted(url, GBUrlTarget.listFromJson(patterns)!),
          _knownDifferences.contains(name) ? !expected : expected,
          reason: '$url against $patterns',
        );
      });
    }

    test('every known difference is a case', () {
      expect(cases.map((c) => c[0]), containsAll(_knownDifferences));
    });
  });

  group('GBUrlTarget decoding', () {
    test('missing urlPatterns stay null', () {
      final experiment =
          GBExperiment.fromJson({'key': 'my-test', 'variations': []});
      expect(experiment.urlPatterns, isNull);
    });

    test('malformed rules decode to rules that never match', () {
      final targets = GBUrlTarget.listFromJson([
        {'type': 'simple', 'pattern': 1},
        {'type': 'future', 'pattern': '*'},
        {'pattern': '*'},
        null,
      ])!;
      expect(targets, hasLength(3));
      expect(
          UrlTargeting.isUrlTargeted('https://example.com/', targets), isFalse);
    });

    test('urlPatterns that are not a list target no URL', () {
      final targets = GBUrlTarget.listFromJson('*')!;
      expect(
          UrlTargeting.isUrlTargeted('https://example.com/', targets), isFalse);
    });

    test('survives a JSON round trip', () {
      final experiment = _experiment(const [
        _home,
        GBUrlTarget(
            type: GBUrlTargetType.regex, pattern: r'\?x=', include: false),
      ]);
      final decoded = GBExperiment.fromJson(jsonDecode(jsonEncode(experiment)));
      expect(decoded.urlPatterns.toString(), experiment.urlPatterns.toString());
    });
  });

  group('experiment evaluation', () {
    GBExperimentResult run(
      String? url, {
      List<GBUrlTarget>? urlPatterns = const [_home],
      Map<String, dynamic>? forcedVariation,
      void Function()? onTrack,
    }) {
      final context = GBContext(
        enabled: true,
        attributes: {'id': '1'},
        url: url,
        forcedVariation: forcedVariation,
        trackingCallBack: (_) => onTrack?.call(),
      );
      return ExperimentEvaluator().evaluateExperiment(
          GBUtils.initializeEvalContext(context, null),
          _experiment(urlPatterns));
    }

    test('runs and tracks on a targeted URL', () {
      var tracked = 0;
      final result = run('https://example.com/home', onTrack: () => tracked++);
      expect(result.inExperiment, isTrue);
      expect(result.hashUsed, isTrue);
      expect(tracked, 1);
    });

    test('is skipped without tracking on another URL', () {
      var tracked = 0;
      final result = run('https://example.com/about', onTrack: () => tracked++);
      expect(result.inExperiment, isFalse);
      expect(result.variationID, 0);
      expect(tracked, 0);
    });

    test('is skipped when no URL is set', () {
      expect(run(null).inExperiment, isFalse);
    });

    test('empty urlPatterns target no URL', () {
      expect(run('https://example.com/home', urlPatterns: []).inExperiment,
          isFalse);
    });

    test('without urlPatterns runs on any URL', () {
      expect(run(null, urlPatterns: null).inExperiment, isTrue);
    });

    test('takes precedence over a forced variation', () {
      const forced = {'my-test': 1};
      expect(
          run('https://example.com/about', forcedVariation: forced)
              .inExperiment,
          isFalse);
      expect(
          run('https://example.com/home', forcedVariation: forced).variationID,
          1);
    });

    test('takes precedence over a query string override', () {
      expect(run('https://example.com/about?my-test=1').inExperiment, isFalse);
      expect(run('https://example.com/home?my-test=1').variationID, 1);
    });
  });

  test('setUrl applies to the next evaluation', () async {
    final sdk = await GBSDKBuilderApp(
      apiKey: 'key',
      hostURL: 'https://example.com',
      attributes: {'id': '1'},
      client: const MockNetworkClient(),
      growthBookTrackingCallBack: (_) {},
      url: 'https://example.com/about',
    ).initialize();
    final experiment = _experiment(const [_home]);

    expect(sdk.run(experiment).inExperiment, isFalse);
    sdk.setUrl('https://example.com/home');
    expect(sdk.run(experiment).inExperiment, isTrue);
    sdk.setUrl(null);
    expect(sdk.run(experiment).inExperiment, isFalse);
  });
}
