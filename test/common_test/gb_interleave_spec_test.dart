import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Cache/caching_manager.dart';
import 'package:growthbook_sdk_flutter/src/Interleave/interleave.dart';

import '../mocks/payload_client.dart';
import '../test_cases/interleave_test_cases.dart';

/// Runs the shared interleaving cases (`teamDraft`, `interleave`); see
/// interleave_test_cases.dart for where they come from.
void main() {
  final cases = jsonDecode(gbInterleaveTestCases) as Map<String, dynamic>;

  setUp(() => CachingManager().clearCache());
  tearDown(() => CachingManager().clearCache());

  test('teamDraft', () {
    final teamDraftCases = cases['teamDraft'] as List;
    expect(teamDraftCases, hasLength(19));

    for (final item in teamDraftCases) {
      final name = item[0] as String;
      final lists = [item[1] as List, item[2] as List];
      final firstPickers = (item[3] as List).cast<int>();
      final maxItems = item[4] as int?;
      final expected = item[5] as Map<String, dynamic>;

      final ids = [
        for (final list in lists)
          [for (final x in list) defaultInterleaveItemId(x)]
      ];
      final picks = teamDraft(
        ids,
        (round) => firstPickers[round % firstPickers.length],
        maxItems: maxItems,
      );

      expect(
          [for (final p in picks) lists[p.ranker][p.index]], expected['items'],
          reason: name);
      expect([
        for (var i = 0; i < picks.length; i++)
          {
            'itemId': ids[picks[i].ranker][picks[i].index],
            'variation': ['A', 'B'][picks[i].ranker],
            'position': i,
            'competitive': picks[i].competitive,
          }
      ], expected['meta'], reason: name);
    }
  });

  test('interleave', () async {
    final interleaveCases = cases['interleave'] as List;
    expect(interleaveCases, hasLength(54));

    for (final item in interleaveCases) {
      final name = item[0] as String;
      final environment = item[1] as Map<String, dynamic>;
      final options = item[2] as Map<String, dynamic>;
      final expected = item[3] as Map<String, dynamic>;
      final lists = options['lists'] as Map<String, dynamic>;

      await CachingManager().clearCache();
      final exposures = <GBInterleaveExposure>[];
      final sdk = await GBSDKBuilderApp(
        apiKey: 'key',
        hostURL: 'https://example.growthbook.io',
        attributes: environment['attributes'] as Map<String, dynamic>,
        enable: environment['enabled'] as bool? ?? true,
        qaMode: environment['qaMode'] as bool? ?? false,
        client: PayloadClient(environment['payload'] as Map<String, dynamic>),
        growthBookTrackingCallBack: (_) {},
      ).setInterleaveExposureHandler(exposures.add).initialize();

      GBInterleaveResult<dynamic>? result;
      Object? error;
      try {
        result = await sdk.interleave<dynamic>(
          key: options['key'] as String,
          fallbackConfig: options['fallbackConfig'] as Map<String, dynamic>,
          rankingId: options['rankingId'] as String,
          enabled: options['enabled'] as bool? ?? true,
          maxItems: options['maxItems'] as int?,
          // A ranker is a named list; a name the case doesn't list stands for
          // a ranker that fails
          getList: (config) {
            final list = lists[config['list']];
            if (list == null) throw StateError('no list');
            return list as List;
          },
        );
      } catch (e) {
        error = e;
      }

      if (expected['error'] == true) {
        expect(error, isA<StateError>(), reason: name);
        expect(exposures, isEmpty, reason: name);
        continue;
      }
      expect(error, isNull, reason: name);
      expect(result!.result, expected['result'], reason: name);
      expect(result.inExperiment, expected['inExperiment'], reason: name);
      expect(result.variation, expected['variation'], reason: name);
      expect(result.trackingProps, expected['trackingProps'], reason: name);
      expect(result.rankingId, options['rankingId'], reason: name);
      expect(result.reason == null, result.inExperiment,
          reason: '$name: a reason exactly when not interleaved');

      final exposure = expected['exposure'] as Map<String, dynamic>?;
      if (exposure == null) {
        expect(exposures, isEmpty, reason: name);
        continue;
      }
      expect(exposures, hasLength(1), reason: name);
      final actual = exposures.single.toJson()..remove('timestamp');
      expect(actual, exposure, reason: name);
    }
  });
}
