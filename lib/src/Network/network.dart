import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io' show HandshakeException, HttpException, SocketException;
import 'dart:math' show Random, min;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:growthbook_sdk_flutter/src/Network/lru_etag_cache.dart';
import 'package:growthbook_sdk_flutter/src/Network/sse_event_transformer.dart';
import 'package:growthbook_sdk_flutter/src/Network/sse_scope.dart';

typedef OnSuccess = Future<void> Function(Map<String, dynamic> onSuccess);
typedef OnError = void Function(Object error, StackTrace stackTrace);

abstract class BaseClient {
  const BaseClient();

  /// [headers] carries the caller-configured request headers
  /// (`apiHostRequestHeaders` / `streamingHostRequestHeaders`). They are added
  /// to the request, never in place of the headers the SDK manages itself.
  Future<void> consumeGetRequest(
    String url,
    OnSuccess onSuccess,
    OnError onError, {
    Map<String, String>? headers,
  });

  Future<void> consumePostRequest(
    String baseUrl,
    Map<String, dynamic> params,
    OnSuccess onSuccess,
    OnError onError, {
    Map<String, String>? headers,
  });

  Future<void> consumeSseConnections(
    String url,
    OnSuccess onSuccess,
    OnError onError, {
    Map<String, String>? headers,
  });
}

class DioClient extends BaseClient {
  DioClient({
    @visibleForTesting Future<void> Function(Duration)? waitBeforeSseRetry,
  })  : _dio = Dio(),
        _waitBeforeSseRetry = waitBeforeSseRetry;

  final Future<void> Function(Duration)? _waitBeforeSseRetry;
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
    Map<String, String>? headers,
  }) =>
      _listenAndRetry(
        url: url,
        onSuccess: onSuccess,
        onError: onError,
        retryOnFailure: false,
        scope: SseScope.current ?? SseScope(),
        headers: headers,
      );

  Future<void> _listenAndRetry({
    required String url,
    required OnSuccess onSuccess,
    required OnError onError,
    required bool retryOnFailure,
    required SseScope scope,
    Map<String, String>? headers,
  }) async {
    var retryDelayMs = 1000;
    while (!scope.isClosed) {
      final cancelToken = CancelToken();
      final removeRequestCloser = scope.addCloser(cancelToken.cancel);
      try {
        log('Establishing SSE connection to: $url');
        final resp = await _dio.get(
          url,
          options: Options(
            responseType: ResponseType.stream,
            headers: headers == null ? null : Map<String, String>.from(headers),
          ),
          cancelToken: cancelToken,
        );

        final data = resp.data;

        if (scope.isClosed) {
          if (data is ResponseBody) {
            unawaited(data.stream.listen(null).cancel());
          }
          return;
        }

        if (data is ResponseBody) {
          void Function()? removeStreamCloser;
          // The request is done with; only the stream needs closing from here.
          removeRequestCloser();
          final subscription = data.stream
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
                  if (scope.isClosed) return;
                  lastKnownId = sseModel.id;
                  await onSuccess(decoded);
                } catch (e, s) {
                  onError(e, s);
                }
              }
            },
            onError: (dynamic e, dynamic s) async {
              // A dropped connection is followed by a reconnect, which reports
              // through [onError] only if it gives up.
              if (_isTransientSseError(e)) {
                log('SSE stream error: $e');
                return;
              }
              onError(e, s);
            },
            onDone: () async {
              log('SSE connection closed');
              removeStreamCloser?.call();
              if (!scope.isClosed) {
                log('Attempting to reconnect SSE...');
                await _listenAndRetry(
                  url: url,
                  onError: onError,
                  onSuccess: onSuccess,
                  retryOnFailure: true,
                  scope: scope,
                  headers: headers,
                );
              }
            },
          );
          removeStreamCloser = scope.addCloser(() {
            // Stops event delivery. The `async*` transformers only unwind once
            // the source emits, and then report the cancellation here.
            subscription.cancel().ignore();
            // Closes the HTTP response, which cancelling alone does not.
            cancelToken.cancel();
          });
        }
        return;
      } catch (error, stackTrace) {
        removeRequestCloser();
        if (scope.isClosed) return;
        if (!retryOnFailure || !_isTransientSseError(error)) {
          log('SSE connection error: $error');
          onError(error, stackTrace);
          return;
        }
        final jitteredDelay =
            (retryDelayMs * (1 + _retryRandom.nextDouble())).round();
        final delay = Duration(milliseconds: min(60000, jitteredDelay));
        log('SSE reconnect failed: $error; '
            'retrying in ${delay.inMilliseconds}ms');
        await _waitForSseRetry(delay, scope);
        retryDelayMs = min(60000, retryDelayMs * 2);
      }
    }
  }

  /// Waits for [delay], or until [scope] is closed. Closing also cancels the
  /// timer, so a disposed SDK leaves none pending.
  Future<void> _waitForSseRetry(Duration delay, SseScope scope) async {
    final done = Completer<void>();
    Timer? timer;
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    final removeCloser = scope.addCloser(finish);

    final wait = _waitBeforeSseRetry;
    if (wait == null) {
      timer = Timer(delay, finish);
    } else {
      unawaited(wait(delay).whenComplete(finish));
    }
    await done.future;
    timer?.cancel();
    removeCloser();
  }

  bool _isTransientSseError(Object error) {
    if (error is SocketException || error is HttpException) return true;
    if (error is! DioException) return false;
    final cause = error.error;
    final status = error.response?.statusCode;
    return error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.sendTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        (error.type == DioExceptionType.unknown &&
            (cause is SocketException ||
                cause is HttpException ||
                // An interrupted handshake, not a rejected certificate.
                (cause is HandshakeException &&
                    !'$cause'.contains('CERTIFICATE_VERIFY_FAILED')))) ||
        status == 408 ||
        status == 429 ||
        (status != null && status >= 500 && status < 600);
  }

  bool shouldReconnect(int statusCode) {
    return statusCode >= 200 && statusCode < 300;
  }

  @override
  Future<void> consumeGetRequest(
    String url,
    OnSuccess onSuccess,
    OnError onError, {
    Map<String, String>? headers,
  }) async {
    try {
      // Caller headers first, so the SDK-managed ones below always win. Names
      // the SDK manages are rejected at configuration time anyway; this keeps
      // the guarantee even for a client constructed some other way.
      final requestHeaders = <String, String>{...?headers};

      if (_featuresRegex.hasMatch(url)) {
        final etag = _etagCache.get(url);
        if (etag != null) {
          requestHeaders["If-None-Match"] = etag;
        }
        requestHeaders["Cache-Control"] = "max-age=3600";
      }

      final response = await _dio.get(
        url,
        options: Options(
          headers: requestHeaders,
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
    OnError onError, {
    Map<String, String>? headers,
  }) async {
    await listenAndRetry(
      url: url,
      onError: onError,
      onSuccess: onSuccess,
      headers: headers,
    );
  }

  @override
  Future<void> consumePostRequest(
    String baseUrl,
    Map<String, dynamic> params,
    OnSuccess onSuccess,
    OnError onError, {
    Map<String, String>? headers,
  }) async {
    try {
      Response response = await _dio.post(
        baseUrl,
        data: params,
        options: Options(
          headers: {
            // Caller headers first: the content negotiation below describes the
            // body this method sends and must not be replaced.
            ...?headers,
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
