import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Network/sse_scope.dart';
import 'package:growthbook_sdk_flutter/src/Evaluator/experiment_helper.dart';
import 'package:growthbook_sdk_flutter/src/Model/remote_eval_model.dart';
import 'package:growthbook_sdk_flutter/src/MultiUserMode/Model/evaluation_context.dart';
import 'package:growthbook_sdk_flutter/src/MultiUserMode/Model/user_context.dart';
import 'package:growthbook_sdk_flutter/src/Utils/crypto.dart';
import 'package:growthbook_sdk_flutter/src/Utils/js_json.dart';
import 'package:growthbook_sdk_flutter/src/Utils/logger.dart';
import 'package:growthbook_sdk_flutter/src/Utils/subscriber_list.dart';

typedef VoidCallback = void Function();

typedef OnInitializationFailure = void Function(GBError? error);

class GBSDKBuilderApp {
  GBSDKBuilderApp(
      {required this.hostURL,
      required this.apiKey,
      this.encryptionKey,
      required this.growthBookTrackingCallBack,
      this.attributes = const <String, dynamic>{},
      this.qaMode = false,
      this.enable = true,
      this.forcedVariations = const <String, int>{},
      this.client,
      this.gbFeatures = const {},
      this.onInitializationFailure,
      this.refreshHandler,
      this.stickyBucketService,
      this.backgroundSync = false,
      this.remoteEval = false,
      this.ttlSeconds = 60,
      this.url});

  final String apiKey;
  final String? encryptionKey;
  final String hostURL;
  final bool enable;
  final bool qaMode;
  final Map<String, dynamic>? attributes;
  final Map<String, int> forcedVariations;
  final TrackingCallBack growthBookTrackingCallBack;
  final BaseClient? client;
  final GBFeatures gbFeatures;
  final OnInitializationFailure? onInitializationFailure;
  final bool backgroundSync;
  final bool remoteEval;
  final String? url;
  final int ttlSeconds;

  // ignore: deprecated_member_use_from_same_package
  CacheRefreshHandler? refreshHandler;
  CacheRefreshHandlerV2? refreshHandlerV2;
  StickyBucketService? stickyBucketService;
  GBFeatureUsageCallback? featureUsageCallback;
  final List<GrowthBookPlugin> _plugins = [];
  List<String>? _remoteGroupIds;

  Future<GrowthBookSDK> initialize() async {
    final gbContext = GBContext(
        apiKey: apiKey,
        encryptionKey: encryptionKey,
        hostURL: hostURL,
        enabled: enable,
        qaMode: qaMode,
        attributes: attributes,
        forcedVariation: forcedVariations,
        trackingCallBack: growthBookTrackingCallBack,
        featureUsageCallback: featureUsageCallback,
        features: gbFeatures,
        stickyBucketService: stickyBucketService,
        backgroundSync: backgroundSync,
        remoteEval: remoteEval,
        url: url,
        remoteGroupIds: _remoteGroupIds);
    final gb = GrowthBookSDK._(
        context: gbContext,
        client: client,
        onInitializationFailure: onInitializationFailure,
        refreshHandler: refreshHandler,
        refreshHandlerV2: refreshHandlerV2,
        pluginRegistry: PluginRegistry(_plugins),
        ttlSeconds: ttlSeconds);
    await gb.refresh();
    await gb.refreshStickyBucketService(null);
    gb._initializePlugins();
    return gb;
  }

  /// Registers a legacy refresh handler that only receives a boolean.
  ///
  /// Prefer [setRefreshHandlerV2] which also receives the [GBError] that
  /// caused a failure.
  @Deprecated('Use setRefreshHandlerV2 for error-aware refresh callbacks')
  // ignore: deprecated_member_use_from_same_package
  GBSDKBuilderApp setRefreshHandler(CacheRefreshHandler refreshHandler) {
    this.refreshHandler = refreshHandler;
    return this;
  }

  /// Registers an error-aware refresh handler. Called with
  /// `(true, null)` on successful refresh and `(false, error)` on failure.
  GBSDKBuilderApp setRefreshHandlerV2(CacheRefreshHandlerV2 refreshHandlerV2) {
    this.refreshHandlerV2 = refreshHandlerV2;
    return this;
  }

  GBSDKBuilderApp setStickyBucketService(
      StickyBucketService? stickyBucketService) {
    this.stickyBucketService = stickyBucketService;
    return this;
  }

  /// Setter for featureUsageCallback. A callback that will be invoked every time a feature is viewed.
  GBSDKBuilderApp setFeatureUsageCallback(
      GBFeatureUsageCallback featureUsageCallback) {
    this.featureUsageCallback = featureUsageCallback;
    return this;
  }

  /// Registers a plugin that will receive experiment and feature evaluation events.
  GBSDKBuilderApp addPlugin(GrowthBookPlugin plugin) {
    _plugins.add(plugin);
    return this;
  }

  /// Sets the remote saved groups the user is in, resolved by the app. See
  /// [GrowthBookSDK.setRemoteGroupIds]; leave unset while they are unresolved.
  GBSDKBuilderApp setRemoteGroupIds(List<String> remoteGroupIds) {
    _remoteGroupIds = remoteGroupIds;
    return this;
  }
}

/// The main export of the libraries is a simple GrowthBook wrapper class that
/// takes a Context object in the constructor.
/// It exposes two main methods: feature and run.
class GrowthBookSDK extends FeaturesFlowDelegate {
  GrowthBookSDK._({
    OnInitializationFailure? onInitializationFailure,
    required GBContext context,
    EvaluationContext? evaluationContext,
    BaseClient? client,
    // ignore: deprecated_member_use_from_same_package
    CacheRefreshHandler? refreshHandler,
    CacheRefreshHandlerV2? refreshHandlerV2,
    PluginRegistry? pluginRegistry,
    required int ttlSeconds,
  })  : _context = context,
        _evaluationContext =
            evaluationContext ?? GBUtils.initializeEvalContext(context, null),
        _onInitializationFailure = onInitializationFailure,
        _refreshHandler = refreshHandler,
        _refreshHandlerV2 = refreshHandlerV2,
        _baseClient = client ?? DioClient(),
        _pluginRegistry = pluginRegistry ?? PluginRegistry.empty,
        _forcedFeatures = [],
        _attributeOverrides = {} {
    // The initializer list cannot reach `_pluginRegistry`, and a caller may
    // have supplied its own evaluation context, so the registry and the
    // exposure history are attached here instead of being passed to
    // `initializeEvalContext` above.
    _evaluationContext.options.pluginRegistry = _pluginRegistry;
    _evaluationContext.options.experimentHelper = _experimentHelper;
    _featureViewModel = FeatureViewModel(
        delegate: this,
        source: FeatureDataSource(context: _context, client: _baseClient),
        encryptionKey: _context.encryptionKey ?? "",
        backgroundSync: _context.backgroundSync,
        ttlSeconds: ttlSeconds);
    autoRefresh();
  }

  final GBContext _context;

  EvaluationContext _evaluationContext;

  late FeatureViewModel _featureViewModel;

  final SseScope _sseScope = SseScope();

  final BaseClient _baseClient;

  final OnInitializationFailure? _onInitializationFailure;

  // ignore: deprecated_member_use_from_same_package
  final CacheRefreshHandler? _refreshHandler;

  final CacheRefreshHandlerV2? _refreshHandlerV2;

  final PluginRegistry _pluginRegistry;

  /// Exposures this instance has already reported. Outlives every evaluation
  /// context rebuild, so an attribute update does not re-report them.
  final ExperimentHelper _experimentHelper = ExperimentHelper();

  List<dynamic> _forcedFeatures;

  Map<String, dynamic> _attributeOverrides;

  List<ExperimentRunCallback> subscriptions = [];

  Map<String, AssignedExperiment> assigned = {};

  final SubscriberList<GBFeatureUsageCallback> _featureUsageSubscribers =
      SubscriberList('feature usage');

  final SubscriberList<GBCustomEventCallback> _customEventSubscribers =
      SubscriberList('custom event');

  /// Set by [dispose], after which subscribing registers nothing.
  bool _disposed = false;

  /// The attributes that tell one user from another for feature usage: the
  /// standard identifiers, as in the Swift SDK. `session_id` and `page_id`
  /// change within a session, so they are left out.
  static const _featureUsageIdentityAttributes = [
    'id',
    'user_id',
    'device_id',
    'anonymous_id',
  ];

  /// The last value reported per feature key, and for which user. Kept with or
  /// without subscribers, so one that subscribes later hears the next change
  /// rather than every value already in use. Outlives evaluation context
  /// rebuilds, like [_experimentHelper].
  final Map<String, _FeatureUsage> _lastFeatureUsage = {};

  /// The complete data regarding features & attributes etc.
  GBContext get context => _context;

  /// Retrieved features.
  dynamic get features => _context.features;

  /// Updates the evaluation context to reflect current context state.
  /// This method should be called whenever the underlying GBContext changes
  /// to ensure that the evaluation context remains synchronized.
  ///
  /// This approach maintains a single source of truth for the evaluation context
  /// instead of creating new contexts on every evaluation, which is more efficient
  /// and prevents bugs caused by stale evaluation contexts.
  void _updateEvaluationContext() {
    _evaluationContext = GBUtils.initializeEvalContext(
        _context, _refreshHandler,
        pluginRegistry: _pluginRegistry, experimentHelper: _experimentHelper);
  }

  void _initializePlugins() {
    _pluginRegistry.initialize(_context.apiKey ?? '');
  }

  /// Records an event of the app's own, alongside the exposures and
  /// evaluations the SDK tracks by itself.
  ///
  /// Buffered and batched like every other event, so it is subject to the same
  /// loss on termination — call [flush] when the app goes to the background.
  /// Unlike the SDK's own events these are never deduplicated: a repeat is a
  /// second occurrence, not a redundant re-evaluation.
  ///
  /// ```dart
  /// sdk.logEvent('Checkout Completed', {'total': 42.0});
  /// ```
  ///
  /// Also delivered to [subscribeCustomEvents] subscribers, before the
  /// plugins, as in the JS SDK.
  void logEvent(String eventName, [Map<String, dynamic>? properties]) {
    // A read-only copy rather than the caller's map: a subscriber cannot
    // add or remove the properties the plugins are about to receive, and one
    // that keeps the map sees this event even if the app reuses its own map
    // for the next. Shallow, like JS's `Readonly`: nested values are shared.
    if (!_customEventSubscribers.isEmpty) {
      final Map<String, dynamic> snapshot =
          properties == null ? const {} : Map.unmodifiable(properties);
      _customEventSubscribers
          .notify((callback) => callback(eventName, snapshot));
    }
    _pluginRegistry.logEvent(eventName, properties, _context.attributes);
  }

  /// Delivers whatever the registered plugins have buffered, leaving them
  /// running.
  ///
  /// Call this when the app is heading to the background. Nothing else
  /// delivers early: the tracking plugin batches for up to its `batchTimeout`,
  /// and a process the OS kills while suspended never reaches [dispose], so
  /// those events are simply lost.
  ///
  /// Unlike [dispose], recording resumes afterwards.
  ///
  /// ```dart
  /// @override
  /// void didChangeAppLifecycleState(AppLifecycleState state) {
  ///   if (state == AppLifecycleState.paused) sdk.flush();
  /// }
  /// ```
  Future<void> flush() {
    return _pluginRegistry.flush();
  }

  /// Releases resources held by all registered plugins.
  ///
  /// **Always await this** when the SDK instance is no longer needed —
  /// tracking plugins buffer events in memory and rely on `close()` to flush
  /// them. Without an awaited `dispose()`, queued events are dropped when the
  /// app terminates.
  ///
  /// Typical usage:
  /// ```dart
  /// @override
  /// void dispose() {
  ///   sdk.dispose();
  ///   super.dispose();
  /// }
  /// ```
  ///
  /// For short-lived scripts, wrap in try/finally:
  /// ```dart
  /// try {
  ///   // ... SDK usage
  /// } finally {
  ///   await sdk.dispose();
  /// }
  /// ```
  ///
  /// Also drops every [subscribe], [subscribeFeatureUsage] and
  /// [subscribeCustomEvents] subscriber, so nothing reaches them afterwards,
  /// as the JS SDK's `destroy()` does. A subscription made after this
  /// registers nothing.
  Future<void> dispose() {
    _disposed = true;
    subscriptions.clear();
    _featureUsageSubscribers.close();
    _customEventSubscribers.close();
    _sseScope.close();
    return _pluginRegistry.close();
  }

  @override
  void featuresFetchedSuccessfully({
    required GBFeatures gbFeatures,
    required bool isRemote,
  }) {
    _context.features = gbFeatures;
    _updateEvaluationContext();
    if (isRemote) {
      log('Features updated from remote source, triggering refresh handler');
      _refreshHandler?.call(true);
      _refreshHandlerV2?.call(true, null);
    }
  }

  @override
  void featuresNotModified() {
    _refreshHandler?.call(true);
    _refreshHandlerV2?.call(true, null);
  }

  @override
  void featuresFetchFailed({required GBError? error, required bool isRemote}) {
    _onInitializationFailure?.call(error);
    if (isRemote) {
      _refreshHandler?.call(false);
      _refreshHandlerV2?.call(false, error);
    }
  }

  Future<void> autoRefresh() async {
    if (_context.backgroundSync) {
      await _sseScope.run(_featureViewModel.connectBackgroundSync);
    }
  }

  Future<void> refresh() async {
    if (_context.remoteEval) {
      await refreshForRemoteEval();
    } else {
      log(context.getFeaturesURL().toString());
      await _featureViewModel.fetchFeatures(context.getFeaturesURL());
    }
  }

  Map<String, GBExperimentResult> getAllResults() {
    final Map<String, GBExperimentResult> results = {};

    for (var entry in assigned.entries) {
      final experimentKey = entry.key;
      final experimentResult = entry.value.experimentResult;
      results[experimentKey] = experimentResult;
    }

    return results;
  }

  void fireSubscriptions(GBExperiment experiment, GBExperimentResult result) {
    String key = experiment.key;
    AssignedExperiment? prevAssignedExperiment = assigned[key];
    if (prevAssignedExperiment == null ||
        prevAssignedExperiment.experimentResult.inExperiment !=
            result.inExperiment ||
        prevAssignedExperiment.experimentResult.variationID !=
            result.variationID) {
      updateSubscriptions(key: key, experiment: experiment, result: result);
    }
  }

  void updateSubscriptions(
      {required String key,
      required GBExperiment experiment,
      required GBExperimentResult result}) {
    assigned[key] =
        AssignedExperiment(experiment: experiment, experimentResult: result);
    for (var subscription in subscriptions) {
      subscription(experiment, result);
    }
  }

  Function subscribe(ExperimentRunCallback callback) {
    if (_disposed) return () {};
    subscriptions.add(callback);
    return () {
      subscriptions.remove(callback);
    };
  }

  /// Removes every [subscribe] callback. Feature-usage and custom-event
  /// subscribers are not affected; call the function their `subscribe…` call
  /// returned to remove one.
  void clearSubscriptions() {
    subscriptions.clear();
  }

  /// Calls [callback] when a feature read returns something other than what
  /// was last reported for that feature: a different value, or the same
  /// value for a different user. Not on every read. Returns a function that
  /// removes the subscription.
  ///
  /// Covers [feature], [evalFeature] and [isOn]. Features read only as a
  /// prerequisite of another are not reported, and nothing is replayed: a
  /// subscriber that arrives late hears the next change, not the values
  /// already in use.
  ///
  /// "This user" means the attributes `id`, `user_id`, `device_id` and
  /// `anonymous_id`, so after [setAttributes] switches user, the new user's
  /// first read is reported even with the same value. The JS SDK dedupes by
  /// feature key alone; this follows the Swift SDK. Values are compared as
  /// JSON, the way the JS SDK compares them. Subscribers get a result of
  /// their own whose value is a read-only copy, so none can change the
  /// feature for the app or for each other.
  ///
  /// Unlike [GBSDKBuilderApp.setFeatureUsageCallback] and plugins, which see
  /// every evaluation, subscribers see changes only, and any number of them
  /// can be added at runtime. A subscriber that throws is logged and does not
  /// affect the read or the other subscribers.
  ///
  /// ```dart
  /// final unsubscribe = sdk.subscribeFeatureUsage((key, result) {
  ///   sessionReplay.tag(key, result.value);
  /// });
  /// // later
  /// unsubscribe();
  /// ```
  void Function() subscribeFeatureUsage(GBFeatureUsageCallback callback) {
    return _featureUsageSubscribers.add(callback);
  }

  /// Calls [callback] with the name and properties of every [logEvent] call.
  /// Events the SDK raises itself, exposures and feature evaluations, do not
  /// reach it. Returns a function that removes the subscription.
  ///
  /// The properties are a read-only copy, empty when [logEvent] got none;
  /// nested maps and lists are not copied. A
  /// subscriber that throws is logged and does not stop the other
  /// subscribers or the plugins.
  void Function() subscribeCustomEvents(GBCustomEventCallback callback) {
    return _customEventSubscribers.add(callback);
  }

  /// Reports a top-level read of [id] to feature-usage subscribers when its
  /// value is new for the current user. Recorded even without subscribers;
  /// see [_lastFeatureUsage].
  ///
  /// Runs on every read, subscribers or not, so the common case of an
  /// unchanged value for the same user is kept cheap: the evaluator hands
  /// back the payload's own value object, so the same object as last time
  /// needs no encoding. A different object, such as after a refresh, is
  /// compared as JSON. Encoding a large JSON value on every read instead made
  /// a read several hundred times slower.
  void _reportFeatureUsage(String id, GBFeatureResult result) {
    final identity = _featureUsageIdentity();
    final value = result.value;
    final last = _lastFeatureUsage[id];
    String? encoded;
    if (last != null && last.identity == identity) {
      if (identical(last.value, value) && last.encoded != null) return;
      encoded = _encodeFeatureUsageValue(value);
      // A value that will not encode cannot be compared, so it is reported
      // on every read rather than risk never reporting a change.
      if (encoded != null && encoded == last.encoded) {
        // Same value in a new object: remember the object so the next read
        // takes the fast path. Updated in place, since a delivery in
        // progress checks the record's identity.
        last.value = value;
        return;
      }
    } else {
      encoded = _encodeFeatureUsageValue(value);
    }
    final record = _FeatureUsage(identity, value, encoded);
    _lastFeatureUsage[id] = record;
    if (_featureUsageSubscribers.isEmpty) return;
    final delivered = _readOnlyFeatureResult(result);
    _featureUsageSubscribers.notify(
      (callback) => callback(id, delivered),
      // A subscriber that reads the feature again under new attributes
      // records and delivers the newer value itself; the old one must not
      // reach the subscribers after it.
      stillCurrent: () => identical(_lastFeatureUsage[id], record),
    );
  }

  /// Re-encoded only when one of the identity attributes changes. Compared by
  /// value rather than by [UserContext]: the context shares the app's
  /// attribute map, so `sdk.context.attributes!['id'] = …` switches user
  /// without making a new one.
  String _featureUsageIdentity() {
    final attributes = _evaluationContext.userContext.attributes ?? const {};
    const keys = _featureUsageIdentityAttributes;
    final cached = _featureUsageIdentityValues;
    var unchanged = cached != null;
    for (var i = 0; unchanged && i < keys.length; i++) {
      unchanged = cached![i] == attributes[keys[i]];
    }
    if (unchanged) return _featureUsageIdentityValue;
    _featureUsageIdentityValues = [for (final key in keys) attributes[key]];
    // Encoded rather than joined, so no attribute value can be read as a
    // separator (`id: 'a&user_id=b'` against `id: 'a', user_id: 'b'`).
    // Values go through toString, so `1` and `'1'` are one user, as they
    // are for hashing.
    return _featureUsageIdentityValue = jsonEncode({
      for (final key in keys)
        if (attributes[key] != null) key: attributes[key].toString(),
    });
  }

  List<dynamic>? _featureUsageIdentityValues;
  String _featureUsageIdentityValue = '';

  /// What subscribers receive: a result of their own whose value is a
  /// read-only deep copy. The value is otherwise the payload's own object,
  /// so a subscriber changing it would change the feature for every later
  /// read without anyone being told. Built only when a change is delivered,
  /// not on every read. The experiment objects are shared.
  static GBFeatureResult _readOnlyFeatureResult(GBFeatureResult result) {
    return GBFeatureResult(
      value: _readOnlyValue(result.value),
      on: result.on,
      off: result.off,
      source: result.source,
      experiment: result.experiment,
      experimentResult: result.experimentResult,
      ruleId: result.ruleId,
    );
  }

  static dynamic _readOnlyValue(dynamic value) {
    // Map<String, dynamic> kept as such, so a subscriber's cast still works.
    if (value is Map<String, dynamic>) {
      return Map<String, dynamic>.unmodifiable(
          value.map((k, v) => MapEntry(k, _readOnlyValue(v))));
    }
    if (value is Map) {
      return Map.unmodifiable(
          value.map((k, v) => MapEntry(k, _readOnlyValue(v))));
    }
    if (value is List) return List.unmodifiable(value.map(_readOnlyValue));
    return value;
  }

  static String? _encodeFeatureUsageValue(dynamic value) {
    try {
      return jsJsonEncode(value);
    } catch (_) {
      return null;
    }
  }

  GBFeatureResult feature(String id) {
    _triggerBackgroundRefreshIfNeeded();
    _warnIfRemoteGroupIdsMissing();
    _evaluationContext.stackContext.evaluatedFeatures.clear();
    final result = FeatureEvaluator().evaluateFeature(_evaluationContext, id);
    _notifyFeatureEvaluated(id, result);
    // Propagate any newly persisted sticky bucket assignments back to the
    // shared GBContext so the next _updateEvaluationContext() preserves them.
    _context.stickyBucketAssignmentDocs =
        _evaluationContext.userContext.stickyBucketAssignmentDocs;
    // Last, so a subscriber that reads or changes anything sees the SDK
    // state this read left behind.
    _reportFeatureUsage(id, result);
    return result;
  }

  void _triggerBackgroundRefreshIfNeeded() {
    if (!_context.backgroundSync && _featureViewModel.isCacheExpired()) {
      // Fire and forget - don't block feature evaluation

      if (_context.remoteEval) {
        refreshForRemoteEval().catchError((e) {
          log('Background refresh failed: $e');
        });
      } else {
        _featureViewModel
            .fetchFeatures(context.getFeaturesURL())
            .catchError((e) {
          log('Background refresh failed: $e');
        });
      }
    }
  }

  GBExperimentResult run(GBExperiment experiment) {
    _warnIfRemoteGroupIdsMissing();
    // Sync features to evaluation context (no fetchFeatures to avoid cycles)
    _evaluationContext.globalContext.features = _context.features;
    // Clear stack context to avoid false cyclic prerequisite detection
    _evaluationContext.stackContext.evaluatedFeatures.clear();
    final result = ExperimentEvaluator().evaluateExperiment(
      _evaluationContext,
      experiment,
    );
    _context.stickyBucketAssignmentDocs =
        _evaluationContext.userContext.stickyBucketAssignmentDocs;
    fireSubscriptions(experiment, result);
    // Plugins are notified by [ExperimentEvaluator] itself, so that exposures
    // from feature flag rules are recorded too.
    return result;
  }

  Map<StickyAttributeKey, StickyAssignmentsDocument>
      getStickyBucketAssignmentDocs() {
    return _context.stickyBucketAssignmentDocs ?? {};
  }

  /// Replaces the Map of user attributes that are used to assign variations.
  ///
  /// Sticky bucket refresh runs in the background (fire-and-forget).
  /// If you use Sticky Bucketing and need to guarantee that assignments are
  /// loaded before evaluating experiments (e.g. after login or user switch),
  /// use [setAttributesAsync] instead.
  void setAttributes(Map<String, dynamic> attributes) {
    _context.attributes = attributes;
    _updateEvaluationContext();
    refreshStickyBucketService(null);
  }

  /// Async version of [setAttributes] that awaits sticky bucket refresh
  /// before returning. Use this when you rely on Sticky Bucketing and need
  /// assignments to be loaded before evaluating experiments:
  /// ```dart
  /// await sdk.setAttributesAsync(loginAttributes);
  /// final result = sdk.feature('my-experiment'); // sticky buckets guaranteed
  /// ```
  Future<void> setAttributesAsync(Map<String, dynamic> attributes) async {
    _context.attributes = attributes;
    _updateEvaluationContext();
    await refreshStickyBucketService(null);
  }

  /// Gets the current attribute overrides
  Map<String, dynamic> get attributeOverrides => _attributeOverrides;

  /// Replaces attribute overrides used during experiment evaluation.
  ///
  /// Sticky bucket refresh runs in the background (fire-and-forget).
  /// If you use Sticky Bucketing, use [setAttributeOverridesAsync] instead.
  void setAttributeOverrides(dynamic overrides) {
    _attributeOverrides = jsonDecode(overrides) as Map<String, dynamic>;
    _updateEvaluationContext();
    if (context.stickyBucketService != null) {
      refreshStickyBucketService(null);
    }
    refreshForRemoteEval();
  }

  /// Async version of [setAttributeOverrides] that awaits sticky bucket
  /// refresh before returning.
  Future<void> setAttributeOverridesAsync(dynamic overrides) async {
    _attributeOverrides = jsonDecode(overrides) as Map<String, dynamic>;
    _updateEvaluationContext();
    if (context.stickyBucketService != null) {
      await refreshStickyBucketService(null);
    }
    refreshForRemoteEval();
  }

  /// Sets the remote saved groups the user is in. A remote saved group keeps
  /// its members outside the payload, so the app resolves the user's groups
  /// (for example from its back end) and passes their ids here. Conditions read
  /// them as the `__gb_remoteGroupIds` attribute, over any value the attributes
  /// set for it. In remote-eval mode this triggers a fresh remote evaluation.
  ///
  /// Pass `null` while the groups are unresolved: rules that use remote groups
  /// then fail, including "not in group". Don't pass an empty list for that —
  /// it means "in no group", so "not in group" rules match.
  void setRemoteGroupIds(List<String>? remoteGroupIds) {
    _context.remoteGroupIds = remoteGroupIds;
    _updateEvaluationContext();
    refreshForRemoteEval();
  }

  /// The ids of the remote saved groups the user is in, or `null` while
  /// unresolved.
  List<String>? get remoteGroupIds => _context.remoteGroupIds;

  // Set once the missing-ids warning has been logged, so it isn't repeated on
  // every evaluation
  bool _warnedMissingRemoteGroupIds = false;

  /// Logs once when the payload has remote saved groups but the user has no
  /// remote group ids, since every rule using them will then fail. Logs no
  /// attribute values.
  void _warnIfRemoteGroupIdsMissing() {
    if (_warnedMissingRemoteGroupIds) return;
    // The cached flag first: a payload without remote groups is the common case
    if (!_context.hasRemoteSavedGroups ||
        _context.remoteGroupIds != null ||
        _context.attributes?[Constant.remoteGroupIdsAttribute] is List) {
      return;
    }
    _warnedMissingRemoteGroupIds = true;
    logger.w('The payload has remote saved groups, but the user has no remote '
        'group ids. Rules using them won\'t match. See setRemoteGroupIds.');
  }

  /// The setForcedFeatures method updates forced features
  void setForcedFeatures(List<dynamic> forcedFeatures) {
    _forcedFeatures = forcedFeatures;
    _updateEvaluationContext();
  }

  void setEncryptedFeatures(String encryptedString, String encryptionKey,
      [CryptoProtocol? subtle]) {
    CryptoProtocol crypto = subtle ?? Crypto();
    var features = crypto.getFeaturesFromEncryptedFeatures(
      encryptedString,
      encryptionKey,
    );

    if (features != null) {
      _context.features = features;
      _updateEvaluationContext();
      // New features may reference different hash/fallback attributes —
      // refresh sticky bucket docs so the next eval works against current
      // identifiers.
      refreshStickyBucketService(null);
    }
  }

  void setForcedVariations(Map<String, dynamic> forcedVariations) {
    _context.forcedVariation = forcedVariations;
    _updateEvaluationContext();
    // Forced variations are evaluated against sticky bucket assignments —
    // refresh so docs reflect the updated forced map.
    refreshStickyBucketService(null);
    refreshForRemoteEval();
  }

  @override
  Future<void> featuresAPIModelSuccessfully(FeaturedDataModel model) async {
    await refreshStickyBucketService(model);
  }

  Future<void> refreshStickyBucketService(FeaturedDataModel? data) async {
    if (context.stickyBucketService != null) {
      await GBUtils.refreshStickyBuckets(
        _context,
        data,
        _evaluationContext.userContext.attributes ?? {},
        _attributeOverrides,
        experiments: _evaluationContext.globalContext.experiments,
      );
      _updateEvaluationContext();
    }
  }

  Future<void> refreshForRemoteEval() async {
    if (!context.remoteEval) return;
    RemoteEvalModel payload = RemoteEvalModel(
      attributes: _evaluationContext.userContext.attributes ?? {},
      forcedFeatures: _forcedFeatures,
      forcedVariations:
          _evaluationContext.userContext.forcedVariationsMap ?? {},
    );

    await _featureViewModel.fetchFeatures(
      context.getRemoteEvalUrl(),
      remoteEval: context.remoteEval,
      payload: payload,
    );
  }

  /// The evalFeature method takes a single string argument, which is the unique identifier for the feature and returns a FeatureResult object.
  GBFeatureResult evalFeature(String id) {
    _warnIfRemoteGroupIdsMissing();
    // Sync features to evaluation context (no fetchFeatures to avoid cycles)
    _evaluationContext.globalContext.features = _context.features;
    // Clear stack context to avoid false cyclic prerequisite detection
    _evaluationContext.stackContext.evaluatedFeatures.clear();
    final result = FeatureEvaluator().evaluateFeature(_evaluationContext, id);
    _notifyFeatureEvaluated(id, result);
    _context.stickyBucketAssignmentDocs =
        _evaluationContext.userContext.stickyBucketAssignmentDocs;
    _reportFeatureUsage(id, result);
    return result;
  }

  void _notifyFeatureEvaluated(String id, GBFeatureResult result) {
    _pluginRegistry.onFeatureEvaluated(id, result, _context.attributes);
  }

  /// The isOn method takes a single string argument, which is the unique identifier for the feature and returns the feature state on/off
  bool isOn(String id) {
    return evalFeature(id).on;
  }

  @override
  void savedGroupsFetchFailed(
      {required GBError? error, required bool isRemote}) {
    _onInitializationFailure?.call(error);
    if (isRemote) {
      _refreshHandler?.call(false);
      _refreshHandlerV2?.call(false, error);
    }
  }

  @override
  void savedGroupsFetchedSuccessfully(
      {required SavedGroupsValues savedGroups, required bool isRemote}) {
    _context.savedGroups = savedGroups;
    _updateEvaluationContext();
    if (isRemote) {
      _refreshHandler?.call(true);
      _refreshHandlerV2?.call(true, null);
    }
  }
}

/// What was last reported for one feature: for which user, the value object
/// the read returned, and that value encoded as JSON (null when it would not
/// encode).
class _FeatureUsage {
  _FeatureUsage(this.identity, this.value, this.encoded);

  final String identity;
  dynamic value;
  final String? encoded;
}
