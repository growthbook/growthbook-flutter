import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Network/sse_scope.dart';
import 'package:growthbook_sdk_flutter/src/Evaluator/experiment_helper.dart';
import 'package:growthbook_sdk_flutter/src/Interleave/interleave.dart';
import 'package:growthbook_sdk_flutter/src/Model/remote_eval_model.dart';
import 'package:growthbook_sdk_flutter/src/MultiUserMode/Model/evaluation_context.dart';
import 'package:growthbook_sdk_flutter/src/Utils/crypto.dart';
import 'package:growthbook_sdk_flutter/src/Utils/logger.dart';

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
  GBInterleaveExposureHandler? _interleaveExposureHandler;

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
        interleaveExposureHandler: _interleaveExposureHandler,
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

  /// Registers a handler for every impression [GrowthBookSDK.interleave]
  /// drafts, with no de-duplication. Record these exposures for the
  /// interleaving analysis.
  ///
  /// The same impressions also reach plugins as a
  /// [GBInterleaveExposure.eventName] event, which the built-in tracking
  /// plugin records, so set this only if you want the typed exposure.
  GBSDKBuilderApp setInterleaveExposureHandler(
      GBInterleaveExposureHandler handler) {
    _interleaveExposureHandler = handler;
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
    GBInterleaveExposureHandler? interleaveExposureHandler,
    required int ttlSeconds,
  })  : _context = context,
        _evaluationContext =
            evaluationContext ?? GBUtils.initializeEvalContext(context, null),
        _onInitializationFailure = onInitializationFailure,
        _refreshHandler = refreshHandler,
        _refreshHandlerV2 = refreshHandlerV2,
        _baseClient = client ?? DioClient(),
        _pluginRegistry = pluginRegistry ?? PluginRegistry.empty,
        _interleaveExposureHandler = interleaveExposureHandler,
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
        ttlSeconds: ttlSeconds,
        onInterleavings: (interleavings) => _interleavings = interleavings);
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

  final GBInterleaveExposureHandler? _interleaveExposureHandler;

  /// The payload's interleaving definitions, keyed by experiment key.
  /// Evaluation doesn't read them; [interleave] does.
  Map<String, dynamic>? _interleavings;

  /// Set once the warning that interleave exposures go nowhere is logged.
  bool _warnedNoInterleaveConsumer = false;

  /// Set once the warning that remote evaluation can't interleave is logged.
  bool _warnedInterleaveRemoteEval = false;

  /// Exposures this instance has already reported. Outlives every evaluation
  /// context rebuild, so an attribute update does not re-report them.
  final ExperimentHelper _experimentHelper = ExperimentHelper();

  List<dynamic> _forcedFeatures;

  Map<String, dynamic> _attributeOverrides;

  List<ExperimentRunCallback> subscriptions = [];

  Map<String, AssignedExperiment> assigned = {};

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
  void logEvent(String eventName, [Map<String, dynamic>? properties]) {
    _pluginRegistry.logEvent(eventName, properties, _context.attributes);
  }

  /// Merges the lists of an interleaving experiment's two rankers into one
  /// with team-draft interleaving, and reports the impression to the handler
  /// set with [GBSDKBuilderApp.setInterleaveExposureHandler] and, as a
  /// [GBInterleaveExposure.eventName] event, to the plugins. The same payload
  /// and [rankingId] always give the same order.
  ///
  /// [getList] is called with each ranker's config as authored in
  /// GrowthBook, for both rankers at once.
  ///
  /// The list is not interleaved, and nothing is reported, when the
  /// experiment is not in the payload, its targeting excludes the user, the
  /// user has no value for its hash attribute, the SDK is disabled or in QA
  /// mode, [enabled] is false, the second ranker fails or an item has no id.
  /// One ranker's list is served then, and [GBInterleaveResult.reason] says
  /// why: the first ranker's, the one the experiment's `$interleave:` flag
  /// names, or [fallbackConfig]'s when the experiment is not in the payload.
  ///
  /// Fails with what [getList] fails with for the list being served, which
  /// for an interleaved call is the first ranker's: it is the default, so
  /// nothing is left to serve without it. The second ranker's call is
  /// awaited first.
  ///
  /// - [key]: the interleaving experiment's key.
  /// - [fallbackConfig]: the config [getList] gets when the experiment is not
  ///   in the payload, e.g. before it starts or after it stops.
  /// - [rankingId]: one id per query or impression. It seeds the draft, so
  ///   reusing it, e.g. across pages, replays the same list. Defaults to a
  ///   random UUID.
  /// - [enabled]: false skips interleaving for this call, e.g. for a sort the
  ///   user selected, and serves the first ranker's list.
  /// - [maxItems]: caps the returned list; null for no cap.
  /// - [getItemId]: an item's id, which must not be empty. Defaults to the
  ///   item itself for strings and numbers, and the `id` entry of a map.
  ///
  /// ```dart
  /// final result = await sdk.interleave<Product>(
  ///   key: 'search-ranking',
  ///   fallbackConfig: {'algorithm': 'v1'},
  ///   getItemId: (product) => product.id,
  ///   getList: (config) => rankingService.rank(query, config['algorithm']),
  /// );
  /// ```
  Future<GBInterleaveResult<T>> interleave<T>({
    required String key,
    required Map<String, dynamic> fallbackConfig,
    required FutureOr<List<T>> Function(Map<String, dynamic> config) getList,
    String? rankingId,
    bool enabled = true,
    int? maxItems,
    String Function(T item)? getItemId,
  }) {
    final call = InterleaveCall<T>(
      rankingId: rankingId,
      maxItems: maxItems,
      getItemId: getItemId,
      getList: getList,
    );
    return call.run(_interleavePlan(key, fallbackConfig, enabled: enabled));
  }

  /// Decides, before any ranker runs, whether to draft or which list to
  /// serve.
  InterleavePlan _interleavePlan(
      String key, Map<String, dynamic> fallbackConfig,
      {required bool enabled}) {
    final definition = InterleavingDefinition.parse(_interleavings?[key]);
    final variations = definition?.variations ?? const <GBInterleaveRanker>[];

    InterleavePlan serve(
            GBInterleaveRanker? ranker, GBInterleaveReason reason) =>
        ServePlan(ranker?.config ?? fallbackConfig, ranker?.key, reason);

    if (!enabled || _context.enabled == false || _context.qaMode) {
      return serve(variations.isEmpty ? null : variations[0],
          GBInterleaveReason.disabled);
    }
    if (definition == null || variations.length != 2) {
      if (_context.remoteEval &&
          _interleavings == null &&
          !_warnedInterleaveRemoteEval) {
        _warnedInterleaveRemoteEval = true;
        logger.w('Interleaving is not supported with remote evaluation, '
            'whose replies carry no interleaving definitions: interleave() '
            'serves one ranker.');
      }
      return serve(null, GBInterleaveReason.noExperiment);
    }

    // Evaluated like any other feature, so its targeting and coverage apply
    // and it is reported as feature usage, as in the reference SDK
    final flag = evalFeature('$interleaveFeaturePrefix$key').value;
    final hashValue = interleaveHashValue(
        _evaluationContext.userContext.attributes?[definition.hashAttribute]);

    if (flag is! Map || !jsTruthy(flag['interleave'])) {
      // Without the hash attribute the flag's rule is skipped too, and the
      // missing attribute is the cause worth reporting
      final reason = hashValue == null
          ? GBInterleaveReason.noHashAttribute
          : GBInterleaveReason.notTargeted;
      // A flag that isn't interleaving serves its value, a ranker's key
      if (flag is String) {
        final named = variations.where((ranker) => ranker.key == flag);
        return serve(named.isEmpty ? null : named.first, reason);
      }
      return serve(variations[0], reason);
    }
    if (hashValue == null) {
      return serve(variations[0], GBInterleaveReason.noHashAttribute);
    }

    final handler = _interleaveExposureHandler;
    if (handler == null &&
        _pluginRegistry.isEmpty &&
        !_warnedNoInterleaveConsumer) {
      _warnedNoInterleaveConsumer = true;
      logger.w('Interleave exposures are not being recorded: set '
          'setInterleaveExposureHandler or add a tracking plugin.');
    }
    // The attributes the user was drafted with, should they change while the
    // rankers fetch
    final attributes = _context.attributes;
    return DraftPlan(key, definition, hashValue, (exposure) {
      // Exposure reporting must never break serving
      if (handler != null) {
        void failed(Object e) =>
            logger.e('Interleave exposure handler failed: ${e.runtimeType}');
        try {
          final pending = handler(exposure);
          if (pending is Future) pending.catchError(failed);
        } catch (e) {
          failed(e);
        }
      }
      _pluginRegistry.logEvent(
          GBInterleaveExposure.eventName, exposure.toJson(), attributes);
    });
  }

  /// The rankers of every interleaving experiment in the payload, keyed by
  /// experiment key, with the control ranker first.
  ///
  /// For pre-computing rankings, e.g. in a background job, with no user to
  /// call [interleave] for. Nothing is evaluated and nothing is reported:
  /// these are every ranker that could be served to someone, not what a given
  /// user gets. An experiment is left out when it doesn't have exactly two
  /// rankers or its `$interleave:` flag isn't in the payload, since it can't
  /// be interleaved then. Empty until a payload has loaded.
  Map<String, List<GBInterleaveRanker>> getInterleaveRankers() {
    return {
      for (final key in _interleavings?.keys ?? const <String>[])
        if (_activeRankers(key) case final rankers?) key: rankers,
    };
  }

  /// The rankers of one interleaving experiment, as [getInterleaveRankers]
  /// returns them; empty when it has none.
  List<GBInterleaveRanker> getInterleaveRankersForKey(String key) =>
      _activeRankers(key) ?? [];

  List<GBInterleaveRanker>? _activeRankers(String key) {
    // interleave() only drafts when the flag is in the payload, so a
    // definition that outlived its flag would only ever serve the first
    // ranker
    if (!_context.features.containsKey('$interleaveFeaturePrefix$key')) {
      return null;
    }
    final variations =
        InterleavingDefinition.parse(_interleavings?[key])?.variations;
    return variations != null && variations.length == 2 ? variations : null;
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
  Future<void> dispose() {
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
    subscriptions.add(callback);
    return () {
      subscriptions.remove(callback);
    };
  }

  void clearSubscriptions() {
    subscriptions.clear();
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
