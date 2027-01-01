import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException, HttpException, SocketException;
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/src/Network/network.dart';
import 'package:growthbook_sdk_flutter/src/Network/sse_scope.dart';

// ---------------------------------------------------------------------------
// Minimal mock HttpClientAdapter
// ---------------------------------------------------------------------------
typedef _AdapterHandler = Future<ResponseBody> Function(RequestOptions options);

class _MockAdapter implements HttpClientAdapter {
  _MockAdapter(this._handler);
  final _AdapterHandler _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestBodyBytes,
    Future<void>? cancelFuture,
  ) =>
      _handler(options);

  @override
  void close({bool force = false}) {}
}

// Stateful mock that succeeds once then throws to break SSE reconnect loop.
class _OnceThenErrorAdapter implements HttpClientAdapter {
  int _calls = 0;
  final ResponseBody firstResponse;

  _OnceThenErrorAdapter(this.firstResponse);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestBodyBytes,
    Future<void>? cancelFuture,
  ) async {
    _calls++;
    if (_calls == 1) return firstResponse;
    throw DioException(
      requestOptions: options,
      type: DioExceptionType.cancel,
      message: 'reconnect cancelled by test',
    );
  }

  @override
  void close({bool force = false}) {}
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------
DioClient _clientWith(_AdapterHandler handler) {
  final c = DioClient();
  c.client.httpClientAdapter = _MockAdapter(handler);
  return c;
}

void main() {
  group('DioClient', () {
    // -----------------------------------------------------------------------
    // Pure-logic / trivial
    // -----------------------------------------------------------------------
    group('shouldReconnect', () {
      test('returns true for 2xx status codes', () {
        final c = DioClient();
        expect(c.shouldReconnect(200), isTrue);
        expect(c.shouldReconnect(201), isTrue);
        expect(c.shouldReconnect(299), isTrue);
      });

      test('returns false for status codes outside 2xx', () {
        final c = DioClient();
        expect(c.shouldReconnect(300), isFalse);
        expect(c.shouldReconnect(400), isFalse);
        expect(c.shouldReconnect(500), isFalse);
        expect(c.shouldReconnect(199), isFalse);
      });
    });

    test('client getter returns the Dio instance', () {
      final c = DioClient();
      expect(c.client, isA<Dio>());
    });

    // -----------------------------------------------------------------------
    // consumeGetRequest
    // -----------------------------------------------------------------------
    group('consumeGetRequest', () {
      test('calls onSuccess with decoded map on 200 JSON response', () async {
        final c = _clientWith((_) async => ResponseBody.fromString(
                '{"status":200,"features":{}}', 200,
                headers: {
                  'content-type': ['application/json']
                }));

        Map<String, dynamic>? received;
        await c.consumeGetRequest(
          'http://test.com/data',
          (data) async {
            received = data;
          },
          (e, s) => fail('onError should not be called: $e'),
        );

        expect(received, isNotNull);
        expect(received!['status'], 200);
      });

      test('calls onSuccess when response.data is a plain JSON string',
          () async {
        final c = DioClient();
        c.client.options.responseType = ResponseType.plain;
        c.client.httpClientAdapter = _MockAdapter(
            (_) async => ResponseBody.fromString('{"key":"value"}', 200));

        Map<String, dynamic>? received;
        await c.consumeGetRequest(
          'http://test.com/data',
          (data) async {
            received = data;
          },
          (e, s) => fail('onError should not be called: $e'),
        );

        expect(received, isNotNull);
        expect(received!['key'], 'value');
      });

      test('calls onError when string response is not valid JSON', () async {
        final c = DioClient();
        c.client.options.responseType = ResponseType.plain;
        c.client.httpClientAdapter =
            _MockAdapter((_) async => ResponseBody.fromString('not json', 200));

        Object? capturedError;
        await c.consumeGetRequest(
          'http://test.com/data',
          (data) => fail('onSuccess should not be called'),
          (e, s) => capturedError = e,
        );

        expect(capturedError, isNotNull);
      });

      test('calls onError when response format is unexpected', () async {
        // A JSON array is neither Map nor String → unexpected format
        final c = _clientWith(
            (_) async => ResponseBody.fromString('[1,2,3]', 200, headers: {
                  'content-type': ['application/json']
                }));

        Object? capturedError;
        await c.consumeGetRequest(
          'http://test.com/data',
          (data) => fail('onSuccess should not be called'),
          (e, s) => capturedError = e,
        );

        expect(capturedError, isNotNull);
      });

      test('returns without calling callbacks on 304 Not Modified', () async {
        final c = DioClient();
        c.client.httpClientAdapter =
            _MockAdapter((_) async => ResponseBody.fromString('', 304));
        c.client.options.validateStatus =
            (s) => s != null && (s >= 200 && s < 300 || s == 304);

        bool successCalled = false;
        bool errorCalled = false;

        await c.consumeGetRequest(
          'http://test.com/data',
          (_) async {
            successCalled = true;
          },
          (e, s) => errorCalled = true,
        );

        expect(successCalled, isFalse);
        expect(errorCalled, isFalse);
      });

      test('stores etag from features URL response', () async {
        const featuresUrl = 'http://test.com/api/features/mykey';

        final c = _clientWith((_) async => ResponseBody.fromString(
              '{"features":{}}',
              200,
              headers: {
                'content-type': ['application/json'],
                'etag': ['"abc123"'],
              },
            ));

        RequestOptions? secondRequestOptions;
        int callCount = 0;
        c.client.httpClientAdapter = _MockAdapter((options) async {
          callCount++;
          if (callCount == 1) {
            return ResponseBody.fromString('{"features":{}}', 200, headers: {
              'content-type': ['application/json'],
              'etag': ['"abc123"'],
            });
          }
          secondRequestOptions = options;
          return ResponseBody.fromString('{"features":{}}', 200, headers: {
            'content-type': ['application/json']
          });
        });

        await c.consumeGetRequest(featuresUrl, (_) async {}, (e, s) {});
        await c.consumeGetRequest(featuresUrl, (_) async {}, (e, s) {});

        expect(secondRequestOptions?.headers['If-None-Match'], '"abc123"');
      });

      test('does not add etag headers for non-features URLs', () async {
        const nonFeaturesUrl = 'http://test.com/other/path';

        RequestOptions? capturedOptions;
        final c = _clientWith((options) async {
          capturedOptions = options;
          return ResponseBody.fromString('{"data":1}', 200, headers: {
            'content-type': ['application/json']
          });
        });

        await c.consumeGetRequest(nonFeaturesUrl, (_) async {}, (e, s) {});

        expect(capturedOptions?.headers.containsKey('If-None-Match'), isFalse);
        expect(capturedOptions?.headers.containsKey('Cache-Control'), isFalse);
      });

      test('calls onError on DioException', () async {
        final c = DioClient();
        c.client.httpClientAdapter = _MockAdapter((options) async {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
          );
        });

        Object? capturedError;
        await c.consumeGetRequest(
          'http://test.com/data',
          (_) => fail('onSuccess should not be called'),
          (e, s) => capturedError = e,
        );

        expect(capturedError, isA<DioException>());
      });

      test('calls onError on unexpected exception', () async {
        final c = DioClient();
        c.client.httpClientAdapter =
            _MockAdapter((_) async => throw Exception('boom'));

        Object? capturedError;
        await c.consumeGetRequest(
          'http://test.com/data',
          (_) => fail('onSuccess should not be called'),
          (e, s) => capturedError = e,
        );

        expect(capturedError, isNotNull);
      });
    });

    // -----------------------------------------------------------------------
    // consumePostRequest
    // -----------------------------------------------------------------------
    group('consumePostRequest', () {
      test('calls onSuccess with decoded response on success', () async {
        final c = _clientWith((_) async => ResponseBody.fromString(
              '{"result":"ok"}',
              200,
              headers: {
                'content-type': ['application/json']
              },
            ));

        Map<String, dynamic>? received;
        await c.consumePostRequest(
          'http://test.com/api',
          {'key': 'value'},
          (data) async {
            received = data;
          },
          (e, s) => fail('onError should not be called: $e'),
        );

        expect(received, isNotNull);
        expect(received!['result'], 'ok');
      });

      test('calls onError when POST request throws', () async {
        final c = DioClient();
        c.client.httpClientAdapter = _MockAdapter((options) async {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
          );
        });

        Object? capturedError;
        await c.consumePostRequest(
          'http://test.com/api',
          {},
          (_) => fail('onSuccess should not be called'),
          (e, s) => capturedError = e,
        );

        expect(capturedError, isA<DioException>());
      });
    });

    // -----------------------------------------------------------------------
    // consumeSseConnections / listenAndRetry
    // -----------------------------------------------------------------------
    group('consumeSseConnections', () {
      test('delivers SSE event to onSuccess callback', () async {
        const ssePayload =
            'id: 1\nevent: features\ndata: {"status":200,"features":{}}\n\n';

        final c = DioClient();
        c.client.httpClientAdapter = _OnceThenErrorAdapter(
          ResponseBody.fromString(ssePayload, 200, headers: {
            'content-type': ['text/event-stream']
          }),
        );

        final completer = Completer<Map<String, dynamic>>();
        await c.consumeSseConnections(
          'http://test.com/sse',
          (data) async {
            if (!completer.isCompleted) completer.complete(data);
          },
          (e, s) {
            // reconnect failure is expected; ignore after onSuccess
          },
        );

        final result = await completer.future;
        expect(result, isNotNull);
      });

      for (final status in [503, null]) {
        final failure = status == null ? 'a connection error' : 'HTTP $status';
        test('delivers updates after a reconnect hits $failure', () async {
          final versions = <String>[];
          final finished = Completer<void>();
          var calls = 0;
          final delays = <Duration>[];
          final c = DioClient(
              sseStableAfter: Duration.zero,
              waitBeforeSseRetry: (delay) async {
                delays.add(delay);
              });
          c.client.httpClientAdapter = _MockAdapter((options) async {
            switch (++calls) {
              case 1:
                return ResponseBody.fromString(
                  'id: 1\nevent: features\ndata: {"version":"A"}\n\n',
                  200,
                );
              case 2:
                if (status != null) return ResponseBody.fromString('', status);
                throw DioException.connectionError(
                  requestOptions: options,
                  reason: 'temporary disconnect',
                );
              case 3:
              case 4:
                if (status != null) return ResponseBody.fromString('', status);
                continue recovered;
              recovered:
              case 5:
                return ResponseBody.fromString(
                  'id: 2\nevent: features\ndata: {"version":"B"}\n\n',
                  200,
                );
              case 6:
                return ResponseBody.fromString('', 503);
              default:
                return ResponseBody.fromString('', 401);
            }
          });

          await c.consumeSseConnections(
            'http://test.com/sse',
            (data) async {
              versions.add(data['version'] as String);
            },
            (_, __) {
              if (!finished.isCompleted) finished.complete();
            },
          );

          await finished.future.timeout(const Duration(seconds: 5));
          expect(versions, ['A', 'B']);
          final expectedDelays =
              status == null ? [1000, 1000] : [1000, 2000, 4000, 1000];
          expect(delays, hasLength(expectedDelays.length));
          for (var i = 0; i < expectedDelays.length; i++) {
            expect(delays[i].inMilliseconds,
                inInclusiveRange(expectedDelays[i], expectedDelays[i] * 2));
          }
        });
      }

      test('stops retrying when a reconnect returns HTTP 401', () async {
        var calls = 0;
        final error = Completer<Object>();
        final c = DioClient(
            sseStableAfter: Duration.zero, waitBeforeSseRetry: (_) async {});
        c.client.httpClientAdapter = _MockAdapter((_) async {
          return ResponseBody.fromString('', [200, 503, 401][calls++]);
        });

        await c.consumeSseConnections(
          'http://test.com/sse',
          (_) async {},
          (e, _) => error.complete(e),
        );

        expect(
          await error.future.timeout(const Duration(seconds: 5)),
          isA<DioException>()
              .having((e) => e.response?.statusCode, 'status', 401),
        );
        expect(calls, 3);
      });

      for (final failure in ['HttpException', 'HTTP 429', 'HTTP 408']) {
        test('retries a reconnect that fails with $failure', () async {
          final versions = <String>[];
          final finished = Completer<void>();
          var calls = 0;
          var waits = 0;
          final c = DioClient(
              sseStableAfter: Duration.zero,
              waitBeforeSseRetry: (_) async => waits++);
          c.client.httpClientAdapter = _MockAdapter((options) async {
            switch (++calls) {
              case 1:
                return ResponseBody.fromString(
                  'id: 1\nevent: features\ndata: {"version":"A"}\n\n',
                  200,
                );
              case 2:
                if (failure == 'HttpException') {
                  throw DioException(
                    requestOptions: options,
                    error: const HttpException(
                        'Connection closed before full header was received'),
                  );
                }
                return ResponseBody.fromString(
                    '', int.parse(failure.substring(5)));
              case 3:
                return ResponseBody.fromString(
                  'id: 2\nevent: features\ndata: {"version":"B"}\n\n',
                  200,
                );
              default:
                return ResponseBody.fromString('', 401);
            }
          });

          await c.consumeSseConnections(
            'http://test.com/sse',
            (data) async => versions.add(data['version'] as String),
            (_, __) {
              if (!finished.isCompleted) finished.complete();
            },
          );

          await finished.future.timeout(const Duration(seconds: 5));
          expect(versions, ['A', 'B']);
          expect(waits, 1);
        });
      }

      test('does not retry when the initial connection fails', () async {
        var calls = 0;
        var waits = 0;
        final errors = <Object>[];
        final c = DioClient(
            sseStableAfter: Duration.zero,
            waitBeforeSseRetry: (_) async => waits++);
        c.client.httpClientAdapter = _MockAdapter((options) async {
          calls++;
          throw DioException.connectionError(
            requestOptions: options,
            reason: 'host unreachable',
          );
        });

        await c.consumeSseConnections(
          'http://test.com/sse',
          (_) async {},
          (e, _) => errors.add(e),
        );

        expect(calls, 1);
        expect(errors, [isA<DioException>()]);
        expect(waits, 0);
      });

      test('stops when a reconnect is cancelled', () async {
        final error = Completer<Object>();
        var waits = 0;
        final adapter = _OnceThenErrorAdapter(ResponseBody.fromString('', 200));
        final c = DioClient(
            sseStableAfter: Duration.zero,
            waitBeforeSseRetry: (_) async => waits++);
        c.client.httpClientAdapter = adapter;

        await c.consumeSseConnections(
          'http://test.com/sse',
          (_) async {},
          (e, _) => error.complete(e),
        );

        expect(
          await error.future.timeout(const Duration(seconds: 5)),
          isA<DioException>()
              .having((e) => e.type, 'type', DioExceptionType.cancel),
        );
        expect(adapter._calls, 2);
        expect(waits, 0);
      });

      test('closing the scope ends a pending backoff', () async {
        var calls = 0;
        var errors = 0;
        final scope = SseScope();
        final waiting = Completer<void>();
        final c = DioClient(
            sseStableAfter: Duration.zero,
            waitBeforeSseRetry: (_) {
              waiting.complete();
              return Completer<void>().future;
            });
        c.client.httpClientAdapter = _MockAdapter((_) async {
          return ResponseBody.fromString('', [200, 503][min(calls++, 1)]);
        });

        await scope.run(() => c.consumeSseConnections(
              'http://test.com/sse',
              (_) async {},
              (_, __) => errors++,
            ));
        await waiting.future.timeout(const Duration(seconds: 5));
        scope.close();
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(calls, 2);
        expect(errors, 0);
      });

      testWidgets('closing the scope leaves no retry timer pending',
          (tester) async {
        var calls = 0;
        final scope = SseScope();
        final c = DioClient(sseStableAfter: Duration.zero);
        c.client.httpClientAdapter = _MockAdapter((_) async {
          return ResponseBody.fromString('', [200, 503][min(calls++, 1)]);
        });

        unawaited(scope.run(() => c.consumeSseConnections(
              'http://test.com/sse',
              (_) async {},
              (_, __) {},
            )));
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(calls, 2);
        scope.close();
        await tester.pump();
        // The test binding fails the test if a Timer is still pending.
      });

      test('closing a scope closes all of its streams and only those',
          () async {
        final streams = <StreamController<Uint8List>>[];
        final c = _clientWith((_) async {
          streams.add(StreamController<Uint8List>());
          return ResponseBody(streams.last.stream, 200);
        });
        final first = SseScope();
        final second = SseScope();
        Future<void> connect(SseScope scope) =>
            scope.run(() => c.consumeSseConnections(
                'http://test.com/sse', (_) async {}, (_, __) {}));

        await connect(first);
        await connect(first);
        await connect(second);
        first.close();
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(streams.map((s) => s.hasListener), [false, false, true]);

        // A later owner of the same client can still stream.
        await connect(SseScope());
        expect(streams.last.hasListener, isTrue);
      });

      test('does not report a dropped stream that it reconnects', () async {
        var calls = 0;
        final errors = <Object>[];
        final reconnected = Completer<void>();
        final c = DioClient(sseStableAfter: Duration.zero);
        c.client.httpClientAdapter = _MockAdapter((_) async {
          if (++calls == 1) {
            return ResponseBody(
                Stream.error(const SocketException('network changed')), 200);
          }
          reconnected.complete();
          return ResponseBody(StreamController<Uint8List>().stream, 200);
        });

        await c.consumeSseConnections(
          'http://test.com/sse',
          (_) async {},
          (e, _) => errors.add(e),
        );
        await reconnected.future.timeout(const Duration(seconds: 5));

        expect(errors, isEmpty);
      });

      for (final entry in {
        'Connection terminated during handshake': 2,
        'CERTIFICATE_VERIFY_FAILED': 1,
      }.entries) {
        test('reconnect handshake failure: ${entry.key}', () async {
          var calls = 0;
          var waits = 0;
          final finished = Completer<void>();
          final c = DioClient(
              sseStableAfter: Duration.zero,
              waitBeforeSseRetry: (_) async => waits++);
          c.client.httpClientAdapter = _MockAdapter((options) async {
            switch (++calls) {
              case 1:
                return ResponseBody.fromString('', 200);
              case 2:
                throw DioException(
                  requestOptions: options,
                  error: HandshakeException(entry.key),
                );
              default:
                return ResponseBody.fromString('', 401);
            }
          });

          await c.consumeSseConnections(
            'http://test.com/sse',
            (_) async {},
            (_, __) => finished.complete(),
          );
          await finished.future.timeout(const Duration(seconds: 5));

          expect(waits, entry.value - 1);
        });
      }

      group('short-lived streams', () {
        /// Runs until a reconnect gets 401 and returns the backoff delays.
        /// Each step is a status, or for a 200 how long its stream stays open.
        Future<List<int>> delaysFor(List<Object> steps,
            {String body = ''}) async {
          final delays = <int>[];
          final finished = Completer<void>();
          var calls = 0;
          final c = DioClient(
            sseStableAfter: const Duration(milliseconds: 200),
            waitBeforeSseRetry: (delay) async =>
                delays.add(delay.inMilliseconds),
          );
          c.client.httpClientAdapter = _MockAdapter((_) async {
            final step = calls < steps.length ? steps[calls] : 401;
            calls++;
            if (step is int) return ResponseBody.fromString('', step);
            final stream = StreamController<Uint8List>();
            if (body.isNotEmpty) {
              stream.add(Uint8List.fromList(utf8.encode(body)));
            }
            Timer(step as Duration, stream.close);
            return ResponseBody(stream.stream, 200);
          });
          await c.consumeSseConnections(
            'http://test.com/sse',
            (_) async {},
            (_, __) => finished.complete(),
          );
          await finished.future.timeout(const Duration(seconds: 5));
          expect(calls, steps.length + 1);
          return delays;
        }

        void expectBackoff(List<int> delays, List<int> bases) {
          expect(delays, hasLength(bases.length));
          for (var i = 0; i < bases.length; i++) {
            expect(delays[i], inInclusiveRange(bases[i], bases[i] * 2));
          }
        }

        const short = Duration.zero;
        const stable = Duration(milliseconds: 400);

        test('back off with a growing delay', () async {
          expectBackoff(
              await delaysFor([short, short, short]), [1000, 2000, 4000]);
        });

        test('back off even if an event was received', () async {
          const event = 'id: 1\nevent: features\ndata: {"features":{}}\n\n';
          expectBackoff(
              await delaysFor([short, short], body: event), [1000, 2000]);
        });

        test('share the backoff with failed reconnects', () async {
          expectBackoff(
              await delaysFor([short, 503, short]), [1000, 2000, 4000]);
        });

        test('a stable stream reconnects at once and resets the delay',
            () async {
          expectBackoff(await delaysFor([short, short, stable, short]),
              [1000, 2000, 1000]);
        });

        test('do not include streams ended by the receive timeout', () async {
          var calls = 0;
          var waits = 0;
          final finished = Completer<void>();
          final c = DioClient(waitBeforeSseRetry: (_) async => waits++);
          c.client.options.receiveTimeout = const Duration(milliseconds: 50);
          c.client.httpClientAdapter = _MockAdapter((_) async {
            if (++calls > 2) return ResponseBody.fromString('', 401);
            // Dio starts the timeout after the first chunk, then the stream
            // stays idle.
            final stream = StreamController<Uint8List>()
              ..add(Uint8List.fromList(utf8.encode('retry: 10000\n\n')));
            return ResponseBody(stream.stream, 200);
          });

          await c.consumeSseConnections(
            'http://test.com/sse',
            (_) async {},
            (_, __) => finished.complete(),
          );
          await finished.future.timeout(const Duration(seconds: 5));

          expect(calls, 3);
          expect(waits, 0);
        });

        test('closing the scope ends the backoff', () async {
          var calls = 0;
          var errors = 0;
          final scope = SseScope();
          final waiting = Completer<void>();
          final c = DioClient(waitBeforeSseRetry: (_) {
            waiting.complete();
            return Completer<void>().future;
          });
          c.client.httpClientAdapter = _MockAdapter((_) async {
            calls++;
            return ResponseBody.fromString('', 200);
          });

          await scope.run(() => c.consumeSseConnections(
                'http://test.com/sse',
                (_) async {},
                (_, __) => errors++,
              ));
          await waiting.future.timeout(const Duration(seconds: 5));
          scope.close();
          await Future<void>.delayed(const Duration(milliseconds: 50));

          expect(calls, 1);
          expect(errors, 0);
        });
      });

      test('an event ID is skipped only by the scope that received it',
          () async {
        final c = _clientWith((_) async {
          final stream = StreamController<Uint8List>()
            ..add(Uint8List.fromList(
                utf8.encode('id: 1\nevent: features\ndata: {}\n\n')));
          return ResponseBody(stream.stream, 200);
        });
        final first = SseScope();
        final second = SseScope();
        final received = <SseScope>[];
        Future<void> connect(SseScope scope) async {
          await scope.run(() => c.consumeSseConnections('http://test.com/sse',
              (_) async => received.add(scope), (_, __) {}));
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }

        await connect(first);
        await connect(second);
        await connect(first);

        expect(received, [first, second]);
        first.close();
        second.close();
      });

      test('delivers features events without an id field', () async {
        const ssePayload = 'event: features\ndata: {"version":"1"}\n\n'
            'event: features\ndata: {"version":"2"}\n\n'
            'id:\nevent: features\ndata: {"version":"3"}\n\n';

        final c = DioClient();
        c.client.httpClientAdapter = _OnceThenErrorAdapter(
          ResponseBody.fromString(ssePayload, 200, headers: {
            'content-type': ['text/event-stream']
          }),
        );

        final versions = <String>[];
        final done = Completer<void>();
        await c.consumeSseConnections(
          'http://test.com/sse',
          (data) async {
            versions.add(data['version'] as String);
            if (versions.length == 3 && !done.isCompleted) done.complete();
          },
          (e, s) {
            if (!done.isCompleted) done.complete();
          },
        );

        await done.future.timeout(const Duration(seconds: 5));
        expect(versions, ['1', '2', '3']);
      });

      test('event without id does not clear lastEventId', () async {
        const ssePayload = 'id: 1\nevent: features\ndata: {"version":"1"}\n\n'
            'event: features\ndata: {"version":"no-id"}\n\n'
            'id: 1\nevent: features\ndata: {"version":"dup-1"}\n\n'
            'id: 2\nevent: features\ndata: {"version":"2"}\n\n';

        final c = DioClient();
        c.client.httpClientAdapter = _OnceThenErrorAdapter(
          ResponseBody.fromString(ssePayload, 200, headers: {
            'content-type': ['text/event-stream']
          }),
        );

        final versions = <String>[];
        final done = Completer<void>();
        await c.consumeSseConnections(
          'http://test.com/sse',
          (data) async {
            versions.add(data['version'] as String);
            if (data['version'] == '2' && !done.isCompleted) done.complete();
          },
          (e, s) {
            if (!done.isCompleted) done.complete();
          },
        );

        await done.future.timeout(const Duration(seconds: 5));
        expect(versions, ['1', 'no-id', '2']);
      });

      test('empty id resets lastEventId so subsequent same id is delivered',
          () async {
        const ssePayload = 'id: 1\nevent: features\ndata: {"version":"1"}\n\n'
            'id:\nevent: features\ndata: {"version":"reset"}\n\n'
            'id: 1\nevent: features\ndata: {"version":"1-again"}\n\n';

        final c = DioClient();
        c.client.httpClientAdapter = _OnceThenErrorAdapter(
          ResponseBody.fromString(ssePayload, 200, headers: {
            'content-type': ['text/event-stream']
          }),
        );

        final versions = <String>[];
        final done = Completer<void>();
        await c.consumeSseConnections(
          'http://test.com/sse',
          (data) async {
            versions.add(data['version'] as String);
            if (versions.length == 3 && !done.isCompleted) done.complete();
          },
          (e, s) {
            if (!done.isCompleted) done.complete();
          },
        );

        await done.future.timeout(const Duration(seconds: 5));
        expect(versions, ['1', 'reset', '1-again']);
      });

      test('delivers consecutive features events with an empty id', () async {
        const ssePayload = 'id:\nevent: features\ndata: {"version":"1"}\n\n'
            'id:\nevent: features\ndata: {"version":"2"}\n\n';

        final c = DioClient();
        c.client.httpClientAdapter = _OnceThenErrorAdapter(
          ResponseBody.fromString(ssePayload, 200, headers: {
            'content-type': ['text/event-stream']
          }),
        );

        final versions = <String>[];
        final done = Completer<void>();
        await c.consumeSseConnections(
          'http://test.com/sse',
          (data) async {
            versions.add(data['version'] as String);
            if (versions.length == 2 && !done.isCompleted) done.complete();
          },
          (e, s) {
            if (!done.isCompleted) done.complete();
          },
        );

        await done.future.timeout(const Duration(seconds: 5));
        expect(versions, ['1', '2']);
      });

      test('calls onError when SSE connection fails immediately', () async {
        final c = DioClient();
        c.client.httpClientAdapter = _MockAdapter((options) async {
          throw DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
          );
        });

        Object? capturedError;
        await c.consumeSseConnections(
          'http://test.com/sse',
          (_) async {},
          (e, s) => capturedError = e,
        );

        expect(capturedError, isNotNull);
      });
    });
  });
}
