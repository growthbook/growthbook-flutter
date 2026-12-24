import 'package:dio/dio.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';

/// Serves [payload] to feature requests and streams, and [remoteEvalReply] to
/// remote evaluation. Either can be changed between refreshes, and [fail]
/// makes every request fail as a connection error.
class PayloadClient implements BaseClient {
  PayloadClient(this.payload, {this.remoteEvalReply});

  Map<String, dynamic> payload;
  Map<String, dynamic>? remoteEvalReply;
  bool fail = false;

  @override
  Future<void> consumeGetRequest(
      String url, OnSuccess onSuccess, OnError onError) async {
    if (fail) return onError(_error(), StackTrace.current);
    await onSuccess(payload);
  }

  @override
  Future<void> consumePostRequest(String baseUrl, Map<String, dynamic> params,
      OnSuccess onSuccess, OnError onError) async {
    if (fail) return onError(_error(), StackTrace.current);
    await onSuccess(remoteEvalReply ?? payload);
  }

  @override
  Future<void> consumeSseConnections(
      String url, OnSuccess onSuccess, OnError onError) async {
    if (fail) return onError(_error(), StackTrace.current);
    await onSuccess(payload);
  }

  DioException _error() => DioException(
        type: DioExceptionType.connectionError,
        requestOptions: RequestOptions(path: url),
      );

  static const url = 'https://example.growthbook.io/api/features/key';
}
