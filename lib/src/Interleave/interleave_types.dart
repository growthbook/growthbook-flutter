import 'dart:async';

/// Receives every impression [GrowthBookSDK.interleave] drafts. Registered
/// with [GBSDKBuilderApp.setInterleaveExposureHandler]. May be async: it is
/// not awaited, and what it throws is logged.
typedef GBInterleaveExposureHandler = FutureOr<void> Function(
    GBInterleaveExposure exposure);

/// Why [GrowthBookSDK.interleave] served one ranker's list instead of
/// interleaving.
enum GBInterleaveReason {
  /// The call passed `enabled: false`, or the SDK is disabled or in QA mode.
  disabled,

  /// The experiment is not in the payload or doesn't have two rankers. Check
  /// the key, that the payload has loaded and that the SDK connection
  /// supports interleaving.
  noExperiment,

  /// The experiment's targeting or coverage excludes the user, or its
  /// `$interleave:` flag is missing or names a ranker to serve.
  notTargeted,

  /// The user has no value for the experiment's hash attribute.
  noHashAttribute,

  /// The second ranker's list could not be fetched.
  rankerFailed,

  /// An item has an empty id.
  noItemId,
}

/// One ranker of an interleaving experiment: its key, reported on exposures,
/// and its config as authored in GrowthBook, handed as-is to the caller's
/// `getList`.
class GBInterleaveRanker {
  const GBInterleaveRanker({required this.key, required this.config});

  final String key;
  final Map<String, dynamic> config;
}

/// One item of an interleaved list.
class GBInterleavedItem {
  const GBInterleavedItem({
    required this.itemId,
    required this.variation,
    required this.position,
    required this.competitive,
  });

  final String itemId;

  /// The key of the ranker that drafted the item. Arbitrary for a tie, since
  /// both rankers picked it; the supplying ranker for an item left after one
  /// ranker ran out, or a `maxItems` fill.
  final String variation;

  /// The item's 0-based index in the list.
  final int position;

  /// False for ties, leftovers and fills. The analysis only counts
  /// competitive items.
  final bool competitive;

  Map<String, dynamic> toJson() => {
        'itemId': itemId,
        'variation': variation,
        'position': position,
        'competitive': competitive,
      };
}

/// One interleaved impression, reported once per [GrowthBookSDK.interleave]
/// call that drafted.
class GBInterleaveExposure {
  const GBInterleaveExposure({
    required this.timestamp,
    required this.experimentId,
    required this.rankingId,
    required this.hashAttribute,
    required this.hashValue,
    required this.items,
  });

  /// The name the exposure is logged under to plugins, as in the other
  /// GrowthBook SDKs.
  static const eventName = 'Interleave Exposure';

  final DateTime timestamp;

  /// The interleaving's tracking key, which the analysis joins clicks on.
  final String experimentId;
  final String rankingId;
  final String hashAttribute;
  final String hashValue;
  final List<GBInterleavedItem> items;

  /// The exposure as event properties, under the keys the other GrowthBook
  /// SDKs use. The timestamp is in milliseconds since the epoch.
  Map<String, dynamic> toJson() => {
        'timestamp': timestamp.millisecondsSinceEpoch,
        'experimentId': experimentId,
        'rankingId': rankingId,
        'hashAttribute': hashAttribute,
        'hashValue': hashValue,
        'items': [for (final item in items) item.toJson()],
      };
}

/// The outcome of a [GrowthBookSDK.interleave] call.
class GBInterleaveResult<T> {
  const GBInterleaveResult({
    required this.result,
    required this.inExperiment,
    required this.rankingId,
    required this.trackingProps,
    this.variation,
    this.reason,
  });

  /// The list to show, in order. Don't re-sort or filter it: the recorded
  /// positions would no longer match.
  final List<T> result;

  /// True when [result] was drafted from both rankers.
  final bool inExperiment;

  /// The key of the ranker whose list was served when not interleaved. Null
  /// when interleaved, or when the fallback config was used.
  final String? variation;

  /// Why [result] was not interleaved. Null when it was.
  final GBInterleaveReason? reason;

  final String rankingId;

  /// `experiment_id` and `ranking_id`, to send with engagement events on the
  /// list. Empty when the list was not interleaved.
  final Map<String, String> trackingProps;

  /// The properties to log with an engagement event on one item of the list,
  /// e.g. a click: the item's id and, when the list was interleaved, the
  /// experiment and ranking ids the analysis joins on.
  ///
  /// ```dart
  /// sdk.logEvent('Product Clicked', result.eventProperties(product.id));
  /// ```
  Map<String, dynamic> eventProperties(String itemId) =>
      {...trackingProps, 'item_id': itemId};
}
