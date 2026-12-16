import 'dart:developer';

/// Callbacks in the order they subscribed, each removable through the
/// function [add] returns.
///
/// Every [add] makes its own entry, so a callback subscribed twice is called
/// twice and each remover takes away only its own registration.
class SubscriberList<T extends Function> {
  SubscriberList(this._label);

  /// Names the stream in the log line written when a subscriber throws.
  final String _label;

  final List<_Subscriber<T>> _entries = [];

  bool _closed = false;

  bool get isEmpty => _entries.isEmpty;

  /// Registers [callback] and returns a function that removes it. Calling
  /// the remover again, or after [close], does nothing. After [close] the
  /// callback is not registered at all.
  void Function() add(T callback) {
    if (_closed) return () {};
    final entry = _Subscriber(callback);
    _entries.add(entry);
    return () {
      entry.removed = true;
      _entries.remove(entry);
    };
  }

  /// Removes every subscriber and refuses new ones, for an owner that has
  /// been disposed.
  void close() {
    _closed = true;
    for (final entry in _entries) {
      entry.removed = true;
    }
    _entries.clear();
  }

  /// Calls [invoke] once per subscriber.
  ///
  /// Iterates over a snapshot, so a subscriber that subscribes or removes
  /// another from inside its callback cannot disturb the loop; one removed
  /// meanwhile is skipped. Delivery stops as soon as [stillCurrent] returns
  /// false: a callback that triggered a newer notification has already had
  /// it delivered to everyone, and the rest must not get the older one after
  /// it. A subscriber that throws is logged and the others still run.
  void notify(void Function(T callback) invoke,
      {bool Function()? stillCurrent}) {
    if (_entries.isEmpty) return;
    for (final entry in List.of(_entries)) {
      if (entry.removed) continue;
      if (stillCurrent != null && !stillCurrent()) return;
      try {
        invoke(entry.callback);
      } catch (e) {
        log('GrowthBookSDK $_label subscriber error: $e');
      }
    }
  }
}

/// One registration. Compared by identity, which is what tells two
/// registrations of the same callback apart.
class _Subscriber<T> {
  _Subscriber(this.callback);

  final T callback;

  /// Set once removed, so a delivery already iterating a snapshot skips it.
  bool removed = false;
}
