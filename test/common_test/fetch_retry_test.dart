import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Cache/caching_manager.dart';
import 'package:growthbook_sdk_flutter/src/Utils/fetch_retry.dart';

import '../mocks/scripted_client.dart';

DioException _transient() => DioException(
      requestOptions: RequestOptions(path: '/api/features/key'),
      type: DioExceptionType.connectionError,
    );

DioException _status(int code) {
  final options = RequestOptions(path: '/api/features/key');
  return DioException(
    requestOptions: options,
    type: DioExceptionType.badResponse,
    response: Response(requestOptions: options, statusCode: code),
  );
}

void main() {
  group('fetchRetryDelay', () {
    Random noJitter() => _FixedRandom(0);

    test('starts at one second and doubles', () {
      expect([
        for (var a = 1; a <= 5; a++)
          fetchRetryDelay(a, random: noJitter()).inSeconds
      ], [
        1,
        2,
        4,
        8,
        16
      ]);
    });

    test('spreads the delay by up to the delay itself', () {
      expect(fetchRetryDelay(3, random: _FixedRandom(0.5)),
          const Duration(seconds: 6));
      expect(fetchRetryDelay(3, random: _FixedRandom(1)),
          const Duration(seconds: 8));
    });

    test('is capped at a minute and does not overflow', () {
      for (final attempt in [7, 31, 64, 1000000]) {
        for (final jitter in [0.0, 1.0]) {
          expect(fetchRetryDelay(attempt, random: _FixedRandom(jitter)),
              maxFetchRetryDelay,
              reason: 'attempt $attempt, jitter $jitter');
        }
      }
    });

    test('jitter does not push a delay past the cap', () {
      // 32 s base, spread to 64 s, which is over the one-minute cap.
      expect(fetchRetryDelay(6, random: _FixedRandom(1)), maxFetchRetryDelay);
    });
  });

  group('isRetryableFetchError', () {
    test('retries failures that may pass', () {
      for (final error in <Object>[
        _transient(),
        for (final type in [
          DioExceptionType.connectionTimeout,
          DioExceptionType.sendTimeout,
          DioExceptionType.receiveTimeout,
        ])
          DioException(requestOptions: RequestOptions(), type: type),
        for (final code in [408, 429, 500, 502, 503, 504]) _status(code),
        DioException(
            requestOptions: RequestOptions(),
            error: const SocketException('reset')),
        const SocketException('reset'),
        TimeoutException('slow'),
      ]) {
        expect(isRetryableFetchError(error), isTrue, reason: '$error');
      }
    });

    test('does not retry failures that answer the same every time', () {
      for (final error in <Object?>[
        for (final code in [400, 401, 403, 404, 501]) _status(code),
        DioException(
            requestOptions: RequestOptions(), type: DioExceptionType.cancel),
        DioException(
            requestOptions: RequestOptions(),
            type: DioExceptionType.badCertificate),
        const FormatException('not json'),
        null,
      ]) {
        expect(isRetryableFetchError(error), isFalse, reason: '$error');
      }
    });
  });

  group('GrowthBookSDK', () {
    final cachingManager = CachingManager();
    late Duration savedDelay;

    setUp(() async {
      savedDelay = fetchRetryInitialDelay;
      fetchRetryInitialDelay = const Duration(milliseconds: 1);
      await cachingManager.clearCache();
    });

    tearDown(() async {
      fetchRetryInitialDelay = savedDelay;
      await cachingManager.clearCache();
    });

    final sdks = <GrowthBookSDK>[];
    tearDown(() async {
      for (final sdk in sdks) {
        await sdk.dispose();
      }
      sdks.clear();
    });

    Future<GrowthBookSDK> build(
      BaseClient client, {
      bool remoteEval = false,
      OnInitializationFailure? onInitializationFailure,
      CacheRefreshHandlerV2? refreshHandler,
    }) async {
      final builder = GBSDKBuilderApp(
        apiKey: 'sdk-retry-test',
        hostURL: 'https://example.growthbook.io',
        attributes: {'id': 'user-1'},
        client: client,
        growthBookTrackingCallBack: (_) {},
        remoteEval: remoteEval,
        onInitializationFailure: onInitializationFailure,
      );
      if (refreshHandler != null) builder.setRefreshHandlerV2(refreshHandler);
      final sdk = await builder.initialize();
      sdks.add(sdk);
      return sdk;
    }

    /// Polls [condition] so the assertions do not depend on timer scheduling.
    Future<void> waitUntil(bool Function() condition) async {
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (!condition() && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    /// Long enough for a whole retry chain at the test delay to play out.
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 300));

    group('retry', () {
      test('recovers after transient failures', () async {
        final client = ScriptedClient([_transient(), _transient(), null]);
        final initFailures = <GBError?>[];
        final refreshes = <bool>[];
        final sdk = await build(
          client,
          onInitializationFailure: initFailures.add,
          refreshHandler: (ok, _) => refreshes.add(ok),
        );

        // initialize() returns after the first attempt and reports it.
        expect(client.requests, 1);
        expect(initFailures, hasLength(1));

        await waitUntil(() => client.requests == 3);
        await settle();

        expect(client.requests, 3);
        expect(sdk.feature('flag').value, 3);
        expect(refreshes.last, isTrue);
      });

      test('recovers remote eval after a transient failure', () async {
        final client = ScriptedClient([_status(503), null]);
        final sdk = await build(client, remoteEval: true);

        await waitUntil(() => client.requests == 2);
        await settle();

        expect(client.requests, 2);
        expect(sdk.feature('flag').value, 2);
      });

      test('stops after five retries', () async {
        final client = ScriptedClient([_transient()]);
        await build(client);

        await waitUntil(() => client.requests == 1 + maxFetchRetries);
        await settle();

        expect(client.requests, 1 + maxFetchRetries);
      });

      test('does not retry a permanent failure', () async {
        final client = ScriptedClient([_status(401)]);
        await build(client);
        await settle();

        expect(client.requests, 1);
      });

      test('stops at a permanent failure partway through', () async {
        final client =
            ScriptedClient([_transient(), _status(404), _transient()]);
        await build(client);
        await settle();

        expect(client.requests, 2);
      });

      test('runs one chain however many rounds fail meanwhile', () async {
        fetchRetryInitialDelay = const Duration(milliseconds: 50);
        final client = ScriptedClient([_transient()]);
        final sdk = await build(client);
        await sdk.refresh();
        await sdk.refresh();

        // Three failed rounds, then one chain of five retries.
        await waitUntil(() => client.requests >= 3 + maxFetchRetries);
        await Future<void>.delayed(const Duration(seconds: 2));

        expect(client.requests, 3 + maxFetchRetries);
      }, timeout: const Timeout(Duration(seconds: 10)));

      test('initialize() does not wait for the backoff', () async {
        fetchRetryInitialDelay = const Duration(seconds: 10);
        final client = ScriptedClient([_transient()]);
        final stopwatch = Stopwatch()..start();
        await build(client);

        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 2)));
        expect(client.requests, 1);
      });

      test('dispose() during an in-flight fetch starts no retries', () async {
        final client = ScriptedClient([null, _transient()]);
        final sdk = await build(client);
        client.gate = Completer<void>();

        final pending = sdk.refresh();
        await sdk.dispose();
        client.gate!.complete();
        await pending;
        await settle();

        expect(client.requests, 2);
      });

      test('a refresh handler that reads a flag does not end the chain',
          () async {
        // The handler runs inside the failing round, and feature() on an
        // expired cache starts a round of its own. The retry decision must
        // come from the failing round, not from whichever ran last.
        final client = ScriptedClient([_transient(), _transient(), null]);
        // Null until initialize() returns: the first failure fires the handler
        // from inside it.
        GrowthBookSDK? sdk;
        final builder = GBSDKBuilderApp(
          apiKey: 'sdk-retry-test',
          hostURL: 'https://example.growthbook.io',
          client: client,
          growthBookTrackingCallBack: (_) {},
        )..setRefreshHandlerV2((_, __) => sdk?.feature('flag'));
        final ready = await builder.initialize();
        sdk = ready;
        sdks.add(ready);

        await waitUntil(() => client.requests == 3);
        await settle();

        expect(client.requests, 3);
        expect(ready.feature('flag').value, 3);
      });

      test('startPolling() takes over from a pending retry', () async {
        fetchRetryInitialDelay = const Duration(milliseconds: 50);
        final client = ScriptedClient([_transient()]);
        final sdk = await GBSDKBuilderApp(
          apiKey: 'sdk-retry-test',
          hostURL: 'https://example.growthbook.io',
          client: client,
          growthBookTrackingCallBack: (_) {},
          pollingInterval: const Duration(hours: 1),
        ).initialize();
        sdks.add(sdk);

        expect(sdk.startPolling(), isTrue);
        await settle();

        expect(client.requests, 1);
      });

      test('dispose() cancels a pending retry', () async {
        fetchRetryInitialDelay = const Duration(milliseconds: 50);
        final client = ScriptedClient([_transient()]);
        final sdk = await build(client);
        await sdk.dispose();
        await settle();

        expect(client.requests, 1);
      });
    });
  });
}

class _FixedRandom implements Random {
  _FixedRandom(this.value);

  final double value;

  @override
  double nextDouble() => value;

  @override
  bool nextBool() => false;

  @override
  int nextInt(int max) => 0;
}
