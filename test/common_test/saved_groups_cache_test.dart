import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Cache/caching_manager.dart';
import 'package:growthbook_sdk_flutter/src/Utils/crypto.dart';

import '../mocks/network_mock.dart';

/// Serves [payload] on every request.
class _PayloadClient extends MockNetworkClient {
  const _PayloadClient(this.payload);
  final Map<String, dynamic> payload;

  @override
  Future<void> consumeGetRequest(
      String url, OnSuccess onSuccess, OnError onError) async {
    await onSuccess(jsonDecode(jsonEncode(payload)) as Map<String, dynamic>);
  }

  @override
  Future<void> consumePostRequest(String baseUrl, Map<String, dynamic> params,
      OnSuccess onSuccess, OnError onError) async {
    await onSuccess(jsonDecode(jsonEncode(payload)) as Map<String, dynamic>);
  }
}

const _encryptionKey = 'Ns04T5n9+59rl2x3SlNHtQ==';

String _encrypt(Object? json) {
  final iv = Uint8List(16);
  final encrypted = Crypto()
      .encrypt(base64Decode(_encryptionKey), iv, utf8.encode(jsonEncode(json)));
  return '${base64Encode(iv)}.${base64Encode(encrypted)}';
}

Map<String, dynamic> _rule(String operator) => {
      'defaultValue': false,
      'rules': [
        {
          'condition': {
            'id': {operator: 'admins'}
          },
          'force': true,
        }
      ],
    };

void main() {
  final payload = <String, dynamic>{
    'features': {
      'members-only': _rule(r'$inGroup'),
      'everyone-else': _rule(r'$notInGroup'),
    },
    'savedGroups': {
      'admins': ['user-1'],
    },
  };

  Future<GrowthBookSDK> start(BaseClient client,
          {bool remoteEval = false, String? encryptionKey}) =>
      GBSDKBuilderApp(
        apiKey: 'key',
        encryptionKey: encryptionKey,
        hostURL: 'https://example.growthbook.io',
        attributes: {'id': 'user-1'},
        client: client,
        growthBookTrackingCallBack: (_) {},
        backgroundSync: false,
        remoteEval: remoteEval,
      ).initialize();

  tearDown(() => CachingManager().clearCache());

  for (final remoteEval in [false, true]) {
    test('offline start uses the cached saved groups (remoteEval: $remoteEval)',
        () async {
      final online =
          await start(_PayloadClient(payload), remoteEval: remoteEval);
      expect(online.isOn('members-only'), isTrue);
      expect(online.isOn('everyone-else'), isFalse);

      final offline = await start(const MockNetworkClient(error: true),
          remoteEval: remoteEval);
      expect(offline.isOn('members-only'), isTrue);
      expect(offline.isOn('everyone-else'), isFalse);
    });
  }

  test('offline start uses the cached saved groups of an encrypted payload',
      () async {
    final online = await start(
      _PayloadClient({
        'encryptedFeatures': _encrypt(payload['features']),
        'encryptedSavedGroups': _encrypt(payload['savedGroups']),
      }),
      encryptionKey: _encryptionKey,
    );
    expect(online.isOn('members-only'), isTrue);
    expect(online.isOn('everyone-else'), isFalse);

    final offline = await start(const MockNetworkClient(error: true),
        encryptionKey: _encryptionKey);
    expect(offline.isOn('members-only'), isTrue);
    expect(offline.isOn('everyone-else'), isFalse);
  });

  test('a corrupt saved groups cache still serves the cached features',
      () async {
    await start(_PayloadClient(payload));
    await CachingManager().saveContent(
      fileName: Constant.savedGroupsCache,
      content: Uint8List.fromList(utf8.encode('[not json')),
    );

    final offline = await start(const MockNetworkClient(error: true));
    expect(offline.features.keys, contains('members-only'));
    expect(offline.context.savedGroups, isNull);
  });
}
