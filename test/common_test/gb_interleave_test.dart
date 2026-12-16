import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Cache/caching_manager.dart';
import 'package:growthbook_sdk_flutter/src/Interleave/interleave.dart';
import 'package:growthbook_sdk_flutter/src/Utils/crypto.dart';
import 'package:logger/logger.dart';

import '../mocks/payload_client.dart';

const _key = 'search';

/// A payload with one running interleaving experiment, [_key], that targets
/// everyone with an `id`.
Map<String, dynamic> _payload({
  Map<String, dynamic>? interleavings,
  bool withFlag = true,
  String trackingKey = 'search-tk',
}) =>
    {
      'features': {
        if (withFlag)
          '\$interleave:$_key': {
            'defaultValue': 'popular',
            'rules': [
              {
                'id': '\$interleave:$_key',
                'force': {'interleave': true},
                'coverage': 1,
                'hashAttribute': 'id',
                'seed': 'search-seed',
                'hashVersion': 2,
              }
            ],
          },
        'other': {'defaultValue': true},
      },
      'interleavings': interleavings ?? _interleavings(trackingKey),
    };

Map<String, dynamic> _interleavings([String trackingKey = 'search-tk']) => {
      _key: {
        'trackingKey': trackingKey,
        'hashAttribute': 'id',
        'seed': 'search-seed',
        'variations': [
          {
            'key': 'popular',
            'config': {'list': 'popular'}
          },
          {
            'key': 'buyers-pick',
            'config': {'list': 'buyers'}
          },
        ],
      },
    };

const _lists = {
  'popular': ['a', 'b', 'c', 'd', 'e'],
  'buyers': ['a', 'x', 'c', 'y', 'z'],
  'fallback': ['f1', 'f2'],
};

List<String> _getList(Map<String, dynamic> config) =>
    _lists[config['list']] ?? (throw StateError('unknown list'));

final _keyBytes = Uint8List.fromList(List.generate(16, (i) => i * 7 % 256));
final _encryptionKey = base64.encode(_keyBytes);

String _encrypt(Object? json) {
  final iv = Uint8List.fromList(List.generate(16, (i) => 255 - i));
  final cipher = Crypto().encrypt(
      _keyBytes, iv, Uint8List.fromList(utf8.encode(jsonEncode(json))));
  return '${base64.encode(iv)}.${base64.encode(cipher)}';
}

Future<GrowthBookSDK> _sdk(
  PayloadClient client, {
  Map<String, dynamic> attributes = const {'id': 'u1'},
  String? encryptionKey,
  bool remoteEval = false,
  GBInterleaveExposureHandler? onExposure,
  List<GrowthBookPlugin> plugins = const [],
  CacheRefreshHandlerV2? refreshHandler,
}) {
  final builder = GBSDKBuilderApp(
    apiKey: 'key',
    hostURL: 'https://example.growthbook.io',
    attributes: attributes,
    encryptionKey: encryptionKey,
    remoteEval: remoteEval,
    // Every refresh fetches, rather than serving the cache
    ttlSeconds: 0,
    client: client,
    growthBookTrackingCallBack: (_) {},
  );
  if (onExposure != null) builder.setInterleaveExposureHandler(onExposure);
  if (refreshHandler != null) builder.setRefreshHandlerV2(refreshHandler);
  plugins.forEach(builder.addPlugin);
  return builder.initialize();
}

Future<GBInterleaveResult<String>> _interleave(GrowthBookSDK sdk,
        {String rankingId = 'r1'}) =>
    sdk.interleave<String>(
      key: _key,
      fallbackConfig: {'list': 'fallback'},
      rankingId: rankingId,
      getList: _getList,
    );

class _EventPlugin extends GrowthBookPlugin {
  final events = <(String, Map<String, dynamic>?, Map<String, dynamic>?)>[];

  @override
  void initialize(String clientKey) {}

  @override
  void onExperimentViewed(GBExperiment experiment, GBExperimentResult result,
      Map<String, dynamic>? attributes) {}

  @override
  void onFeatureEvaluated(String featureKey, GBFeatureResult result,
      Map<String, dynamic>? attributes) {}

  @override
  Future<void> close() async {}

  @override
  void logEvent(String eventName, Map<String, dynamic>? properties,
      Map<String, dynamic>? attributes) {
    events.add((eventName, properties, attributes));
  }
}

void main() {
  setUp(() => CachingManager().clearCache());
  tearDown(() => CachingManager().clearCache());

  group('payload', () {
    test('reads interleavings from a fetched payload', () async {
      final sdk = await _sdk(PayloadClient(_payload()));

      final rankers = sdk.getInterleaveRankersForKey(_key);
      expect(rankers.map((r) => r.key), ['popular', 'buyers-pick']);
      expect(rankers[1].config, {'list': 'buyers'});
      expect((await _interleave(sdk)).inExperiment, isTrue);
    });

    test('a payload without interleavings clears them', () async {
      final client = PayloadClient(_payload());
      final sdk = await _sdk(client);
      client.payload = {..._payload()}..remove('interleavings');

      await sdk.refresh();

      expect(sdk.getInterleaveRankers(), isEmpty);
      final result = await _interleave(sdk);
      expect(result.reason, GBInterleaveReason.noExperiment);
      expect(result.result, _lists['fallback']);
    });

    test('a section that is not an object reads as none, keeping the features',
        () async {
      final payload = _payload()..['interleavings'] = ['not', 'an', 'object'];
      final sdk = await _sdk(PayloadClient(payload));

      expect(sdk.getInterleaveRankers(), isEmpty);
      expect(sdk.feature('other').on, isTrue);
    });

    test('decrypts encryptedInterleavings', () async {
      final payload = {
        'encryptedFeatures': _encrypt(_payload()['features']),
        'encryptedInterleavings': _encrypt(_interleavings()),
      };
      final sdk =
          await _sdk(PayloadClient(payload), encryptionKey: _encryptionKey);

      expect(sdk.getInterleaveRankersForKey(_key), hasLength(2));
      expect((await _interleave(sdk)).inExperiment, isTrue);
    });

    test('interleavings that cannot be decrypted clear them, not the features',
        () async {
      final client = PayloadClient({
        'encryptedFeatures': _encrypt(_payload()['features']),
        'encryptedInterleavings': _encrypt(_interleavings('first')),
      });
      final sdk = await _sdk(client, encryptionKey: _encryptionKey);
      client.payload = {
        'encryptedFeatures': _encrypt({
          ...(_payload()['features'] as Map<String, dynamic>),
          'added': {'defaultValue': 1},
        }),
        'encryptedInterleavings': 'not-base64.!!',
      };

      await sdk.refresh();

      expect(sdk.feature('added').value, 1, reason: 'features still apply');
      final result = await _interleave(sdk);
      expect(result.reason, GBInterleaveReason.noExperiment);
      expect(
          await CachingManager()
              .getContent(fileName: Constant.interleavingsCache),
          isEmpty);
    });

    test('features that cannot be decrypted leave the interleavings alone',
        () async {
      final client = PayloadClient({
        'encryptedFeatures': _encrypt(_payload()['features']),
        'encryptedInterleavings': _encrypt(_interleavings('first')),
      });
      final sdk = await _sdk(client, encryptionKey: _encryptionKey);
      client.payload = {
        'encryptedFeatures':
            'AAAAAAAAAAAAAAAAAAAAAA==.AAAAAAAAAAAAAAAAAAAAAA==',
        'encryptedInterleavings': _encrypt(_interleavings('second')),
      };

      await sdk.refresh();

      final result = await _interleave(sdk);
      expect(result.trackingProps['experiment_id'], 'first');
    });

    test('a refresh handler already sees the interleavings of its payload',
        () async {
      final client = PayloadClient(_payload(trackingKey: 'first'));
      GrowthBookSDK? sdk;
      final calls = <Future<GBInterleaveResult<String>>>[];
      sdk = await _sdk(client, onExposure: (_) {}, refreshHandler: (_, __) {
        // interleave() decides what to draft when called, so this pins the
        // definitions the handler sees
        if (sdk != null) calls.add(_interleave(sdk));
      });
      client.payload = _payload(trackingKey: 'second');

      await sdk.refresh();

      expect(calls, isNotEmpty);
      final result = await calls.last;
      expect(result.trackingProps['experiment_id'], 'second');
    });
  });

  group('cache', () {
    test('a new instance reads them from the cache when offline', () async {
      await _sdk(PayloadClient(_payload()));
      await CachingManager().getContent(fileName: Constant.interleavingsCache);

      final offline = PayloadClient(const {})..fail = true;
      final sdk = await _sdk(offline);

      expect(sdk.getInterleaveRankersForKey(_key), hasLength(2));
      expect((await _interleave(sdk)).inExperiment, isTrue);
    });

    test('encrypted interleavings stay encrypted at rest', () async {
      final encrypted = _encrypt(_interleavings());
      await _sdk(
          PayloadClient({
            'encryptedFeatures': _encrypt(_payload()['features']),
            'encryptedInterleavings': encrypted,
          }),
          encryptionKey: _encryptionKey);

      final cached = await CachingManager()
          .getContent(fileName: Constant.interleavingsCache);
      expect(utf8.decode(cached!), encrypted);

      final offline = PayloadClient(const {})..fail = true;
      final sdk = await _sdk(offline, encryptionKey: _encryptionKey);
      expect(sdk.getInterleaveRankersForKey(_key), hasLength(2));
    });

    test('the features cache does not carry a copy of them', () async {
      await _sdk(
          PayloadClient({
            ..._payload(),
            'encryptedInterleavings': _encrypt(_interleavings()),
          }),
          encryptionKey: _encryptionKey);

      final cached =
          await CachingManager().getContent(fileName: Constant.featureCache);
      final json = jsonDecode(utf8.decode(cached!)) as Map<String, dynamic>;
      expect(json, contains('features'));
      expect(json, isNot(contains('interleavings')));
      expect(json, isNot(contains('encryptedInterleavings')));
    });

    test('a payload without interleavings clears the cached ones', () async {
      final client = PayloadClient(_payload());
      final sdk = await _sdk(client);
      client.payload = {..._payload()}..remove('interleavings');
      await sdk.refresh();

      final offline = PayloadClient(const {})..fail = true;
      final restarted = await _sdk(offline);

      expect(restarted.getInterleaveRankers(), isEmpty);
    });
  });

  group('remote evaluation', () {
    test('ignores what an earlier session cached, and warns once', () async {
      // A client-side session leaves definitions in the cache
      await _sdk(PayloadClient(_payload()));
      final warnings = <String>[];
      void listener(LogEvent event) => warnings.add('${event.message}');
      Logger.addLogListener(listener);
      addTearDown(() => Logger.removeLogListener(listener));
      final client = PayloadClient(const {},
          remoteEvalReply: {..._payload()}..remove('interleavings'));

      final sdk = await _sdk(client, remoteEval: true, onExposure: (_) {});
      final first = await _interleave(sdk);
      await _interleave(sdk);

      expect(sdk.getInterleaveRankers(), isEmpty);
      expect(first.reason, GBInterleaveReason.noExperiment);
      expect(warnings.where((w) => w.contains('not supported with remote')),
          hasLength(1));
    });

    test('a reply with interleavings applies them, and one without keeps them',
        () async {
      final client = PayloadClient(const {},
          remoteEvalReply: _payload(trackingKey: 'remote'));
      final sdk = await _sdk(client, remoteEval: true, onExposure: (_) {});
      expect(await _trackingKeyOf(sdk), 'remote');

      client.remoteEvalReply = {..._payload()}..remove('interleavings');
      await sdk.refreshForRemoteEval();

      expect(await _trackingKeyOf(sdk), 'remote');
    });
  });

  group('rankers', () {
    test('leave out experiments without their flag or two rankers', () async {
      final interleavings = {
        ..._interleavings(),
        'flagless': _interleavings()[_key],
        'one': {
          'variations': [
            {'key': 'a', 'config': {}}
          ]
        },
      };
      final payload = _payload(interleavings: interleavings);
      (payload['features'] as Map)['\$interleave:one'] = {'defaultValue': 'a'};
      final sdk = await _sdk(PayloadClient(payload));

      expect(sdk.getInterleaveRankers().keys, [_key]);
      expect(sdk.getInterleaveRankersForKey('flagless'), isEmpty);
      expect(sdk.getInterleaveRankersForKey('one'), isEmpty);
      expect(sdk.getInterleaveRankersForKey('missing'), isEmpty);
    });

    test('are copies the caller can change freely', () async {
      final sdk = await _sdk(PayloadClient(_payload()));

      sdk.getInterleaveRankersForKey(_key)[0].config['list'] = 'changed';

      expect(sdk.getInterleaveRankersForKey(_key)[0].config['list'], 'popular');
    });
  });

  group('exposures', () {
    test('reach the handler and the plugins with the drafting attributes',
        () async {
      final plugin = _EventPlugin();
      final exposures = <GBInterleaveExposure>[];
      final sdk = await _sdk(PayloadClient(_payload()),
          onExposure: exposures.add, plugins: [plugin]);

      final release = Completer<void>();
      final pending = sdk.interleave<String>(
        key: _key,
        fallbackConfig: const {},
        rankingId: 'r1',
        getList: (config) async {
          await release.future;
          return _getList(config);
        },
      );
      sdk.setAttributes({'id': 'someone-else'});
      release.complete();
      final result = await pending;

      expect(exposures, hasLength(1));
      expect(exposures.single.hashValue, 'u1');
      final event = plugin.events.single;
      expect(event.$1, GBInterleaveExposure.eventName);
      expect(event.$2, exposures.single.toJson());
      expect(event.$2!['items'], hasLength(result.result.length));
      expect(event.$3, {'id': 'u1'});
    });

    test('are reported once per drafted call, and never when not drafted',
        () async {
      final exposures = <GBInterleaveExposure>[];
      final sdk =
          await _sdk(PayloadClient(_payload()), onExposure: exposures.add);

      await _interleave(sdk);
      await _interleave(sdk);
      await sdk.interleave<String>(
          key: _key,
          fallbackConfig: const {},
          enabled: false,
          getList: _getList);

      expect(exposures, hasLength(2));
    });

    test('an async handler that fails is caught', () async {
      final errors = <Object>[];
      final sdk = await runZonedGuarded(
          () => _sdk(PayloadClient(_payload()), onExposure: (_) async {
                await Future<void>.delayed(Duration.zero);
                throw StateError('async handler');
              }),
          (e, _) => errors.add(e))!;

      await runZonedGuarded(() async {
        expect((await _interleave(sdk)).inExperiment, isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }, (e, _) => errors.add(e));

      expect(errors, isEmpty);
    });

    test('a throwing handler does not break serving', () async {
      final sdk = await _sdk(PayloadClient(_payload()),
          onExposure: (_) => throw StateError('handler'));

      final result = await _interleave(sdk);

      expect(result.inExperiment, isTrue);
    });

    test('warns once when nothing records them', () async {
      final warnings = <String>[];
      void listener(LogEvent event) {
        if (event.level == Level.warning) warnings.add('${event.message}');
      }

      Logger.addLogListener(listener);
      addTearDown(() => Logger.removeLogListener(listener));
      final sdk = await _sdk(PayloadClient(_payload()));

      await _interleave(sdk);
      await _interleave(sdk);

      expect(warnings.where((w) => w.contains('Interleave exposures')),
          hasLength(1));
    });

    test('do not warn when a handler records them', () async {
      final warnings = <String>[];
      void listener(LogEvent event) => warnings.add('${event.message}');
      Logger.addLogListener(listener);
      addTearDown(() => Logger.removeLogListener(listener));
      final sdk = await _sdk(PayloadClient(_payload()), onExposure: (_) {});

      await _interleave(sdk);

      expect(
          warnings.where((w) => w.contains('Interleave exposures')), isEmpty);
    });
  });

  group('rankers run', () {
    test('both at once', () async {
      final sdk = await _sdk(PayloadClient(_payload()), onExposure: (_) {});
      final started = <String>[];
      final release = Completer<void>();

      final pending = sdk.interleave<String>(
        key: _key,
        fallbackConfig: const {},
        getList: (config) async {
          started.add(config['list'] as String);
          await release.future;
          return _getList(config);
        },
      );
      await Future<void>.delayed(Duration.zero);

      expect(started, ['popular', 'buyers']);
      release.complete();
      expect((await pending).inExperiment, isTrue);
    });

    test('the first ranker failing fails the call once the second settles',
        () async {
      final sdk = await _sdk(PayloadClient(_payload()), onExposure: (_) {});
      final failure = StateError('first');
      final second = Completer<List<String>>();
      var settled = false;

      final pending = sdk.interleave<String>(
        key: _key,
        fallbackConfig: const {},
        getList: (config) {
          if (config['list'] == 'popular') throw failure;
          return second.future;
        },
      );
      pending.then<void>((_) {}, onError: (Object _) {
        settled = true;
      });
      await Future<void>.delayed(Duration.zero);

      expect(settled, isFalse);
      second.complete(['x']);
      await expectLater(pending, throwsA(same(failure)));
    });

    test('the second ranker throwing synchronously serves the first', () async {
      final exposures = <GBInterleaveExposure>[];
      final sdk =
          await _sdk(PayloadClient(_payload()), onExposure: exposures.add);

      final result = await sdk.interleave<String>(
        key: _key,
        fallbackConfig: const {},
        getList: (config) => config['list'] == 'buyers'
            ? throw StateError('second')
            : _getList(config),
      );

      expect(result.reason, GBInterleaveReason.rankerFailed);
      expect(result.variation, 'popular');
      expect(result.result, _lists['popular']);
      expect(exposures, isEmpty);
    });

    test('get a copy of the config', () async {
      final sdk = await _sdk(PayloadClient(_payload()), onExposure: (_) {});

      await sdk.interleave<String>(
        key: _key,
        fallbackConfig: const {},
        getList: (config) {
          final list = _getList(config);
          config['list'] = 'changed';
          return list;
        },
      );

      expect(sdk.getInterleaveRankersForKey(_key)[0].config['list'], 'popular');
    });
  });

  group('options', () {
    test('rankingId defaults to a random version 4 UUID', () async {
      final sdk = await _sdk(PayloadClient(_payload()), onExposure: (_) {});

      final first = await _interleaveWithoutRankingId(sdk);
      final second = await _interleaveWithoutRankingId(sdk);

      final uuid = RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
      expect(first.rankingId, matches(uuid));
      expect(second.rankingId, isNot(first.rankingId));
      expect(first.trackingProps['ranking_id'], first.rankingId);
    });

    test('a negative maxItems is treated as 0', () async {
      final sdk = await _sdk(PayloadClient(_payload()), onExposure: (_) {});

      final drafted = await sdk.interleave<String>(
          key: _key, fallbackConfig: const {}, maxItems: -1, getList: _getList);
      final served = await sdk.interleave<String>(
          key: _key,
          fallbackConfig: const {},
          maxItems: -1,
          enabled: false,
          getList: _getList);

      expect(drafted.result, isEmpty);
      expect(served.result, isEmpty);
    });

    test('getItemId identifies items of the app\'s own types', () async {
      final sdk = await _sdk(PayloadClient(_payload()), onExposure: (_) {});

      final result = await sdk.interleave<_Product>(
        key: _key,
        fallbackConfig: const {},
        rankingId: 'r1',
        getItemId: (product) => product.sku,
        getList: (config) => [for (final id in _getList(config)) _Product(id)],
      );
      final asStrings = await _interleave(sdk);

      expect(result.inExperiment, isTrue);
      expect(result.result.map((p) => p.sku), asStrings.result);
    });

    test('items of the app\'s own types without getItemId are served unmixed',
        () async {
      final sdk = await _sdk(PayloadClient(_payload()), onExposure: (_) {});

      final result = await sdk.interleave<_Product>(
        key: _key,
        fallbackConfig: const {},
        getList: (config) => [for (final id in _getList(config)) _Product(id)],
      );

      expect(result.reason, GBInterleaveReason.noItemId);
      expect(result.result.map((p) => p.sku), _lists['popular']);
    });

    test('eventProperties carry the item and the tracking props', () async {
      final sdk = await _sdk(PayloadClient(_payload()), onExposure: (_) {});

      final result = await _interleave(sdk);

      expect(result.eventProperties('b'), {
        'experiment_id': 'search-tk',
        'ranking_id': 'r1',
        'item_id': 'b',
      });
    });
  });

  group('JS value rules', () {
    test('default item ids', () {
      expect(defaultInterleaveItemId('a'), 'a');
      expect(defaultInterleaveItemId(''), '');
      expect(defaultInterleaveItemId(7), '7');
      expect(defaultInterleaveItemId(1.0), '1');
      expect(defaultInterleaveItemId(1.5), '1.5');
      expect(defaultInterleaveItemId(true), '');
      expect(defaultInterleaveItemId(null), '');
      expect(defaultInterleaveItemId(const _Product('a')), '');
      expect(defaultInterleaveItemId({'id': 'a'}), 'a');
      expect(defaultInterleaveItemId({'id': 3}), '3');
      expect(defaultInterleaveItemId({'id': true}), 'true');
      expect(defaultInterleaveItemId({'id': null}), '');
      expect(defaultInterleaveItemId({'name': 'a'}), '');
    });

    test('integer ids keep every digit', () {
      // 2^53 + 1 is not a double, so rounding would merge it with 2^53
      const big = 9007199254740993;
      expect(defaultInterleaveItemId(big), '9007199254740993');
      expect(defaultInterleaveItemId({'id': big}), '9007199254740993');
    }, testOn: 'vm');

    test('hash values', () {
      expect(interleaveHashValue('u1'), 'u1');
      expect(interleaveHashValue(123), '123');
      expect(interleaveHashValue(1.5), '1.5');
      expect(interleaveHashValue(true), 'true');
      expect(interleaveHashValue([1, null, 'a']), '1,,a');
      expect(interleaveHashValue({'a': 1}), '[object Object]');
      for (final falsy in [null, false, 0, 0.0, double.nan, '']) {
        expect(interleaveHashValue(falsy), isNull, reason: '$falsy');
      }
    });

    test('ranking ids are version 4 UUIDs', () {
      final id = generateRankingId(Random(1));
      expect(id, hasLength(36));
      expect(id[14], '4');
      expect('89ab'.contains(id[19]), isTrue);
    });
  });

  group('FeaturedDataModel', () {
    test('reads sections of the wrong type as none', () {
      final model = FeaturedDataModel.fromJson(
          jsonDecode('{"features": {}, "interleavings": "nope", '
              '"encryptedInterleavings": 42}'));

      expect(model.interleavings, isNull);
      expect(model.encryptedInterleavings, isNull);
    });
  });
}

Future<GBInterleaveResult<String>> _interleaveWithoutRankingId(
        GrowthBookSDK sdk) =>
    sdk.interleave<String>(
        key: _key, fallbackConfig: const {}, getList: _getList);

/// The tracking key [sdk] drafts with, or null when it doesn't draft.
Future<String?> _trackingKeyOf(GrowthBookSDK sdk) async =>
    (await _interleave(sdk)).trackingProps['experiment_id'];

class _Product {
  const _Product(this.sku);

  final String sku;
}
