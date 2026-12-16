import 'package:flutter_test/flutter_test.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';

import '../mocks/network_mock.dart';

/// `flag` and `obj` change value for `plan: pro`; `child` has `parent` as a
/// prerequisite.
GBFeatures _features() => {
      'flag': GBFeature.fromJson({
        'defaultValue': 'a',
        'rules': [
          {
            'condition': {'plan': 'pro'},
            'force': 'b',
          }
        ],
      }),
      'obj': GBFeature.fromJson({
        'defaultValue': {'beta': 1},
        'rules': [
          {
            'condition': {'plan': 'pro'},
            'force': {'beta': true},
          }
        ],
      }),
      'parent': GBFeature.fromJson({'defaultValue': true}),
      'child': GBFeature.fromJson({
        'defaultValue': 1,
        'rules': [
          {
            'parentConditions': [
              {
                'id': 'parent',
                'condition': {'value': true},
              }
            ],
            'force': 2,
          }
        ],
      }),
    };

class _RecordingPlugin extends GrowthBookPlugin {
  final List<String> evaluated = [];
  final List<String> logged = [];
  Map<String, dynamic>? lastProperties;

  @override
  void initialize(String clientKey) {}

  @override
  void onFeatureEvaluated(String featureKey, GBFeatureResult result,
      Map<String, dynamic>? attributes) {
    evaluated.add(featureKey);
  }

  @override
  void onExperimentViewed(GBExperiment experiment, GBExperimentResult result,
      Map<String, dynamic>? attributes) {}

  @override
  void logEvent(String eventName, Map<String, dynamic>? properties,
      Map<String, dynamic>? attributes) {
    logged.add(eventName);
    lastProperties = properties;
  }

  @override
  Future<void> close() async {}
}

Future<GrowthBookSDK> _makeSDK({
  GrowthBookPlugin? plugin,
  GBFeatureUsageCallback? featureUsageCallback,
}) async {
  final builder = GBSDKBuilderApp(
    apiKey: '<API_KEY>',
    hostURL: 'https://example.growthbook.io',
    attributes: const {'id': 'user-a'},
    client: const MockNetworkClient(),
    growthBookTrackingCallBack: (_) {},
    backgroundSync: false,
  );
  if (plugin != null) builder.addPlugin(plugin);
  if (featureUsageCallback != null) {
    builder.setFeatureUsageCallback(featureUsageCallback);
  }
  final sdk = await builder.initialize();
  // The mock client answers with its own payload; replace it with ours.
  sdk.featuresFetchedSuccessfully(gbFeatures: _features(), isRemote: false);
  return sdk;
}

void main() {
  group('subscribeFeatureUsage safeguards', () {
    test('a user switched by changing the attribute map in place is reported',
        () async {
      final sdk = await _makeSDK();
      final attributes = <String, dynamic>{'id': 'user-a'};
      sdk.setAttributes(attributes);
      final seen = <String>[];
      sdk.subscribeFeatureUsage((key, _) => seen.add(key));

      sdk.evalFeature('flag');
      attributes['id'] = 'user-b';
      sdk.evalFeature('flag');

      expect(seen, ['flag', 'flag']);
    });

    test('a subscriber cannot change the value the app reads', () async {
      final sdk = await _makeSDK();
      Object? error;
      Map<String, dynamic>? seen;
      sdk.subscribeFeatureUsage((_, result) {
        seen = result.value as Map<String, dynamic>;
        try {
          seen!['beta'] = 5;
        } catch (e) {
          error = e;
        }
        result.value = 'replaced';
      });

      final read = sdk.evalFeature('obj');

      expect(error, isA<UnsupportedError>());
      expect(seen, {'beta': 1});
      expect(read.value, {'beta': 1});
      expect(sdk.evalFeature('obj').value, {'beta': 1});
    });
  });

  group('subscribeFeatureUsage', () {
    test('reports a value once, and a changed value once more', () async {
      final sdk = await _makeSDK();
      final seen = <String>[];
      sdk.subscribeFeatureUsage(
          (key, result) => seen.add('$key=${result.value}'));

      sdk.evalFeature('flag');
      sdk.evalFeature('flag');
      sdk.evalFeature('flag');
      expect(seen, ['flag=a']);

      sdk.setAttributes({'id': 'user-a', 'plan': 'pro'});
      sdk.evalFeature('flag');
      sdk.evalFeature('flag');
      expect(seen, ['flag=a', 'flag=b']);
    });

    test('feature(), evalFeature() and isOn() are all reads, deduped together',
        () async {
      final sdk = await _makeSDK();
      final seen = <String>[];
      sdk.subscribeFeatureUsage((key, _) => seen.add(key));

      sdk.feature('flag');
      expect(seen, ['flag']);

      sdk.evalFeature('flag');
      sdk.isOn('flag');
      expect(seen, ['flag'], reason: 'the same value read three ways');

      sdk.isOn('parent');
      expect(seen, ['flag', 'parent']);
    });

    test('a new user is reported even when the value is the same', () async {
      final sdk = await _makeSDK();
      var count = 0;
      sdk.subscribeFeatureUsage((_, __) => count++);

      sdk.evalFeature('flag');
      sdk.setAttributes({'id': 'user-b'});
      sdk.evalFeature('flag');

      expect(count, 2);
    });

    test('identities cannot run together into one user', () async {
      final sdk = await _makeSDK();
      var count = 0;
      sdk.subscribeFeatureUsage((_, __) => count++);

      sdk.setAttributes({'id': 'a&user_id=b'});
      sdk.evalFeature('flag');
      sdk.setAttributes({'id': 'a', 'user_id': 'b'});
      sdk.evalFeature('flag');

      expect(count, 2);
    });

    test('an unrelated attribute change is not re-reported', () async {
      final sdk = await _makeSDK();
      var count = 0;
      sdk.subscribeFeatureUsage((_, __) => count++);

      sdk.evalFeature('flag');
      sdk.setAttributes({'id': 'user-a', 'sessionCount': 2});
      sdk.evalFeature('flag');

      expect(count, 1);
    });

    test('a late subscriber is not told about values already in use', () async {
      final sdk = await _makeSDK();
      sdk.evalFeature('flag');

      var count = 0;
      sdk.subscribeFeatureUsage((_, __) => count++);
      sdk.evalFeature('flag');

      expect(count, 0);
    });

    test('values are compared as JSON: a nested bool replacing a number is new',
        () async {
      final sdk = await _makeSDK();
      final seen = <dynamic>[];
      sdk.subscribeFeatureUsage((_, result) => seen.add(result.value));

      sdk.evalFeature('obj');
      sdk.setAttributes({'id': 'user-a', 'plan': 'pro'});
      sdk.evalFeature('obj');

      expect(seen, [
        {'beta': 1},
        {'beta': true},
      ]);
    });

    test('a refresh that brings the same values is not re-reported', () async {
      final sdk = await _makeSDK();
      final seen = <dynamic>[];
      sdk.subscribeFeatureUsage((_, result) => seen.add(result.value));

      sdk.evalFeature('obj');
      // Freshly parsed: equal values in new objects.
      sdk.featuresFetchedSuccessfully(gbFeatures: _features(), isRemote: false);
      sdk.evalFeature('obj');
      sdk.evalFeature('obj');
      expect(seen, [
        {'beta': 1},
      ]);

      sdk.featuresFetchedSuccessfully(gbFeatures: {
        'obj': GBFeature.fromJson({
          'defaultValue': {'beta': 2},
        }),
      }, isRemote: false);
      sdk.evalFeature('obj');
      expect(seen, [
        {'beta': 1},
        {'beta': 2},
      ]);
    });

    test('a feature read only as a prerequisite is not reported', () async {
      final sdk = await _makeSDK();
      final seen = <String>[];
      sdk.subscribeFeatureUsage(
          (key, result) => seen.add('$key=${result.value}'));

      sdk.evalFeature('child');

      expect(seen, ['child=2']);
    });

    test('plugins and the feature usage callback still see every evaluation',
        () async {
      final plugin = _RecordingPlugin();
      var callbackCount = 0;
      final sdk = await _makeSDK(
        plugin: plugin,
        featureUsageCallback: (_, __) => callbackCount++,
      );
      var subscribed = 0;
      sdk.subscribeFeatureUsage((_, __) => subscribed++);

      sdk.evalFeature('flag');
      sdk.evalFeature('flag');
      sdk.evalFeature('flag');

      expect(plugin.evaluated, ['flag', 'flag', 'flag']);
      expect(callbackCount, 3);
      expect(subscribed, 1);
    });

    test(
        'a subscriber that changes the value leaves the next one on the new '
        'value', () async {
      final sdk = await _makeSDK();
      var changed = false;
      final second = <dynamic>[];
      sdk.subscribeFeatureUsage((_, result) {
        if (changed || result.value != 'a') return;
        changed = true;
        sdk.setAttributes({'id': 'user-a', 'plan': 'pro'});
        sdk.evalFeature('flag');
      });
      sdk.subscribeFeatureUsage((_, result) => second.add(result.value));

      sdk.evalFeature('flag');

      expect(changed, isTrue);
      expect(second, ['b'],
          reason: 'the second subscriber must not end on a value the user '
              'no longer has');
    });

    test('a throwing subscriber breaks neither the read nor the others',
        () async {
      final sdk = await _makeSDK();
      var count = 0;
      sdk.subscribeFeatureUsage((_, __) => throw StateError('boom'));
      sdk.subscribeFeatureUsage((_, __) => count++);

      expect(sdk.evalFeature('flag').value, 'a');
      expect(count, 1);
    });
  });

  group('subscribeCustomEvents', () {
    test('delivers the name and properties of logEvent', () async {
      final sdk = await _makeSDK();
      final seen = <String, Map<String, dynamic>>{};
      sdk.subscribeCustomEvents((name, properties) => seen[name] = properties);

      sdk.logEvent('Checkout Completed', {'total': 42.0});
      sdk.logEvent('App Opened');

      expect(seen, {
        'Checkout Completed': {'total': 42.0},
        'App Opened': <String, dynamic>{},
      });
    });

    test('the SDK\'s own events are not custom events', () async {
      final sdk = await _makeSDK();
      var count = 0;
      sdk.subscribeCustomEvents((_, __) => count++);

      sdk.evalFeature('flag');
      sdk.run(GBExperiment(key: 'exp', variations: [0, 1]));

      expect(count, 0);
    });

    test('properties are read-only, so the plugins get the event as logged',
        () async {
      final plugin = _RecordingPlugin();
      final sdk = await _makeSDK(plugin: plugin);
      Object? error;
      sdk.subscribeCustomEvents((_, properties) {
        try {
          properties['total'] = 0;
        } catch (e) {
          error = e;
        }
      });

      sdk.logEvent('Checkout Completed', {'total': 42.0});

      expect(error, isA<UnsupportedError>());
      expect(plugin.lastProperties, {'total': 42.0});
    });

    test('a kept map stays this event\'s, even if the app reuses its own',
        () async {
      final sdk = await _makeSDK();
      final kept = <Map<String, dynamic>>[];
      sdk.subscribeCustomEvents((_, properties) => kept.add(properties));

      final props = <String, dynamic>{'step': 1};
      sdk.logEvent('Step', props);
      props
        ..clear()
        ..['step'] = 2;
      sdk.logEvent('Step', props);

      expect(kept, [
        {'step': 1},
        {'step': 2},
      ]);
    });

    test('a throwing subscriber stops neither the others nor the plugins',
        () async {
      final plugin = _RecordingPlugin();
      final sdk = await _makeSDK(plugin: plugin);
      var count = 0;
      sdk.subscribeCustomEvents((_, __) => throw StateError('boom'));
      sdk.subscribeCustomEvents((_, __) => count++);

      sdk.logEvent('Checkout Completed');

      expect(count, 1);
      expect(plugin.logged, ['Checkout Completed']);
    });
  });

  group('unsubscribing', () {
    test('the returned function stops either kind, and is safe to call twice',
        () async {
      final sdk = await _makeSDK();
      var usage = 0;
      var events = 0;
      final stopUsage = sdk.subscribeFeatureUsage((_, __) => usage++);
      final stopEvents = sdk.subscribeCustomEvents((_, __) => events++);

      stopUsage();
      stopUsage();
      stopEvents();
      stopEvents();
      sdk.evalFeature('flag');
      sdk.logEvent('Checkout Completed');

      expect(usage, 0);
      expect(events, 0);
    });

    test('a callback subscribed twice is two subscriptions', () async {
      final sdk = await _makeSDK();
      var count = 0;
      void callback(String _, Map<String, dynamic> __) => count++;
      final first = sdk.subscribeCustomEvents(callback);
      sdk.subscribeCustomEvents(callback);

      sdk.logEvent('one');
      first();
      sdk.logEvent('two');

      expect(count, 3);
    });

    test('a subscriber removed by another mid-delivery is not called',
        () async {
      final sdk = await _makeSDK();
      var secondCalls = 0;
      late void Function() stopSecond;
      sdk.subscribeCustomEvents((_, __) => stopSecond());
      stopSecond = sdk.subscribeCustomEvents((_, __) => secondCalls++);

      sdk.logEvent('Checkout Completed');

      expect(secondCalls, 0);
    });

    test('a subscriber can remove itself from its own callback', () async {
      final sdk = await _makeSDK();
      var calls = 0;
      late void Function() stop;
      stop = sdk.subscribeFeatureUsage((_, __) {
        calls++;
        stop();
      });

      sdk.evalFeature('flag');
      sdk.setAttributes({'id': 'user-b'});
      sdk.evalFeature('flag');

      expect(calls, 1);
    });

    test('dispose() drops every subscriber', () async {
      final sdk = await _makeSDK();
      var usage = 0;
      var events = 0;
      sdk.subscribeFeatureUsage((_, __) => usage++);
      sdk.subscribeCustomEvents((_, __) => events++);

      await sdk.dispose();
      sdk.evalFeature('flag');
      sdk.logEvent('Checkout Completed');

      expect(usage, 0);
      expect(events, 0);
    });

    test('dispose() also drops subscribe(), and later subscriptions do nothing',
        () async {
      final sdk = await _makeSDK();
      var runs = 0;
      sdk.subscribe((_, __) => runs++);

      await sdk.dispose();
      var afterDispose = 0;
      sdk.subscribe((_, __) => afterDispose++);
      sdk.subscribeFeatureUsage((_, __) => afterDispose++);
      sdk.subscribeCustomEvents((_, __) => afterDispose++);
      sdk.run(GBExperiment(key: 'exp', variations: const [0, 1]));
      sdk.evalFeature('flag');
      sdk.logEvent('Checkout Completed');

      expect(runs, 0);
      expect(afterDispose, 0);
      expect(sdk.subscriptions, isEmpty);
    });

    test('clearSubscriptions() leaves these subscribers alone', () async {
      final sdk = await _makeSDK();
      var usage = 0;
      sdk.subscribeFeatureUsage((_, __) => usage++);

      sdk.clearSubscriptions();
      sdk.evalFeature('flag');

      expect(usage, 1);
    });
  });
}
