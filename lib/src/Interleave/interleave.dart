// Team-draft interleaving, ported from the reference SDK's interleave plugin
// (`@growthbook/growthbook` 2.0.0, `src/plugins/interleave.ts`) and
// growthbook-golang #124. `GrowthBookSDK.interleave` is the entry point; this
// file holds the logic that doesn't touch SDK state.

import 'dart:async';
import 'dart:math';

import 'package:growthbook_sdk_flutter/src/Interleave/interleave_types.dart';
import 'package:growthbook_sdk_flutter/src/Utils/gb_utils.dart';
import 'package:growthbook_sdk_flutter/src/Utils/js_json.dart';
import 'package:growthbook_sdk_flutter/src/Utils/logger.dart';

/// The prefix of the flag that gates an interleaving experiment.
const interleaveFeaturePrefix = r'$interleave:';

/// An interleaving experiment as the payload carries it under
/// `interleavings`, parsed leniently like the reference SDKs do: a field of
/// the wrong type is left empty, so such a definition fails the two-ranker
/// check and serves the fallback rather than failing.
class InterleavingDefinition {
  InterleavingDefinition._(
      this.trackingKey, this.hashAttribute, this.seed, this.variations);

  /// Null when [json] is not an object.
  static InterleavingDefinition? parse(Object? json) {
    if (json is! Map) return null;
    final variations = json['variations'];
    return InterleavingDefinition._(
      _string(json['trackingKey']),
      _string(json['hashAttribute']),
      _string(json['seed']),
      variations is List
          ? [
              for (final variation in variations)
                GBInterleaveRanker(
                  key: variation is Map ? _string(variation['key']) : '',
                  config: variation is Map ? _config(variation['config']) : {},
                ),
            ]
          : const [],
    );
  }

  final String trackingKey;
  final String hashAttribute;
  final String seed;

  /// The rankers, the control first. Interleaving needs exactly two.
  final List<GBInterleaveRanker> variations;

  static String _string(Object? value) => value is String ? value : '';

  /// A copy, so neither `getList` nor a caller of the ranker accessors can
  /// change the payload's definition. Anything but an object reads as an
  /// empty config.
  static Map<String, dynamic> _config(Object? value) =>
      value is Map ? _deepCopy(value) as Map<String, dynamic> : {};

  static Object? _deepCopy(Object? value) {
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _deepCopy(entry.value),
      };
    }
    if (value is List) return [for (final item in value) _deepCopy(item)];
    return value;
  }
}

/// One item of a drafted list: the ranker it came from and its index in that
/// ranker's list.
class DraftPick {
  const DraftPick(this.ranker, this.index, {required this.competitive});

  final int ranker;
  final int index;
  final bool competitive;
}

/// Team-draft interleaving over the two rankers' item ids, as the reference
/// SDK drafts.
///
/// Each round, [firstPicker] says which ranker (0 or 1) picks first; each
/// ranker then takes its highest-ranked item not already placed. A shared top
/// is placed once as a non-competitive tie, so the two items placed in a
/// competitive round are always distinct. Once one ranker runs out, the
/// other's remainder is placed as non-competitive. [maxItems] caps the list; a
/// round places two items, so a single slot an earlier tie left is filled
/// non-competitively.
List<DraftPick> teamDraft(
  List<List<String>> ids,
  int Function(int round) firstPicker, {
  int? maxItems,
}) {
  final picks = <DraftPick>[];
  final taken = <String>{};
  final cursors = [0, 0];

  int? next(int ranker) {
    final list = ids[ranker];
    var c = cursors[ranker];
    while (c < list.length && taken.contains(list[c])) {
      c++;
    }
    cursors[ranker] = c;
    return c < list.length ? c : null;
  }

  void place(int ranker, int index, {required bool competitive}) {
    taken.add(ids[ranker][index]);
    picks.add(DraftPick(ranker, index, competitive: competitive));
  }

  bool capped(int count) => maxItems != null && picks.length + count > maxItems;

  for (var round = 0;; round++) {
    final first = firstPicker(round);
    final second = 1 - first;
    final firstIndex = next(first);
    final secondIndex = next(second);

    if (firstIndex != null && secondIndex != null) {
      if (ids[first][firstIndex] == ids[second][secondIndex]) {
        if (capped(1)) break;
        place(first, firstIndex, competitive: false);
        continue;
      }
      if (capped(2)) {
        // An earlier tie can leave a single slot. Filling it beats returning a
        // short list, and non-competitive keeps the fill out of the analysis
        if (!capped(1)) place(first, firstIndex, competitive: false);
        break;
      }
      place(first, firstIndex, competitive: true);
      place(second, secondIndex, competitive: true);
      continue;
    }

    // One ranker is out of items; the other's remainder isn't competitive
    if (firstIndex == null && secondIndex == null) break;
    if (capped(1)) break;
    if (firstIndex != null) {
      place(first, firstIndex, competitive: false);
    } else {
      place(second, secondIndex!, competitive: false);
    }
  }
  return picks;
}

/// Which ranker picks first in [round]: one hash per round, split at the
/// midpoint. Hash v2 buckets into 10000, so this is a fair coin.
int interleaveFirstPicker(String seed, String rankingId, int round) =>
    (GBUtils.hash(seed: seed, value: '$rankingId:$round', version: 2) ?? 0) <
            0.5
        ? 0
        : 1;

/// The id of an item that carries its own, as the reference SDK reads it:
/// strings and numbers are their own ids, and a map uses its `id` entry.
/// Empty for anything else (a class of the app's, a bool), which then needs
/// `getItemId`.
///
/// Integers keep every digit, unlike in JS: an id past 2^53 is exact on the
/// VM, and rounding it through a double would give two products one id, and
/// an exposure an id the app never logs.
String defaultInterleaveItemId(Object? item) {
  if (item is String) return item;
  if (item is num) return _numberId(item);
  if (item is Map) {
    final id = item['id'];
    if (id == null) return '';
    if (id is num) return _numberId(id);
    return jsString(id);
  }
  return '';
}

String _numberId(num value) =>
    value is int ? value.toString() : jsNumberToString(value);

/// A hash attribute's value as the exposure records it (JS `String(value)`),
/// or null when it is missing or falsy (null, false, 0, NaN and ""), as the
/// reference SDK tests it.
String? interleaveHashValue(Object? value) =>
    jsTruthy(value) ? jsString(value) : null;

/// JS truthiness of a JSON value.
bool jsTruthy(Object? value) {
  if (value == null) return false;
  if (value is bool) return value;
  if (value is num) return value != 0 && !value.isNaN;
  if (value is String) return value.isNotEmpty;
  return true;
}

/// JS `String(value)` of a JSON value. Integers keep every digit, as in
/// [defaultInterleaveItemId].
String jsString(Object? value) {
  if (value == null) return 'null';
  if (value is String) return value;
  if (value is int) return value.toString();
  if (value is num) return jsNumberToString(value);
  if (value is bool) return value.toString();
  if (value is Map) return '[object Object]';
  // Array elements that are null print as empty
  if (value is List) {
    return value.map((item) => item == null ? '' : jsString(item)).join(',');
  }
  return value.toString();
}

/// A random version 4 UUID, lower-cased as the reference SDK generates them.
String generateRankingId([Random? random]) {
  final rng = random ?? Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// What `interleave` decided from the SDK's state when it was called: serve
/// one list, or draft both. Decided before any `getList` runs, so a payload
/// update while the rankers fetch can't pair a definition with another
/// payload's `$interleave:` flag.
sealed class InterleavePlan {
  const InterleavePlan();
}

class ServePlan extends InterleavePlan {
  const ServePlan(this.config, this.variation, this.reason);

  final Map<String, dynamic> config;
  final String? variation;
  final GBInterleaveReason reason;
}

class DraftPlan extends InterleavePlan {
  const DraftPlan(this.key, this.definition, this.hashValue, this.report);

  final String key;
  final InterleavingDefinition definition;
  final String hashValue;

  /// Reports a drafted impression to the exposure handler and the plugins.
  final void Function(GBInterleaveExposure exposure) report;
}

/// One `interleave` call: its options, resolved, and the steps that don't
/// touch SDK state.
class InterleaveCall<T> {
  InterleaveCall({
    required String? rankingId,
    required int? maxItems,
    required String Function(T item)? getItemId,
    required this.getList,
  })  : rankingId = rankingId ?? generateRankingId(),
        maxItems = _checkMaxItems(maxItems),
        getItemId = getItemId ?? defaultInterleaveItemId;

  final String rankingId;
  final int? maxItems;
  final String Function(T item) getItemId;
  final FutureOr<List<T>> Function(Map<String, dynamic> config) getList;

  static int? _checkMaxItems(int? maxItems) {
    if (maxItems != null && maxItems < 0) {
      logger.e('interleave: maxItems must not be negative; '
          'treating $maxItems as 0');
      return 0;
    }
    return maxItems;
  }

  Future<GBInterleaveResult<T>> run(InterleavePlan plan) async {
    switch (plan) {
      case ServePlan(:final config, :final variation, :final reason):
        return _notInterleaved(await getList(config), variation, reason);
      case DraftPlan():
        return _draft(plan);
    }
  }

  /// [maxItems] caps every list `interleave` returns, not just the drafted
  /// one.
  List<T> _cap(List<T> items) {
    final max = maxItems;
    return max == null || items.length <= max ? items : items.sublist(0, max);
  }

  GBInterleaveResult<T> _notInterleaved(
          List<T> items, String? variation, GBInterleaveReason reason) =>
      GBInterleaveResult(
        result: _cap(items),
        inExperiment: false,
        variation: variation,
        reason: reason,
        rankingId: rankingId,
        trackingProps: const {},
      );

  /// Fetches both rankers' lists at once and drafts them, or serves the
  /// control's when the second ranker failed or an item has no id.
  Future<GBInterleaveResult<T>> _draft(DraftPlan plan) async {
    final variations = plan.definition.variations;
    final settled = await Future.wait([
      _settle(variations[0].config),
      _settle(variations[1].config),
    ]);
    final control = settled[0];
    final treatment = settled[1];
    // The first ranker is the default, so without its list there is nothing
    // to serve and the error belongs to the caller
    if (control.error != null) {
      Error.throwWithStackTrace(control.error!, control.stackTrace!);
    }
    if (treatment.error != null) {
      // A broken ranker shouldn't take the other one's list down with it. The
      // error's type only: its message is the caller's and may carry the
      // query or other user data.
      logger.e("interleave: ranker '${variations[1].key}' of '${plan.key}' "
          "failed (${treatment.error.runtimeType}), "
          "serving '${variations[0].key}'");
      return _notInterleaved(
          control.items!, variations[0].key, GBInterleaveReason.rankerFailed);
    }

    final lists = [control.items!, treatment.items!];
    final ids = [
      for (final list in lists) [for (final item in list) getItemId(item)],
    ];
    if (ids.any((list) => list.any((id) => id.isEmpty))) {
      logger.e("interleave: every item of '${plan.key}' needs an id, "
          'pass getItemId');
      return _notInterleaved(
          lists[0], variations[0].key, GBInterleaveReason.noItemId);
    }

    final seed = plan.definition.seed;
    final picks = teamDraft(
      ids,
      (round) => interleaveFirstPicker(seed, rankingId, round),
      maxItems: maxItems,
    );

    final items = [for (final pick in picks) lists[pick.ranker][pick.index]];
    final meta = [
      for (var position = 0; position < picks.length; position++)
        GBInterleavedItem(
          itemId: ids[picks[position].ranker][picks[position].index],
          variation: variations[picks[position].ranker].key,
          position: position,
          competitive: picks[position].competitive,
        ),
    ];
    plan.report(GBInterleaveExposure(
      timestamp: DateTime.now(),
      experimentId: plan.definition.trackingKey,
      rankingId: rankingId,
      hashAttribute: plan.definition.hashAttribute,
      hashValue: plan.hashValue,
      items: meta,
    ));
    return GBInterleaveResult(
      result: items,
      inExperiment: true,
      rankingId: rankingId,
      trackingProps: {
        'experiment_id': plan.definition.trackingKey,
        'ranking_id': rankingId,
      },
    );
  }

  /// One ranker's list or what it failed with, a synchronous throw included.
  Future<_Settled<T>> _settle(Map<String, dynamic> config) async {
    try {
      return _Settled(items: await getList(config));
    } catch (error, stackTrace) {
      return _Settled(error: error, stackTrace: stackTrace);
    }
  }
}

class _Settled<T> {
  _Settled({this.items, this.error, this.stackTrace});

  final List<T>? items;
  final Object? error;
  final StackTrace? stackTrace;
}
