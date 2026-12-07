import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';

class _StreamingAdapter implements HttpClientAdapter {
  final streams = <StreamController<Uint8List>>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestBodyBytes,
    Future<void>? cancelFuture,
  ) async {
    if (options.responseType == ResponseType.stream) {
      streams.add(StreamController<Uint8List>());
      return ResponseBody(streams.last.stream, 200);
    }
    return ResponseBody.fromString('{"features":{}}', 200, headers: {
      'content-type': ['application/json']
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('dispose closes only the streams of that SDK on a shared client',
      () async {
    final adapter = _StreamingAdapter();
    final client = DioClient();
    client.client.httpClientAdapter = adapter;
    Future<GrowthBookSDK> create() => GBSDKBuilderApp(
          apiKey: 'key',
          hostURL: 'http://test.com/',
          client: client,
          growthBookTrackingCallBack: (_) {},
          backgroundSync: true,
        ).initialize();
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 100));

    final first = await create();
    await first.autoRefresh();
    await settle();
    expect(adapter.streams, hasLength(2));

    await first.dispose();
    await settle();
    expect(adapter.streams.map((s) => s.hasListener), [false, false]);

    final second = await create();
    await settle();
    expect(adapter.streams, hasLength(3));
    expect(adapter.streams.last.hasListener, isTrue);
    await second.dispose();
  });
}
