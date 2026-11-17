import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';

/// Drives [GBSDKBuilderApp.initialize] against a real socket that accepts the
/// connection and never answers — the case the transport used to wait on
/// forever.
void main() {
  late ServerSocket blackHole;
  final held = <Socket>[];

  setUp(() async {
    // flutter_test replaces HttpClient with one that answers 400 at once,
    // which would never reach the socket.
    HttpOverrides.global = null;
    blackHole = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    blackHole.listen(held.add);
  });

  tearDown(() async {
    for (final socket in held) {
      socket.destroy();
    }
    held.clear();
    await blackHole.close();
  });

  Future<(Duration, GBError?)> initialize({required bool remoteEval}) async {
    GBError? failure;
    final stopwatch = Stopwatch()..start();
    await GBSDKBuilderApp(
      apiKey: 'sdk-timeout-test',
      hostURL: 'http://127.0.0.1:${blackHole.port}/',
      growthBookTrackingCallBack: (_) {},
      remoteEval: remoteEval,
      requestTimeout: const Duration(milliseconds: 300),
      onInitializationFailure: (error) => failure = error,
    ).initialize().timeout(const Duration(seconds: 10));
    return (stopwatch.elapsed, failure);
  }

  for (final remoteEval in [false, true]) {
    final label = remoteEval ? 'remote eval' : 'features';
    test('$label: initialize() fails fast instead of hanging', () async {
      final (elapsed, failure) = await initialize(remoteEval: remoteEval);

      expect(held, isNotEmpty, reason: 'the request must reach the socket');
      expect(elapsed, lessThan(const Duration(seconds: 5)));
      expect(
        failure?.error,
        isA<DioException>()
            .having((e) => e.type, 'type', DioExceptionType.receiveTimeout),
      );
    });
  }
}
