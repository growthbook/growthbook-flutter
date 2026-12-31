import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Cache/caching_manager.dart';
import 'package:growthbook_sdk_flutter/src/Utils/browser_url.dart';
import 'package:growthbook_sdk_flutter/src/Utils/crypto.dart';
import 'package:growthbook_sdk_flutter/src/Utils/url_redirects.dart';

import '../Helper/gb_test_helper.dart';
import '../mocks/network_mock.dart';

/// Evaluates URL targeting on the server, as remote evaluation does.
class _RemoteEvalClient extends MockNetworkClient {
  final bodies = <Map<String, dynamic>>[];

  /// Holds responses back until it completes.
  Future<void>? gate;

  @override
  Future<void> consumePostRequest(String baseUrl, Map<String, dynamic> params,
      OnSuccess onSuccess, OnError onError) async {
    bodies.add(params);
    await gate;
    await onSuccess({
      'features': <String, dynamic>{},
      'experiments': [if (params['url'] == _home) _redirect()],
    });
  }
}

/// Serves [payload], or fails while it is `null`.
class _PayloadClient extends MockNetworkClient {
  _PayloadClient(this.payload);
  Map<String, dynamic>? payload;
  int requests = 0;

  @override
  Future<void> consumeGetRequest(
      String url, OnSuccess onSuccess, OnError onError) async {
    requests++;
    if (payload == null) {
      onError(Exception('offline'), StackTrace.current);
      return;
    }
    await onSuccess(jsonDecode(jsonEncode(payload)) as Map<String, dynamic>);
  }

  @override
  Future<void> consumePostRequest(String baseUrl, Map<String, dynamic> params,
          OnSuccess onSuccess, OnError onError) =>
      consumeGetRequest(baseUrl, onSuccess, onError);
}

const _encryptionKey = 'Ns04T5n9+59rl2x3SlNHtQ==';

String _encrypt(Object? json) {
  final iv = Uint8List(16);
  final encrypted = Crypto()
      .encrypt(base64Decode(_encryptionKey), iv, utf8.encode(jsonEncode(json)));
  return '${base64Encode(iv)}.${base64Encode(encrypted)}';
}

const _home = 'https://example.com/home';
const _new = 'https://example.com/new';

/// A redirect from [_home] that puts everyone in its second variation.
Map<String, dynamic> _redirect({
  String key = 'redirect',
  String? to = _new,
  Map<String, dynamic> extra = const {},
}) =>
    {
      'key': key,
      'status': 'running',
      'urlPatterns': [
        {'type': 'simple', 'include': true, 'pattern': _home}
      ],
      'weights': [0, 1],
      'variations': [
        {'urlRedirect': ''},
        {'urlRedirect': to},
      ],
      ...extra,
    };

void main() {
  final tracked = <String>[];

  Future<GrowthBookSDK> start(
    BaseClient client, {
    String? url = _home,
    Map<String, dynamic> attributes = const {'id': '1'},
    String? encryptionKey,
    bool remoteEval = false,
  }) =>
      GBSDKBuilderApp(
        apiKey: 'key',
        hostURL: 'https://example.growthbook.io',
        attributes: attributes,
        client: client,
        encryptionKey: encryptionKey,
        remoteEval: remoteEval,
        growthBookTrackingCallBack: (data) => tracked.add(data.experiment.key),
        url: url,
        ttlSeconds: 0,
      ).initialize();

  Map<String, dynamic> payload(List<Object?>? experiments) => {
        'features': <String, dynamic>{},
        if (experiments != null) 'experiments': experiments,
      };

  Future<String?> redirectFor(List<Map<String, dynamic>> experiments,
          {String? url = _home}) async =>
      (await start(_PayloadClient(payload(experiments)), url: url))
          .getRedirectUrl();

  setUp(tracked.clear);
  tearDown(() => CachingManager().clearCache());

  group('spec', () {
    for (final [name, context, expected]
        in GBTestHelper.getUrlRedirectData().cast<List>()) {
      test(name, () async {
        final results = <GBExperimentResult>[];
        final sdk = await start(
          _PayloadClient(payload(context['experiments'])),
          url: context['url'],
          attributes: context['attributes'],
        );
        sdk.subscribe((_, result) {
          if (result.inExperiment) results.add(result);
        });
        final url = sdk.getRedirectUrl();

        expect([
          for (final result in results)
            {
              'inExperiment': result.inExperiment,
              'urlRedirect': result.value['urlRedirect'],
              'urlWithParams': url ?? '',
            }
        ], expected);
      });
    }
  });

  group('mergeQueryStrings matches the JS SDK', () {
    final json = jsonDecode(
        File('test/resources/merge_query_strings_cases.json')
            .readAsStringSync());
    for (final [name, currentUrl, redirectUrl, expected]
        in (json['cases'] as List).cast<List>()) {
      final current = BrowserUrl.tryParse(currentUrl);
      // An invalid current URL never gets as far as merging
      if (current == null) continue;
      test(name, () {
        expect(UrlRedirects.mergeQueryStrings(current, redirectUrl), expected);
      });
    }
  });

  group('getRedirectUrl', () {
    test('redirects and tracks the exposure once', () async {
      final sdk = await start(_PayloadClient(payload([_redirect()])));
      expect(sdk.getRedirectUrl(), _new);
      expect(sdk.getRedirectUrl(), _new);
      expect(tracked, ['redirect']);
    });

    test('follows setUrl', () async {
      final sdk = await start(_PayloadClient(payload([_redirect()])),
          url: 'https://example.com/about');
      expect(sdk.getRedirectUrl(), isNull);
      sdk.setUrl(_home);
      expect(sdk.getRedirectUrl(), _new);
    });

    test('needs an absolute current URL', () async {
      for (final url in [null, '', '/home', 'https://']) {
        expect(await redirectFor([_redirect()], url: url), isNull);
      }
      expect(tracked, isEmpty);
    });

    test('works between deep links', () async {
      expect(
        await redirectFor([
          _redirect(to: 'myapp://home/new', extra: {
            'urlPatterns': [
              {'type': 'simple', 'pattern': 'myapp://home/offers'}
            ],
          })
        ], url: 'myapp://home/offers'),
        'myapp://home/new',
      );
    });

    test('a variation without a redirect still decides', () async {
      expect(await redirectFor([_redirect(to: ''), _redirect(key: 'second')]),
          isNull);
      expect(tracked, ['redirect']);
    });

    test('moves on when the user is not in an experiment', () async {
      expect(
          await redirectFor([
            _redirect(extra: {
              'condition': {'id': '2'}
            }),
            _redirect(key: 'second', to: 'https://example.com/second'),
          ]),
          'https://example.com/second');
      expect(tracked, ['second']);
    });

    test('does not redirect to a URL the experiment targets', () async {
      expect(await redirectFor([_redirect(to: '$_home?variant=b')]), isNull);
    });

    test('skips an experiment that redirects to a relative URL', () async {
      expect(await redirectFor([_redirect(to: '/new')]), isNull);
      expect(tracked, isEmpty);
    });

    test('never runs experiments that are not redirects', () async {
      expect(
          await redirectFor([
            _redirect(key: 'visual', extra: {
              'variations': [
                {'css': ''},
                {'css': 'a{}'}
              ]
            }),
            _redirect(key: 'untargeted', extra: {'urlPatterns': null}),
            _redirect(key: 'manual', extra: {'manual': true}),
          ]),
          isNull);
      expect(tracked, isEmpty);
    });

    test('skips drafts and stopped experiments', () async {
      for (final status in ['draft', 'stopped']) {
        expect(
            await redirectFor([
              _redirect(extra: {'status': status})
            ]),
            isNull);
      }
      expect(tracked, isEmpty);
    });

    test('sends everyone to the released variation of a stopped experiment',
        () async {
      expect(
          await redirectFor([
            _redirect(extra: {
              'status': 'stopped',
              'force': 1,
              'weights': [1, 0]
            })
          ]),
          _new);
      expect(tracked, isEmpty);
    });

    test('evaluates the given experiments instead of the payload', () async {
      final sdk = await start(_PayloadClient(payload([_redirect()])));
      final given = GBExperiment.fromJson(
          _redirect(key: 'given', to: 'https://example.com/given'));
      expect(sdk.getRedirectUrl(experiments: [given]),
          'https://example.com/given');
      expect(sdk.getRedirectUrl(experiments: []), isNull);
      expect(tracked, ['given']);
    });
  });

  group('payload experiments', () {
    final encrypted = {
      'features': <String, dynamic>{},
      'experiments': [],
      'encryptedFeatures': _encrypt({}),
      'encryptedExperiments': _encrypt([_redirect()]),
    };

    test('are decrypted', () async {
      final sdk =
          await start(_PayloadClient(encrypted), encryptionKey: _encryptionKey);
      expect(sdk.getRedirectUrl(), _new);
    });

    test('are evaluated remotely for the current URL', () async {
      final client = _RemoteEvalClient();
      final sdk = await start(client, remoteEval: true);
      expect(sdk.getRedirectUrl(), _new);

      await sdk.setUrl('https://example.com/about');
      expect(sdk.context.experiments, isEmpty);
      await sdk.setUrl(_home);
      expect(sdk.getRedirectUrl(), _new);
    });

    test('a remote evaluation without a URL leaves it out', () async {
      final client = _RemoteEvalClient();
      await start(client, url: null, remoteEval: true);
      expect(client.bodies.single, isNot(contains('url')));
    });

    test('setUrl during a remote evaluation evaluates the new URL', () async {
      final client = _RemoteEvalClient();
      final sdk = await start(client, url: null, remoteEval: true);

      final gate = Completer<void>();
      client.gate = gate.future;
      final inFlight = sdk.refresh();
      final urlSet = sdk.setUrl(_home);
      gate.complete();
      await Future.wait([inFlight, urlSet]);
      expect(sdk.getRedirectUrl(), _new);
    });

    test('are refreshed in the background once expired', () async {
      final client = _PayloadClient(payload([_redirect()]));
      final sdk = await start(client);

      client.payload = payload(null);
      final before = client.requests;
      expect(sdk.getRedirectUrl(), _new);
      for (var i = 0; i < 100 && sdk.context.experiments.isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(client.requests, before + 1);
      expect(sdk.context.experiments, isEmpty);

      final requests = client.requests;
      expect(sdk.getRedirectUrl(experiments: []), isNull);
      await pumpEventQueue();
      expect(client.requests, requests);
    });

    test('are served from the cache when offline', () async {
      for (final (data, key) in [
        (payload([_redirect()]), null),
        (encrypted, _encryptionKey),
      ]) {
        await start(_PayloadClient(data), encryptionKey: key);
        final sdk = await start(_PayloadClient(null), encryptionKey: key);
        expect(sdk.getRedirectUrl(), _new);
        await CachingManager().clearCache();
      }
    });

    test('are dropped when the payload stops including them', () async {
      final client = _PayloadClient(payload([_redirect()]));
      final sdk = await start(client);
      expect(sdk.getRedirectUrl(), _new);

      client.payload = payload(null);
      await sdk.refresh();
      expect(sdk.getRedirectUrl(), isNull);

      final offline = await start(_PayloadClient(null));
      expect(offline.getRedirectUrl(), isNull);
    });

    test('stay when new ones cannot be decrypted', () async {
      final client = _PayloadClient(encrypted);
      final sdk = await start(client, encryptionKey: _encryptionKey);
      for (final broken in [
        '',
        'broken',
        _encrypt({'not': 'a list'})
      ]) {
        client.payload = {...encrypted, 'encryptedExperiments': broken};
        await sdk.refresh();
        expect(sdk.getRedirectUrl(), _new);
      }
    });

    test('a malformed one is left out, and the features still load', () async {
      final sdk = await start(_PayloadClient({
        'features': {
          'flag': {'defaultValue': true}
        },
        'experiments': [
          null,
          {'variations': 1},
          _redirect()
        ],
      }));
      expect(sdk.isOn('flag'), isTrue);
      expect(sdk.context.experiments, hasLength(1));
      expect(sdk.getRedirectUrl(), _new);
    });
  });
}
