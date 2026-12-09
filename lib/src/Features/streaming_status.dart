import 'package:dio/dio.dart';

/// Why `backgroundSync` cannot start a stream with this configuration, or
/// null when it can.
///
/// Checked before connecting, since each of these would otherwise fail in a
/// way that looks like a network problem, or, on the web, not fail at all.
/// The host is not quoted: the reason is logged, and a mistyped host can
/// carry the client key.
///
/// [isWebDioClient] is whether the stream would go through the built-in
/// `DioClient` on the web. An app's own client may well stream there.
String? streamingSetupProblem({
  required String? apiKey,
  required String? hostUrl,
  required bool isWebDioClient,
}) {
  if (isWebDioClient) {
    // dio_web_adapter hands the body over in one piece on `xhr.onLoad`, and
    // an event stream never ends, so no event would ever arrive.
    return 'server-sent events are not supported by the built-in client on '
        'Flutter web, which delivers a response only once it has ended';
  }
  if (apiKey == null || apiKey.trim().isEmpty) {
    return 'no client key is set';
  }
  // Not trimmed: the stream URL is built from the host exactly as given.
  final uri = Uri.tryParse(hostUrl ?? '');
  if (uri == null ||
      !(uri.isScheme('http') || uri.isScheme('https')) ||
      uri.host.isEmpty) {
    return 'the API host is not an http(s) URL';
  }
  return null;
}

/// Why the stream has stopped for good after [error], or null when [error]
/// does not end it.
///
/// Only a failure to open the stream ends it: that request is not retried.
/// Those are the [DioException] types in [_neverOpened] and a bad response.
/// A connection that drops mid-stream arrives as an `HttpException` and is
/// reconnected, and a malformed event leaves the stream running. A receive
/// timeout can fire on a stream that is already open and then reconnects,
/// and a cancellation is the SDK closing the stream itself, so neither is
/// reported either: a missed warning costs less than a false one.
String? streamingStoppedReason(Object error) {
  if (error is! DioException) return null;
  final type = error.type;
  if (type == DioExceptionType.badResponse) {
    final status = error.response?.statusCode;
    if (status == 404) {
      return 'the streaming endpoint answered 404. A host without a '
          'streaming endpoint answers that way: the GrowthBook API itself '
          'has none, so a self-hosted instance needs GrowthBook Proxy. '
          'Also check that the host URL has no extra path';
    }
    return 'the streaming endpoint answered HTTP $status, and the request '
        'is not retried';
  }
  if (_neverOpened.contains(type)) {
    return 'the stream could not be opened (${type.name}), and the request '
        'is not retried';
  }
  return null;
}

/// Listed rather than matched with an exhaustive `switch`: the package
/// allows any dio 5.x, and newer releases add types (5.10 added
/// `transformTimeout`), which would then fail to compile. A type not listed
/// here is not reported, in line with preferring a missed warning.
const _neverOpened = {
  DioExceptionType.connectionError,
  DioExceptionType.connectionTimeout,
  DioExceptionType.badCertificate,
};
