import 'dart:async';

import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';

/// Answers features GETs and remote-eval POSTs from a script: each request
/// takes the next outcome, and the last one repeats once the script runs out.
/// An outcome is either an error to report or null for a successful payload.
class ScriptedClient extends BaseClient {
  ScriptedClient(this.script);

  final List<Object?> script;
  int requests = 0;

  /// When set, requests wait for it before answering, so a test can act while
  /// a fetch is still in flight.
  Completer<void>? gate;

  Future<void> _answer(OnSuccess onSuccess, OnError onError) async {
    await gate?.future;
    final outcome =
        script[requests < script.length ? requests : script.length - 1];
    requests++;
    if (outcome != null) return onError(outcome, StackTrace.current);
    await onSuccess({
      'features': {
        'flag': {'defaultValue': requests},
      },
    });
  }

  @override
  Future<void> consumeGetRequest(
          String url, OnSuccess onSuccess, OnError onError) =>
      _answer(onSuccess, onError);

  @override
  Future<void> consumePostRequest(String baseUrl, Map<String, dynamic> params,
          OnSuccess onSuccess, OnError onError) =>
      _answer(onSuccess, onError);

  @override
  Future<void> consumeSseConnections(
      String url, OnSuccess onSuccess, OnError onError) async {}
}
