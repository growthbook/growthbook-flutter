import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Network/sse_scope.dart';

/// Drives the SDK against real sockets that misbehave in the ways the
/// transport used to wait on forever: a host that accepts and never answers,
/// and one that answers but keeps the body trickling.
void main() {
  late ServerSocket server;
  final held = <Socket>[];
  final drips = <Timer>[];

  /// Accepts connections and never writes a byte.
  void blackHole(Socket socket) => held.add(socket);

  /// Sends a 200 with a long body, one byte every 100 ms — each byte resets
  /// a per-chunk receive timeout, so only a total deadline stops it.
  void trickle(Socket socket) {
    held.add(socket);
    socket.write('HTTP/1.1 200 OK\r\n'
        'Content-Type: application/json\r\n'
        'Content-Length: 100000\r\n\r\n');
    drips.add(Timer.periodic(
        const Duration(milliseconds: 100), (_) => socket.write(' ')));
  }

  Future<void> serve(void Function(Socket) onConnection) async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(onConnection);
  }

  setUp(() {
    // flutter_test replaces HttpClient with one that answers 400 at once,
    // which would never reach the socket.
    HttpOverrides.global = null;
  });

  tearDown(() async {
    for (final drip in drips) {
      drip.cancel();
    }
    drips.clear();
    for (final socket in held) {
      socket.destroy();
    }
    held.clear();
    await server.close();
  });

  Future<(Duration, GBError?)> initialize({required bool remoteEval}) async {
    GBError? failure;
    final stopwatch = Stopwatch()..start();
    await GBSDKBuilderApp(
      apiKey: 'sdk-timeout-test',
      hostURL: 'http://127.0.0.1:${server.port}/',
      growthBookTrackingCallBack: (_) {},
      remoteEval: remoteEval,
      requestTimeout: const Duration(milliseconds: 300),
      onInitializationFailure: (error) => failure = error,
    ).initialize().timeout(const Duration(seconds: 10));
    return (stopwatch.elapsed, failure);
  }

  final isReceiveTimeout = isA<DioException>()
      .having((e) => e.type, 'type', DioExceptionType.receiveTimeout);

  for (final (name, behaviour) in [
    ('silent host', blackHole),
    ('trickling host', trickle),
  ]) {
    for (final remoteEval in [false, true]) {
      final label = remoteEval ? 'remote eval' : 'features';
      test('$name, $label: initialize() fails fast instead of hanging',
          () async {
        await serve(behaviour);
        final (elapsed, failure) = await initialize(remoteEval: remoteEval);

        expect(held, isNotEmpty, reason: 'the request must reach the socket');
        expect(elapsed, lessThan(const Duration(seconds: 5)));
        expect(failure?.error, isReceiveTimeout);
      });
    }
  }

  test('SSE: a host that never sends headers fails instead of hanging',
      () async {
    await serve(blackHole);
    final failed = Completer<Object>();
    final stopwatch = Stopwatch()..start();

    await DioClient(requestTimeout: const Duration(milliseconds: 300))
        .consumeSseConnections(
          'http://127.0.0.1:${server.port}/sub/sdk-timeout-test',
          (_) async {},
          (error, _) => failed.complete(error),
        )
        .timeout(const Duration(seconds: 10));

    expect(held, isNotEmpty, reason: 'the request must reach the socket');
    expect(await failed.future, isReceiveTimeout);
    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  void sendSseHeaders(Socket socket) {
    held.add(socket);
    socket.write('HTTP/1.1 200 OK\r\n'
        'Content-Type: text/event-stream\r\n'
        'Connection: close\r\n\r\n');
  }

  void sendFeatures(Socket socket) =>
      socket.write('id: 1\nevent: features\ndata: {"features":{}}\n\n');

  test('SSE: an open stream may stay silent longer than the timeout', () async {
    await serve((socket) {
      sendSseHeaders(socket);
      drips.add(
          Timer(const Duration(milliseconds: 900), () => sendFeatures(socket)));
    });
    final received = Completer<void>();
    final errors = <Object>[];
    final scope = SseScope();

    await scope.run(() =>
        DioClient(requestTimeout: const Duration(milliseconds: 300))
            .consumeSseConnections(
          'http://127.0.0.1:${server.port}/sub/sdk-timeout-test',
          (_) async => received.complete(),
          (error, _) => errors.add(error),
        ));
    await received.future.timeout(const Duration(seconds: 5));
    scope.close();

    expect(held, hasLength(1), reason: 'the first stream must survive');
    expect(errors, isEmpty);
  });

  test('SSE: a reconnect that times out is retried', () async {
    var connections = 0;
    await serve((socket) {
      switch (++connections) {
        case 1:
          sendSseHeaders(socket);
          socket.close();
        case 2:
          blackHole(socket);
        default:
          sendSseHeaders(socket);
          sendFeatures(socket);
      }
    });
    final received = Completer<void>();
    final errors = <Object>[];
    final scope = SseScope();

    await scope.run(() => DioClient(
          requestTimeout: const Duration(milliseconds: 300),
          waitBeforeSseRetry: (_) async {},
        ).consumeSseConnections(
          'http://127.0.0.1:${server.port}/sub/sdk-timeout-test',
          (_) async => received.complete(),
          (error, _) => errors.add(error),
        ));
    await received.future.timeout(const Duration(seconds: 5));
    scope.close();

    expect(connections, 3);
    expect(errors, isEmpty);
  });

  test('SSE: closing the scope while waiting for headers reports nothing',
      () async {
    await serve(blackHole);
    final errors = <Object>[];
    final scope = SseScope();
    final stopwatch = Stopwatch()..start();
    Timer(const Duration(milliseconds: 100), scope.close);

    await scope.run(() => DioClient(requestTimeout: const Duration(seconds: 5))
            .consumeSseConnections(
          'http://127.0.0.1:${server.port}/sub/sdk-timeout-test',
          (_) async {},
          (error, _) => errors.add(error),
        ));

    expect(stopwatch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(errors, isEmpty);
  });

  test('rejects requestTimeout together with a custom client', () {
    expect(
      GBSDKBuilderApp(
        apiKey: 'sdk-timeout-test',
        hostURL: 'http://127.0.0.1/',
        growthBookTrackingCallBack: (_) {},
        client: DioClient(),
        requestTimeout: const Duration(seconds: 3),
      ).initialize(),
      throwsArgumentError,
    );
  });
}
