import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Cache/caching_manager.dart';
import 'package:growthbook_sdk_flutter/src/Model/remote_eval_model.dart';
import 'package:growthbook_sdk_flutter/src/Utils/crypto.dart';
import 'package:growthbook_sdk_flutter/src/Utils/feature_url_builder.dart';

import 'gb_features_converter.dart';

class FeatureViewModel {
  FeatureViewModel({
    required this.delegate,
    required this.source,
    required this.encryptionKey,
    this.backgroundSync,
    this.ttlSeconds = 60,
    void Function(Map<String, dynamic>? interleavings)? onInterleavings,
  }) : _onInterleavings = onInterleavings ?? _ignoreInterleavings;

  final FeaturesFlowDelegate delegate;
  final FeatureDataSource source;
  final String encryptionKey;
  final bool? backgroundSync;
  final int ttlSeconds;
  int? _expiresAt;

  /// Receives a payload's interleaving definitions, or null when a payload
  /// came without any. A callback rather than a [FeaturesFlowDelegate]
  /// method, so the apps that implement that interface keep compiling.
  final void Function(Map<String, dynamic>? interleavings) _onInterleavings;

  static void _ignoreInterleavings(Map<String, dynamic>? interleavings) {}

  final CachingManager manager = CachingManager();
  final utf8Encoder = const Utf8Encoder();
  final utf8Decoder = const Utf8Decoder();

  Completer<void>? _ongoingFetch;

  Future<void> connectBackgroundSync() async {
    await source.fetchFeatures(
      featureRefreshStrategy: FeatureRefreshStrategy.SERVER_SENT_EVENTS,
      (data) async {
        await prepareFeaturesData(data);
      },
      (e, s) => delegate.featuresFetchFailed(
        error: GBError(error: e, stackTrace: s.toString()),
        isRemote: true,
      ),
    );
  }

  Future<void> fetchFeatures(String? apiUrl,
      {bool remoteEval = false, RemoteEvalModel? payload}) async {
    // If there's already an ongoing request — wait for it to complete
    if (_ongoingFetch != null) {
      log('Fetch already in progress, waiting for completion.');
      return _ongoingFetch!.future;
    }

    final completer = Completer<void>();
    _ongoingFetch = completer;

    try {
      if (remoteEval && apiUrl != null) {
        final receivedData =
            await manager.getContent(fileName: Constant.featureCache);

        if (receivedData != null) {
          final featureMap = _fetchCachedFeatures(receivedData);
          if (featureMap != null) {
            delegate.featuresFetchedSuccessfully(
              gbFeatures: featureMap,
              isRemote: false,
            );
          }
        }

        await _fetchRemoteEval(apiUrl, payload);
      } else {
        final receivedData =
            await manager.getContent(fileName: Constant.featureCache);

        // Read before anything is applied, so a payload that arrives while
        // this reads can't be overwritten by the cache
        final cachedInterleavings = await _readCachedInterleavings();
        final featureMap =
            receivedData != null ? _fetchCachedFeatures(receivedData) : null;

        if (featureMap != null) {
          _onInterleavings(cachedInterleavings);
          delegate.featuresFetchedSuccessfully(
            gbFeatures: featureMap,
            isRemote: false,
          );
        }

        // If cache is missing, corrupt, or expired, fetch fresh data from network
        if (featureMap == null || isCacheExpired()) {
          await _fetchFromNetwork(hasCachedFeatures: featureMap != null);
        }
      }

      completer.complete();
    } catch (e, s) {
      completer.completeError(e, s);
      delegate.featuresFetchFailed(
        error: GBError(error: e, stackTrace: s.toString()),
        isRemote: true,
      );
    } finally {
      _ongoingFetch = null;
    }
  }

  Future<void> _fetchFromNetwork({bool hasCachedFeatures = false}) async {
    // null = no callback invoked (304 Not Modified), true = success, false = error
    bool? success;
    try {
      await source.fetchFeatures(
        (data) async {
          success = await _handleSuccess(data);
        },
        (e, s) {
          success = false;
          delegate.featuresFetchFailed(
            error: GBError(error: e, stackTrace: s.toString()),
            isRemote: true,
          );
        },
      );
    } catch (e) {
      success = false;
    }
    // Refresh TTL on success or 304 Not Modified (null means server confirmed cache is still valid)
    if (success != false) {
      refreshExpiresAt();
    }
    // Only notify delegate of 304 if there was a valid cached payload to confirm.
    // Without an existing cache, 304 is meaningless — callers must not treat it as success.
    if (success == null && hasCachedFeatures) {
      delegate.featuresNotModified();
    }
  }

  Future<void> _fetchRemoteEval(String apiUrl, RemoteEvalModel? payload) async {
    bool success = false;
    try {
      await source.fetchRemoteEval(
        apiUrl: apiUrl,
        params: payload,
        onSuccess: (data) async {
          success = await prepareFeaturesData(data, isRemoteEval: true);
        },
        onError: (e, s) {
          success = false;
          log('Remote Eval Error: $e');
          delegate.featuresFetchFailed(
            error: GBError(error: e, stackTrace: s.toString()),
            isRemote: true,
          );
        },
      );
    } catch (e) {
      success = false;
    }
    if (success) {
      refreshExpiresAt();
    }
  }

  Future<bool> _handleSuccess(FeaturedDataModel data) async {
    // Use prepareFeaturesData to handle both encrypted and non-encrypted responses.
    // When encryption is enabled, the API returns data.encryptedFeatures (not data.features).
    return await prepareFeaturesData(data);
  }

  Map<String, GBFeature>? _fetchCachedFeatures(Uint8List receivedData) {
    if (receivedData.isEmpty) return null;

    try {
      final receivedDataJson = utf8Decoder.convert(receivedData);
      if (receivedDataJson.trim().isEmpty) return null;

      final receiveFeatureJsonMap =
          jsonDecode(receivedDataJson) as Map<String, dynamic>;

      if (encryptionKey.isNotEmpty) {
        const converter = GBFeaturesConverter();
        return converter.fromJson(receiveFeatureJsonMap);
      } else {
        return FeaturedDataModel.fromJson(receiveFeatureJsonMap).features ?? {};
      }
    } catch (e, s) {
      log('Failed to parse cached features, clearing corrupt cache: $e');
      manager.removeContent(fileName: Constant.featureCache);
      handleException(e, s);
      return null;
    }
  }

  /// Applies a payload. [isRemoteEval] marks a remote-evaluation reply,
  /// which carries only features and experiments (proxy-eval), so a section
  /// it lacks says nothing about the payload's.
  Future<bool> prepareFeaturesData(FeaturedDataModel data,
      {bool isRemoteEval = false}) async {
    try {
      // If both features and encryptedFeatures are null, log JSON as null
      if (data.features == null && data.encryptedFeatures == null) {
        log("JSON is null.");
        return false;
      } else {
        return await handleValidFeatures(data, isRemoteEval: isRemoteEval);
      }
    } catch (e, s) {
      handleException(e, s);
      return false;
    }
  }

  Future<bool> handleValidFeatures(FeaturedDataModel data,
      {bool isRemoteEval = false}) async {
    if (data.features != null && data.encryptedFeatures == null) {
      // Handle non-encrypted features
      await delegate.featuresAPIModelSuccessfully(data);
      _applyInterleavings(data, isRemoteEval: isRemoteEval);
      delegate.featuresFetchedSuccessfully(
        gbFeatures: data.features!,
        isRemote: true,
      );
      final featureData = utf8Encoder.convert(jsonEncode(data));
      manager.putData(
        fileName: Constant.featureCache,
        content: Uint8List.fromList(featureData),
      );

      if (data.savedGroups != null) {
        // Handle saved groups
        delegate.savedGroupsFetchedSuccessfully(
          savedGroups: data.savedGroups!,
          isRemote: true,
        );
        final savedGroupsData =
            utf8Encoder.convert(jsonEncode(data.savedGroups));
        manager.putData(
          fileName: Constant.savedGroupsCache,
          content: Uint8List.fromList(savedGroupsData),
        );
      }
      return true;
    } else {
      // Handle encrypted features/savedGroups if available
      var isHandleEncryptedFeatures = false;
      var isHandleEncryptedSavedGroups = true;

      if (data.encryptedFeatures != null) {
        isHandleEncryptedFeatures = _handleEncryptedFeatures(
          data.encryptedFeatures!,
          beforeApplying: () =>
              _applyInterleavings(data, isRemoteEval: isRemoteEval),
        );
      }

      if (data.encryptedSavedGroups != null) {
        isHandleEncryptedSavedGroups =
            handleEncryptedSavedGroups(data.encryptedSavedGroups!);
      }
      return isHandleEncryptedFeatures && isHandleEncryptedSavedGroups;
    }
  }

  bool handleEncryptedFeatures(String encryptedFeatures) =>
      _handleEncryptedFeatures(encryptedFeatures);

  /// [beforeApplying] runs once the features have decrypted and before they
  /// are applied, so what arrived with them is applied with them or not at
  /// all.
  bool _handleEncryptedFeatures(String encryptedFeatures,
      {void Function()? beforeApplying}) {
    if (encryptedFeatures.isEmpty) {
      logError("Failed to parse encrypted data.");
      return false;
    }

    if (encryptionKey.isEmpty) {
      logError("Encryption key is missing.");
      return false;
    }

    try {
      final crypto = Crypto();
      final extractedFeatures = crypto.getFeaturesFromEncryptedFeatures(
        encryptedFeatures,
        encryptionKey,
      );

      if (extractedFeatures != null) {
        beforeApplying?.call();
        delegate.featuresFetchedSuccessfully(
            gbFeatures: extractedFeatures, isRemote: true);
        final featureData = utf8Encoder.convert(jsonEncode(extractedFeatures));
        manager.putData(
          fileName: Constant.featureCache,
          content: Uint8List.fromList(featureData),
        );
        return true;
      } else {
        logError("Failed to extract features from encrypted string.");
        return false;
      }
    } catch (e, s) {
      delegate.featuresFetchFailed(
        error: GBError(error: e, stackTrace: s.toString()),
        isRemote: true,
      );
      return false;
    }
  }

  bool handleEncryptedSavedGroups(String encryptedSavedGroups) {
    if (encryptedSavedGroups.isEmpty) {
      logError("Failed to parse encrypted data.");
      return false;
    }

    if (encryptionKey.isEmpty) {
      logError("Encryption key is missing.");
      return false;
    }

    try {
      final crypto = Crypto();
      final extractedSavedGroups = crypto.getSavedGroupsFromEncryptedFeatures(
        encryptedSavedGroups,
        encryptionKey,
      );

      if (extractedSavedGroups != null) {
        delegate.savedGroupsFetchedSuccessfully(
            savedGroups: extractedSavedGroups, isRemote: true);
        final savedGroupsData =
            utf8Encoder.convert(jsonEncode(extractedSavedGroups));
        manager.putData(
          fileName: Constant.savedGroupsCache,
          content: Uint8List.fromList(savedGroupsData),
        );
        return true;
      } else {
        logError("Failed to extract savedGroups from encrypted string.");
        return false;
      }
    } catch (e, s) {
      delegate.savedGroupsFetchFailed(
        error: GBError(error: e, stackTrace: s.toString()),
        isRemote: false,
      );
      return false;
    }
  }

  /// Applies and caches the payload's interleaving definitions. Called just
  /// before its features are applied, so a refresh handler sees both.
  ///
  /// A payload without them clears them, so a stopped experiment stops being
  /// drafted, except a remote-evaluation reply, which never carries them
  /// (proxy-eval returns features and experiments only). Encrypted ones that
  /// can't be opened clear them too, without costing the features they came
  /// with: serving one ranker is safe, while drafting on the previous
  /// definitions would report exposures to a stale experiment.
  void _applyInterleavings(FeaturedDataModel data,
      {required bool isRemoteEval}) {
    final encrypted = data.encryptedInterleavings;
    if (encrypted != null && encrypted.isNotEmpty) {
      final interleavings = _decryptInterleavings(encrypted);
      if (interleavings == null) {
        logError('Failed to decrypt interleavings.');
        _onInterleavings(null);
        _clearCachedInterleavings();
        return;
      }
      _onInterleavings(interleavings);
      manager.putData(
        fileName: Constant.interleavingsCache,
        content: utf8Encoder.convert(encrypted),
      );
    } else if (data.interleavings != null) {
      _onInterleavings(data.interleavings);
      manager.putData(
        fileName: Constant.interleavingsCache,
        content: utf8Encoder.convert(jsonEncode(data.interleavings)),
      );
    } else if (!isRemoteEval) {
      _onInterleavings(null);
      _clearCachedInterleavings();
    }
  }

  /// Empties rather than removes the cache file: the write joins the file's
  /// write queue, so it can't delete what a later payload writes.
  void _clearCachedInterleavings() => manager.putData(
        fileName: Constant.interleavingsCache,
        content: Uint8List(0),
      );

  /// The cached interleaving definitions, which go with the cached features,
  /// or null when there are none.
  Future<Map<String, dynamic>?> _readCachedInterleavings() async {
    Map<String, dynamic>? interleavings;
    try {
      final cached =
          await manager.getContent(fileName: Constant.interleavingsCache);
      if (cached != null && cached.isNotEmpty) {
        final text = utf8Decoder.convert(cached);
        // Stored encrypted when they arrived encrypted, which isn't JSON
        interleavings = text.startsWith('{')
            ? jsonDecode(text) as Map<String, dynamic>
            : _decryptInterleavings(text);
      }
    } catch (e) {
      log('Failed to read cached interleavings: ${e.runtimeType}');
    }
    return interleavings;
  }

  Map<String, dynamic>? _decryptInterleavings(String encrypted) {
    if (encryptionKey.isEmpty) return null;
    return Crypto().getInterleavingsFromEncrypted(encrypted, encryptionKey);
  }

  void handleException(dynamic e, dynamic s) {
    delegate.featuresFetchFailed(
      error: GBError(error: e, stackTrace: s.toString()),
      isRemote: false,
    );
  }

  void logError(String message) {
    log("Failed to parse data. $message");
  }

  void cacheFeatures(FeaturedDataModel data) {
    final featureData = utf8Encoder.convert(jsonEncode(data));
    manager.putData(
      fileName: Constant.featureCache,
      content: Uint8List.fromList(featureData),
    );
  }

  void refreshExpiresAt() {
    _expiresAt = (DateTime.now().millisecondsSinceEpoch ~/ 1000) + ttlSeconds;
  }

  bool isCacheExpired() {
    if (_expiresAt == null) return true;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final result = now >= _expiresAt!;
    return result;
  }
}
