import 'dart:convert';
import 'dart:developer';

import 'package:dio/dio.dart';
import 'package:growthbook_sdk_flutter/src/Network/lru_etag_cache.dart';
import 'package:growthbook_sdk_flutter/src/Network/sse_event_transformer.dart';

typedef OnSuccess = Future<void> Function(Map<String, dynamic> onSuccess);
typedef OnError = void Function(Object error, StackTrace stackTrace);

abstract class BaseClient {
  const BaseClient();

  Future<void> consumeGetRequest(
    String url,
    OnSuccess onSuccess,
    OnError onError,
  );

  Future<void> consumePostRequest(
    String baseUrl,
    Map<String, dynamic> params,
    OnSuccess onSuccess,
    OnError onError,
  );

  Future<void> consumeSseConnections(
    String url,
    OnSuccess onSuccess,
    OnError onError,
  );
}

class DioClient extends BaseClient {
  /// Creates a client whose features and remote-eval requests give up after
  /// [requestTimeout].
  ///
  /// The limit applies to connecting, to sending the request body, and to
  /// waiting for the response, each on its own. The SSE stream only gets the
  /// connect limit: once open it may legitimately stay silent for a long time.
  /// Pass [Duration.zero] to wait indefinitely; a negative value throws an
  /// [ArgumentError].
  DioClient({this.requestTimeout = defaultRequestTimeout})
      : _dio = Dio(BaseOptions(connectTimeout: _checked(requestTimeout)));

  /// Matches the network round limit of the Kotlin SDK.
  static const Duration defaultRequestTimeout = Duration(seconds: 30);

  final Duration requestTimeout;

  final Dio _dio;

  static Duration _checked(Duration timeout) {
    if (timeout.isNegative) {
      throw ArgumentError.value(
          timeout, 'requestTimeout', 'must not be negative');
    }
    return timeout;
  }

  Dio get client => _dio;
  String? lastKnownId;

  final LruEtagCache _etagCache = LruEtagCache(maxSize: 100);

  final _featuresRegex = RegExp(r'.*/api/features/[^/]+');

  Future<void> listenAndRetry({
    required String url,
    required OnSuccess onSuccess,
    required OnError onError,
  }) async {
    try {
      log('Establishing SSE connection to: $url');
      final resp = await _dio.get(
        url,
        options: Options(responseType: ResponseType.stream),
      );

      final data = resp.data;
      final statusCode = resp.statusCode;

      if (data is ResponseBody) {
        data.stream
            .cast<List<int>>()
            .transform(const Utf8Decoder())
            .transform(const SseEventTransformer())
            .listen(
          (sseModel) async {
            log('SSE event received: ${sseModel.name}');
            if (sseModel.name == "features" && lastKnownId != sseModel.id) {
              final data = sseModel.data;
              if (data == null || data.isEmpty) return;
              try {
                final decoded = jsonDecode(data);
                if (decoded is! Map<String, dynamic>) {
                  onError(
                    FormatException('SSE payload is not a JSON object', data),
                    StackTrace.current,
                  );
                  return;
                }
                lastKnownId = sseModel.id;
                await onSuccess(decoded);
              } catch (e, s) {
                onError(e, s);
              }
            }
          },
          onError: (dynamic e, dynamic s) async {
            onError(e, s);
          },
          onDone: () async {
            log('SSE connection closed with status: $statusCode');
            if (statusCode != null && shouldReconnect(statusCode)) {
              log('Attempting to reconnect SSE...');
              await listenAndRetry(
                url: url,
                onError: onError,
                onSuccess: onSuccess,
              );
            }
          },
        );
      }
    } catch (error) {
      log('SSE connection error: $error');
      onError(error, StackTrace.current);
    }
  }

  bool shouldReconnect(int statusCode) {
    return statusCode >= 200 && statusCode < 300;
  }

  @override
  Future<void> consumeGetRequest(
    String url,
    OnSuccess onSuccess,
    OnError onError,
  ) async {
    try {
      final headers = <String, String>{};

      if (_featuresRegex.hasMatch(url)) {
        final etag = _etagCache.get(url);
        if (etag != null) {
          headers["If-None-Match"] = etag;
        }
        headers["Cache-Control"] = "max-age=3600";
      }

      final response = await _dio.get(
        url,
        options: Options(
          headers: headers,
          receiveTimeout: requestTimeout,
          validateStatus: (status) =>
              status != null &&
              ((status >= 200 && status < 300) || status == 304),
        ),
      );

      final newEtag = response.headers.value("etag");
      if (newEtag != null && _featuresRegex.hasMatch(url)) {
        _etagCache.put(url, newEtag);
      }

      if (response.statusCode == 304) {
        log('304 Not Modified — using cached data');
        return;
      }

      if (response.data is Map<String, dynamic>) {
        await onSuccess(response.data);
      } else if (response.data is String) {
        try {
          await onSuccess(jsonDecode(response.data));
        } catch (e) {
          onError(e, StackTrace.current);
        }
      } else {
        onError(Exception('Unexpected response format'), StackTrace.current);
      }
    } on DioException catch (e, s) {
      log('DioException: $e');
      onError(e, s);
    } catch (e, s) {
      log('Unexpected error: $e');
      onError(e, s);
    }
  }

  @override
  Future<void> consumeSseConnections(
    String url,
    OnSuccess onSuccess,
    OnError onError,
  ) async {
    await listenAndRetry(
      url: url,
      onError: onError,
      onSuccess: onSuccess,
    );
  }

  @override
  Future<void> consumePostRequest(
    String baseUrl,
    Map<String, dynamic> params,
    OnSuccess onSuccess,
    OnError onError,
  ) async {
    try {
      Response response = await _dio.post(
        baseUrl,
        data: params,
        options: Options(
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          sendTimeout: requestTimeout,
          receiveTimeout: requestTimeout,
        ),
      );
      await onSuccess(response.data);
    } catch (e, s) {
      onError(e, s);
    }
  }
}
