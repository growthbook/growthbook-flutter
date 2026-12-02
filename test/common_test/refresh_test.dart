import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Cache/caching_manager.dart';

import '../mocks/scripted_client.dart';

void main() {
  group('GrowthBookSDK.refresh()', () {
    final cachingManager = CachingManager();
    final sdks = <GrowthBookSDK>[];

    setUp(() => cachingManager.clearCache());

    tearDown(() async {
      for (final sdk in sdks) {
        await sdk.dispose();
      }
      sdks.clear();
      await cachingManager.clearCache();
    });

    Future<GrowthBookSDK> build(BaseClient client,
        {bool remoteEval = false}) async {
      final sdk = await GBSDKBuilderApp(
        apiKey: 'sdk-refresh-test',
        hostURL: 'https://example.growthbook.io',
        attributes: {'id': 'user-1'},
        client: client,
        growthBookTrackingCallBack: (_) {},
        remoteEval: remoteEval,
      ).initialize();
      sdks.add(sdk);
      return sdk;
    }

    test('reaches the network while the cache is still fresh', () async {
      final client = ScriptedClient([null]);
      final sdk = await build(client);
      expect(client.requests, 1);

      await sdk.refresh();

      expect(client.requests, 2);
      expect(sdk.feature('flag').value, 2);
    });

    test('reaches the network in remote eval mode', () async {
      final client = ScriptedClient([null]);
      final sdk = await build(client, remoteEval: true);

      await sdk.refresh();

      expect(client.requests, 2);
    });
  });
}
