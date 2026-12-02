import 'dart:async';
import 'dart:io' show HttpException, SocketException;
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

/// Retries after a failed fetch before the SDK gives up until the next
/// refresh, poll or TTL expiry.
const int maxFetchRetries = 5;

/// Longest wait between two retries.
const Duration maxFetchRetryDelay = Duration(seconds: 60);

/// Base wait before the first retry. Doubles per attempt: 1, 2, 4, 8, 16 s,
/// before jitter.
///
/// Mutable only so tests can run a whole retry chain in milliseconds.
@visibleForTesting
Duration fetchRetryInitialDelay = const Duration(seconds: 1);

/// Delay before retry number [attempt], counting from 1.
///
/// The base delay doubles per attempt and is then spread by up to 100%, so
/// devices that failed together, such as during a deployment, do not retry
/// in lockstep. The result never exceeds [maxFetchRetryDelay].
Duration fetchRetryDelay(int attempt, {Random? random}) {
  // Beyond 2^30 the doubling is pointless: the cap has taken over long before,
  // and shifting further would overflow on the web's 32-bit ints.
  final exponent = min(max(attempt - 1, 0), 30);
  final initial = fetchRetryInitialDelay;
  final base =
      initial.inMicroseconds > (maxFetchRetryDelay.inMicroseconds >> exponent)
          ? maxFetchRetryDelay
          : initial * (1 << exponent);
  final jittered = base * (1 + (random ?? Random()).nextDouble());
  return jittered > maxFetchRetryDelay ? maxFetchRetryDelay : jittered;
}

/// Whether repeating a failed fetch has any chance of succeeding.
///
/// A wrong client key or a removed project answers the same way every time, so
/// retrying it only delays the failure and adds load. Timeouts, dropped
/// connections, throttling and server-side hiccups are what the retries exist
/// for. Mirrors `isRetryable` in the Swift SDK.
bool isRetryableFetchError(Object? error) {
  if (error is DioException) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.connectionError:
        return true;
      case DioExceptionType.badResponse:
        // 408 and 429 explicitly invite a later attempt, and these 5xx mean
        // "not now". Any other status is a configuration problem.
        return const {408, 429, 500, 502, 503, 504}
            .contains(error.response?.statusCode);
      case DioExceptionType.cancel:
      case DioExceptionType.badCertificate:
        return false;
      case DioExceptionType.unknown:
        // Dio files socket errors from the platform here.
        return error.error == null || isRetryableFetchError(error.error);
    }
  }
  // Transport failures from a custom BaseClient that does not use Dio.
  return error is SocketException ||
      error is HttpException ||
      error is TimeoutException;
}
