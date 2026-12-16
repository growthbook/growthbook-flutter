import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Features/streaming_status.dart';
import 'package:logger/logger.dart';

import '../mocks/network_view_model_mock.dart';

/// Answers every stream request by delivering [ssePayload] and then
/// reporting [sseError], each if set, and counts the requests. Plain fetches
/// succeed with an empty payload.
class _StreamClient extends BaseClient {
  _StreamClient({this.sseError, this.ssePayload});

  final Object? sseError;
  final Map<String, dynamic>? ssePayload;
  int sseRequests = 0;

  @override
  Future<void> consumeGetRequest(
          String url, OnSuccess onSuccess, OnError onError) =>
      onSuccess({'features': {}});

  @override
  Future<void> consumePostRequest(String baseUrl, Map<String, dynamic> params,
          OnSuccess onSuccess, OnError onError) =>
      onSuccess({'features': {}});

  @override
  Future<void> consumeSseConnections(
      String url, OnSuccess onSuccess, OnError onError) async {
    sseRequests++;
    final payload = ssePayload;
    if (payload != null) await onSuccess(payload);
    final error = sseError;
    if (error != null) onError(error, StackTrace.current);
  }
}

/// Records how the stream's errors are reported.
class _Delegate extends DataSourceMock {
  int streamingFailures = 0;
  int fetchFailures = 0;

  @override
  void featuresFetchFailed({required GBError? error, required bool isRemote}) {
    fetchFailures++;
    super.featuresFetchFailed(error: error, isRemote: isRemote);
  }

  @override
  void streamingFailed({required GBError? error}) => streamingFailures++;
}

DioException _badResponse(int status) => DioException(
      requestOptions: RequestOptions(path: '/sub/key'),
      response: Response(
        requestOptions: RequestOptions(path: '/sub/key'),
        statusCode: status,
      ),
      type: DioExceptionType.badResponse,
    );

DioException _dioError(DioExceptionType type) => DioException(
      requestOptions: RequestOptions(path: '/sub/key'),
      type: type,
    );

FeatureViewModel _viewModel(
  BaseClient client,
  FeaturesFlowDelegate delegate, {
  String apiKey = 'key',
  String hostURL = 'https://cdn.growthbook.io',
  String encryptionKey = '',
  bool isWeb = false,
}) =>
    FeatureViewModel(
      delegate: delegate,
      encryptionKey: encryptionKey,
      backgroundSync: true,
      isWeb: isWeb,
      source: FeatureDataSource(
        client: client,
        context: GBContext(
          apiKey: apiKey,
          hostURL: hostURL,
          enabled: true,
          qaMode: false,
          forcedVariation: {},
          trackingCallBack: (_) {},
        ),
      ),
    );

/// Clears flutter_test's fake HTTP, which answers every request with 400,
/// for the rest of the test.
void _useRealHttp() {
  final previous = HttpOverrides.current;
  HttpOverrides.global = null;
  addTearDown(() => HttpOverrides.global = previous);
}

void main() {
  late List<String> warnings;
  void record(LogEvent event) {
    if (event.level == Level.warning &&
        '${event.message}'.startsWith('Streaming is enabled')) {
      warnings.add('${event.message}');
    }
  }

  setUp(() {
    warnings = [];
    Logger.addLogListener(record);
  });
  tearDown(() => Logger.removeLogListener(record));

  group('streamingSetupProblem', () {
    String? problem({
      String? apiKey = 'key',
      String? hostUrl = 'https://cdn.growthbook.io',
      bool isWebDioClient = false,
    }) =>
        streamingSetupProblem(
            apiKey: apiKey, hostUrl: hostUrl, isWebDioClient: isWebDioClient);

    test('accepts an http(s) host with a client key', () {
      expect(problem(), isNull);
      expect(problem(hostUrl: 'http://localhost:3100/'), isNull);
    });

    test('rejects the built-in client on the web, which would never deliver',
        () {
      expect(problem(isWebDioClient: true), contains('Flutter web'));
    });

    test('rejects a missing or blank client key', () {
      expect(problem(apiKey: null), 'no client key is set');
      expect(problem(apiKey: ''), 'no client key is set');
      expect(problem(apiKey: '  '), 'no client key is set');
    });

    test('rejects a host that is not an http(s) URL with a host', () {
      for (final host in [
        null,
        '',
        'cdn.growthbook.io',
        'ftp://cdn.growthbook.io',
        'https://',
        // Checked as given: the stream URL is built from it untrimmed.
        ' https://cdn.growthbook.io',
      ]) {
        expect(problem(hostUrl: host), 'the API host is not an http(s) URL',
            reason: '"$host"');
      }
    });
  });

  group('streamingStoppedReason', () {
    test('a 404 points at GrowthBook Proxy and the host path', () {
      expect(
          streamingStoppedReason(_badResponse(404)),
          allOf(contains('404'), contains('GrowthBook Proxy'),
              contains('extra path')));
    });

    test('another status names it', () {
      expect(streamingStoppedReason(_badResponse(503)), contains('HTTP 503'));
    });

    test('a connection that could not be opened says why', () {
      for (final type in [
        DioExceptionType.connectionError,
        DioExceptionType.connectionTimeout,
        DioExceptionType.badCertificate,
      ]) {
        expect(streamingStoppedReason(_dioError(type)),
            contains('could not be opened (${type.name})'));
      }
    });

    test('a receive timeout or a cancellation is not reported', () {
      // Either can happen to a stream that is open: dio puts a receive
      // timeout into a running stream, and a cancel is the SDK closing it.
      expect(streamingStoppedReason(_dioError(DioExceptionType.receiveTimeout)),
          isNull);
      expect(
          streamingStoppedReason(_dioError(DioExceptionType.cancel)), isNull);
    });

    test('a dropped connection or a bad event does not stop the stream', () {
      expect(
          streamingStoppedReason(
              const HttpException('Connection closed while receiving data')),
          isNull);
      expect(streamingStoppedReason(const FormatException('not JSON')), isNull);
    });
  });

  group('connectBackgroundSync', () {
    test('warns about a setup problem without opening the stream', () async {
      final client = _StreamClient();
      final noKey = _viewModel(client, _Delegate(), apiKey: '');
      await noKey.connectBackgroundSync();
      await _viewModel(client, _Delegate(), hostURL: 'cdn.growthbook.io')
          .connectBackgroundSync();

      expect(client.sseRequests, 0);
      expect(warnings, hasLength(2));
      expect(warnings[0], contains('no client key'));
      expect(warnings[1], contains('not an http(s) URL'));
      expect(warnings.first,
          endsWith('refreshed when read after the cache expires instead.'));
      expect(noKey.streamingInactive, isTrue);
    });

    test('on the web, refuses the built-in client but not an app\'s own',
        () async {
      // Never dialled: the check comes before any request.
      final builtIn = _viewModel(DioClient(), _Delegate(), isWeb: true);
      await builtIn.connectBackgroundSync();
      expect(warnings.single, contains('Flutter web'));
      expect(builtIn.streamingInactive, isTrue);

      final own = _StreamClient();
      await _viewModel(own, _Delegate(), isWeb: true).connectBackgroundSync();
      expect(own.sseRequests, 1);
      expect(warnings, hasLength(1));
    });

    test('opens the stream without a warning when the setup is sound',
        () async {
      final client = _StreamClient();
      final viewModel = _viewModel(client, _Delegate());
      await viewModel.connectBackgroundSync();

      expect(client.sseRequests, 1);
      expect(warnings, isEmpty);
      expect(viewModel.streamingInactive, isFalse);
    });

    test('warns once per reason when the stream cannot be opened', () async {
      final delegate = _Delegate();
      final viewModel =
          _viewModel(_StreamClient(sseError: _badResponse(404)), delegate);

      await viewModel.connectBackgroundSync();
      await viewModel.connectBackgroundSync();

      expect(warnings, hasLength(1));
      expect(warnings.single, contains('GrowthBook Proxy'));
      expect(viewModel.streamingInactive, isTrue);
      expect(delegate.streamingFailures, 2,
          reason: 'every failure still reaches the delegate');
      expect(delegate.fetchFailures, 0);
    });

    test('a dropped connection is reported but not warned about', () async {
      final delegate = _Delegate();
      final viewModel = _viewModel(
        _StreamClient(sseError: const HttpException('Connection closed')),
        delegate,
      );
      await viewModel.connectBackgroundSync();

      expect(warnings, isEmpty);
      expect(delegate.streamingFailures, 1);
      expect(viewModel.streamingInactive, isFalse);
    });

    test('a streamed payload that cannot be applied is a stream failure',
        () async {
      final delegate = _Delegate();
      await _viewModel(
        _StreamClient(ssePayload: {
          'encryptedFeatures': '!bad-base64!.!more-bad!',
        }),
        delegate,
        encryptionKey: 'Ns04T5n9+59rl2x3SlNHtQ==',
      ).connectBackgroundSync();

      expect(delegate.streamingFailures, 1);
      expect(delegate.fetchFailures, 0);
      expect(warnings, isEmpty, reason: 'the stream itself is still running');
    });

    test('a delegate that does not override streamingFailed keeps the old path',
        () async {
      final delegate = DataSourceMock();
      await _viewModel(_StreamClient(sseError: _badResponse(404)), delegate)
          .connectBackgroundSync();

      expect(delegate.isError, isTrue);
    });

    test('a refused connection is classified as one that never opened',
        () async {
      _useRealHttp();
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();

      await _viewModel(DioClient(), _Delegate(),
              hostURL: 'http://127.0.0.1:$port')
          .connectBackgroundSync();

      expect(
          warnings.single, contains('could not be opened (connectionError)'));
    });
  });

  group('GrowthBookSDK against a host without streaming', () {
    late HttpServer server;
    var featureFetches = 0;
    var featuresDown = false;

    setUp(() async {
      _useRealHttp();
      featureFetches = 0;
      featuresDown = false;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        if (request.uri.path.startsWith('/api/features/')) {
          featureFetches++;
          if (featuresDown) {
            request.response.statusCode = 503;
            await request.response.close();
            return;
          }
          request.response
            ..headers.contentType = ContentType.json
            ..write(jsonEncode({
              'features': {
                'flag': {'defaultValue': 'served'},
              },
            }));
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));
    });

    Future<GrowthBookSDK> build({
      int ttlSeconds = 60,
      OnInitializationFailure? onInitializationFailure,
      void Function(bool)? refreshHandler,
    }) async {
      final sdk = await GBSDKBuilderApp(
        apiKey: 'key',
        hostURL: 'http://127.0.0.1:${server.port}',
        growthBookTrackingCallBack: (_) {},
        backgroundSync: true,
        ttlSeconds: ttlSeconds,
        onInitializationFailure: onInitializationFailure,
        refreshHandler: refreshHandler,
      ).initialize();
      addTearDown(sdk.dispose);
      // The stream request races the first fetch; let both finish.
      for (var i = 0;
          i < 50 && (warnings.isEmpty || featureFetches == 0);
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      return sdk;
    }

    test(
        'warns, reports to the refresh handler, and is not an initialization '
        'failure', () async {
      final initFailures = <GBError?>[];
      final refreshes = <bool>[];
      final sdk = await build(
        onInitializationFailure: initFailures.add,
        refreshHandler: refreshes.add,
      );

      expect(warnings.single, contains('answered 404'));
      expect(refreshes, contains(false));
      expect(initFailures, isEmpty);
      expect(sdk.feature('flag').value, 'served');
    });

    test('falls back to refreshing features on read once the cache expires',
        () async {
      final sdk = await build(ttlSeconds: 0);
      expect(warnings, hasLength(1));
      final before = featureFetches;

      sdk.feature('flag');
      for (var i = 0; i < 50 && featureFetches == before; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(featureFetches, greaterThan(before),
          reason: 'with streaming inactive, an expired cache is refreshed');
    });

    test('a failed refresh is not retried on every read', () async {
      featuresDown = true;
      final initFailures = <GBError?>[];
      final sdk = await build(onInitializationFailure: initFailures.add);
      for (var i = 0; i < 50 && initFailures.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(initFailures, hasLength(1));
      final before = featureFetches;

      for (var i = 0; i < 5; i++) {
        sdk.feature('flag');
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }

      expect(featureFetches, before,
          reason: 'a failed fetch waits ttlSeconds before a read retries it');
      expect(initFailures, hasLength(1));
    });
  });
}
