import 'dart:convert';
import 'dart:developer';
import 'dart:math' show Random, min;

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
  DioClient({Future<void> Function(Duration)? waitBeforeSseRetry})
      : _dio = Dio(),
        _waitBeforeSseRetry = waitBeforeSseRetry ?? Future<void>.delayed;

  final Future<void> Function(Duration) _waitBeforeSseRetry;
  final Random _retryRandom = Random();

  final Dio _dio;

  Dio get client => _dio;
  String? lastKnownId;

  final LruEtagCache _etagCache = LruEtagCache(maxSize: 100);

  final _featuresRegex = RegExp(r'.*/api/features/[^/]+');

  Future<void> listenAndRetry({
    required String url,
    required OnSuccess onSuccess,
    required OnError onError,
  }) =>
      _listenAndRetry(
        url: url,
        onSuccess: onSuccess,
        onError: onError,
        retryOnFailure: false,
      );

  Future<void> _listenAndRetry({
    required String url,
    required OnSuccess onSuccess,
    required OnError onError,
    required bool retryOnFailure,
  }) async {
    var retryDelayMs = 1000;
    while (true) {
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
                await _listenAndRetry(
                  url: url,
                  onError: onError,
                  onSuccess: onSuccess,
                  retryOnFailure: true,
                );
              }
            },
          );
        }
        return;
      } catch (error, stackTrace) {
        if (!retryOnFailure || !_isTransientSseError(error)) {
          log('SSE connection error: $error');
          onError(error, stackTrace);
          return;
        }
        final jitteredDelay =
            (retryDelayMs * (1 + _retryRandom.nextDouble())).round();
        await _waitBeforeSseRetry(
            Duration(milliseconds: min(60000, jitteredDelay)));
        retryDelayMs = min(60000, retryDelayMs * 2);
      }
    }
  }

  bool _isTransientSseError(Object error) {
    if (error is! DioException) return false;
    final status = error.response?.statusCode;
    return error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.sendTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        (status != null && status >= 500 && status < 600);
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
        ),
      );
      await onSuccess(response.data);
    } catch (e, s) {
      onError(e, s);
    }
  }
}
