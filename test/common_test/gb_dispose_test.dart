import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';

import '../mocks/network_mock.dart';

/// What an instance still reports once the app has disposed it: nothing.
void main() {
  group('GrowthBookSDK.dispose()', () {
    late List<GBTrackData> exposures;
    late List<String> usages;

    Future<GrowthBookSDK> build() {
      exposures = [];
      usages = [];
      return (GBSDKBuilderApp(
        apiKey: 'sdk-dispose-test',
        hostURL: 'https://host.com',
        attributes: const {'id': 'user-1'},
        growthBookTrackingCallBack: exposures.add,
        client: const MockNetworkClient(),
      )..setFeatureUsageCallback((key, _) => usages.add(key)))
          .initialize();
    }

    final experiment = GBExperiment(key: 'exp', variations: [0, 1]);

    test('does not report an exposure again once the history is cleared',
        () async {
      final sdk = await build();
      sdk.run(experiment);
      expect(exposures, hasLength(1));

      await sdk.dispose();
      sdk.run(experiment);

      expect(exposures, hasLength(1));
    });

    test('keeps tracking off across a context rebuild', () async {
      final sdk = await build();
      await sdk.dispose();

      // A new user is a new exposure, and setAttributes() rebuilds the
      // evaluation context from GBContext, which still holds the callback.
      sdk.setAttributes({'id': 'user-2'});
      sdk.run(experiment);

      expect(exposures, isEmpty);
    });

    test('stops feature usage events, also across a rebuild', () async {
      final sdk = await build();
      sdk.feature('flag');
      expect(usages, ['flag']);

      await sdk.dispose();
      sdk.feature('flag');
      sdk.setAttributes({'id': 'user-2'});
      sdk.feature('flag');

      expect(usages, ['flag']);
    });

    test('still evaluates', () async {
      final sdk = await build();
      await sdk.dispose();

      expect(sdk.run(experiment).inExperiment, isTrue);
    });
  });
}
