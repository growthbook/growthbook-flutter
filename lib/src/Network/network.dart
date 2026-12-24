import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io' show HandshakeException, HttpException, SocketException;
import 'dart:math' show Random, min;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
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
  /// Creates a client whose features and remote-eval requests give up after
  /// [requestTimeout].
  ///
  /// The limit is a total budget for each features GET and remote-eval POST:
  /// connecting, sending and receiving the whole body must fit in it, so a
  /// server that keeps trickling bytes is cut off as well as a silent one. On
  /// expiry the request is cancelled and fails with a
  /// [DioExceptionType.receiveTimeout].
  ///
  /// The SSE stream is bounded only until its response headers arrive: once
  /// open it may legitimately stay silent for a long time. On the web the
  /// stream gets no limit at all, because the browser adapter only completes
  /// the request when the connection closes.
  ///
  /// Pass [Duration.zero] to wait indefinitely; a negative value throws an
  /// [ArgumentError].
  DioClient({
    this.requestTimeout = defaultRequestTimeout,
    @visibleForTesting bool isWeb = kIsWeb,
    @visibleForTesting Future<void> Function(Duration)? waitBeforeSseRetry,
  })  : _isWeb = isWeb,
        _waitBeforeSseRetry = waitBeforeSseRetry,
        _dio = Dio(BaseOptions(
          // On the web the adapter folds connectTimeout into xhr.timeout,
          // which caps the whole XHR and would abort the SSE stream.
          connectTimeout: isWeb ? null : _checked(requestTimeout),
        )) {
    if (isWeb) _checked(requestTimeout);
  }

  /// Matches the network round limit of the Kotlin SDK.
  static const Duration defaultRequestTimeout = Duration(seconds: 30);

  final Duration requestTimeout;

  final bool _isWeb;

  final Future<void> Function(Duration)? _waitBeforeSseRetry;
  final Random _retryRandom = Random();

  final Dio _dio;

  static Duration _checked(Duration timeout) {
    if (timeout.isNegative) {
      throw ArgumentError.value(
          timeout, 'requestTimeout', 'must not be negative');
    }
    return timeout;
  }

  /// Runs [send] with a [CancelToken] that fires after [requestTimeout], and
  /// reports the expiry as a receive timeout rather than a cancellation.
  ///
  /// Pass [cancelToken] when something else has to cancel the request too; that
  /// cancellation is reported as is.
  Future<Response<T>> _withDeadline<T>(
    Future<Response<T>> Function(CancelToken cancelToken) send, {
    CancelToken? cancelToken,
  }) async {
    final token = cancelToken ?? CancelToken();
    if (requestTimeout == Duration.zero) return send(token);
    var expired = false;
    final deadline = Timer(requestTimeout, () {
      if (token.isCancelled) return;
      expired = true;
      token.cancel();
    });
    try {
      return await send(token);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel && expired) {
        throw DioException.receiveTimeout(
          timeout: requestTimeout,
          requestOptions: e.requestOptions,
        );
      }
      rethrow;
    } finally {
      deadline.cancel();
    }
  }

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
        scope: SseScope.current ?? SseScope(),
      );

  Future<void> _listenAndRetry({
    required String url,
    required OnSuccess onSuccess,
    required OnError onError,
    required bool retryOnFailure,
    required SseScope scope,
  }) async {
    var retryDelayMs = 1000;
    while (!scope.isClosed) {
      final cancelToken = CancelToken();
      final removeRequestCloser = scope.addCloser(cancelToken.cancel);
      try {
        log('Establishing SSE connection to: $url');
        Future<Response<dynamic>> send(CancelToken cancelToken) => _dio.get(
              url,
              options: Options(responseType: ResponseType.stream),
              cancelToken: cancelToken,
            );
        // The future completes when the headers arrive, so the deadline bounds
        // only the wait for them. On the web it would complete at close instead.
        final resp = _isWeb
            ? await send(cancelToken)
            : await _withDeadline(send, cancelToken: cancelToken);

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

      final response = await _withDeadline((cancelToken) => _dio.get(
            url,
            cancelToken: cancelToken,
            options: Options(
              headers: headers,
              receiveTimeout: requestTimeout,
              validateStatus: (status) =>
                  status != null &&
                  ((status >= 200 && status < 300) || status == 304),
            ),
          ));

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
      Response response = await _withDeadline((cancelToken) => _dio.post(
            baseUrl,
            data: params,
            cancelToken: cancelToken,
            options: Options(
              headers: {
                'Content-Type': 'application/json',
                'Accept': 'application/json',
              },
              sendTimeout: requestTimeout,
              receiveTimeout: requestTimeout,
            ),
          ));
      await onSuccess(response.data);
    } catch (e, s) {
      onError(e, s);
    }
  }
}
