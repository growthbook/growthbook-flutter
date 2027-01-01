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
  DioClient({
    @visibleForTesting Future<void> Function(Duration)? waitBeforeSseRetry,
    @visibleForTesting Duration sseStableAfter = const Duration(seconds: 5),
  })  : _dio = Dio(),
        _waitBeforeSseRetry = waitBeforeSseRetry,
        _sseStableAfter = sseStableAfter;

  static const int _initialSseRetryDelayMs = 1000;
  static const int _maxSseRetryDelayMs = 60000;

  final Future<void> Function(Duration)? _waitBeforeSseRetry;

  /// How long a stream must stay open for its end to count as an ordinary
  /// disconnect, which reconnects at once and resets the backoff.
  final Duration _sseStableAfter;
  final Random _retryRandom = Random();

  final Dio _dio;

  Dio get client => _dio;

  /// ID of the last SSE event received by any SDK instance using this client.
  @Deprecated('Not used by the SDK: event IDs are tracked per SDK instance')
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
        scope: SseScope.current ?? SseScope(),
      );

  Future<void> _listenAndRetry({
    required String url,
    required OnSuccess onSuccess,
    required OnError onError,
    required bool retryOnFailure,
    required SseScope scope,
    int initialRetryDelayMs = _initialSseRetryDelayMs,
  }) async {
    var retryDelayMs = initialRetryDelayMs;
    while (!scope.isClosed) {
      final cancelToken = CancelToken();
      final removeRequestCloser = scope.addCloser(cancelToken.cancel);
      try {
        log('Establishing SSE connection to: $url');
        final resp = await _dio.get(
          url,
          options: Options(responseType: ResponseType.stream),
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
          final openFor = Stopwatch()..start();
          var endedByReceiveTimeout = false;
          final subscription = data.stream
              .cast<List<int>>()
              .transform(const Utf8Decoder())
              .transform(const SseEventTransformer())
              .listen(
            (sseModel) async {
              log('SSE event received: ${sseModel.name}');
              final eventId = sseModel.id;
              final hasEventId = eventId != null && eventId.isNotEmpty;
              if (sseModel.name == "features" &&
                  (!hasEventId || scope.lastEventId != eventId)) {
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
                  // A null id means the field was absent, so the last id is kept.
                  // An empty id was sent explicitly and resets it (SSE spec).
                  if (eventId != null) {
                    scope.lastEventId = eventId.isEmpty ? null : eventId;
                    // ignore: deprecated_member_use_from_same_package
                    lastKnownId = scope.lastEventId;
                  }
                  await onSuccess(decoded);
                } catch (e, s) {
                  onError(e, s);
                }
              }
            },
            onError: (dynamic e, dynamic s) async {
              if (e is DioException &&
                  e.type == DioExceptionType.receiveTimeout) {
                endedByReceiveTimeout = true;
              }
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
              if (scope.isClosed) return;
              var nextRetryDelayMs = _initialSseRetryDelayMs;
              // A server that accepts the request and closes the stream right
              // away would otherwise be reconnected to in a tight loop. The
              // app's own receive timeout ends idle streams that are healthy.
              if (!endedByReceiveTimeout && openFor.elapsed < _sseStableAfter) {
                nextRetryDelayMs = await _backOff(
                    'SSE stream closed early', retryDelayMs, scope);
                if (scope.isClosed) return;
              }
              log('Attempting to reconnect SSE...');
              await _listenAndRetry(
                url: url,
                onError: onError,
                onSuccess: onSuccess,
                retryOnFailure: true,
                scope: scope,
                initialRetryDelayMs: nextRetryDelayMs,
              );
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
        retryDelayMs =
            await _backOff('SSE reconnect failed: $error', retryDelayMs, scope);
      }
    }
  }

  /// Waits for [retryDelayMs] plus jitter, or until [scope] is closed. Returns
  /// the delay to use for the next attempt.
  Future<int> _backOff(String reason, int retryDelayMs, SseScope scope) async {
    final jitteredDelay =
        (retryDelayMs * (1 + _retryRandom.nextDouble())).round();
    final delay =
        Duration(milliseconds: min(_maxSseRetryDelayMs, jitteredDelay));
    log('$reason; retrying in ${delay.inMilliseconds}ms');
    await _waitForSseRetry(delay, scope);
    return min(_maxSseRetryDelayMs, retryDelayMs * 2);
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
