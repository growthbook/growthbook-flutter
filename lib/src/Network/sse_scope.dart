import 'dart:async';

/// Owns the SSE streams opened on behalf of one SDK instance.
///
/// A client can be shared between SDK instances, so the closed state cannot
/// live on the client. The scope travels in a [Zone] so that
/// `BaseClient.consumeSseConnections` keeps its signature for custom clients.
class SseScope {
  final Set<void Function()> _closers = {};
  bool _closed = false;

  /// ID of the last event delivered to this SDK, to skip repeats after a
  /// reconnect. Per scope, so that SDKs sharing a client all get the event.
  String? lastEventId;

  static SseScope? get current => Zone.current[SseScope] as SseScope?;

  bool get isClosed => _closed;

  R run<R>(R Function() body) => runZoned(body, zoneValues: {SseScope: this});

  /// Registers [closer] to run on [close]. Returns a function that removes it.
  void Function() addCloser(void Function() closer) {
    _closers.add(closer);
    return () => _closers.remove(closer);
  }

  void close() {
    _closed = true;
    final closers = _closers.toList();
    _closers.clear();
    for (final closer in closers) {
      closer();
    }
  }
}
