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
  });

  final FeaturesFlowDelegate delegate;
  final FeatureDataSource source;
  final String encryptionKey;
  final bool? backgroundSync;
  final int ttlSeconds;
  int? _expiresAt;

  final CachingManager manager = CachingManager();
  final utf8Encoder = const Utf8Encoder();
  final utf8Decoder = const Utf8Decoder();

  Completer<void>? _ongoingFetch;

  /// Completes once no request is in flight, whether it succeeded or not.
  Future<void> waitForOngoingFetch() async {
    try {
      await _ongoingFetch?.future;
    } catch (_) {
      // Reported to the delegate by the fetch itself
    }
  }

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
            await _serveCachedSavedGroups();
            await _serveCachedExperiments();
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

        final featureMap =
            receivedData != null ? _fetchCachedFeatures(receivedData) : null;

        if (featureMap != null) {
          await _serveCachedSavedGroups();
          await _serveCachedExperiments();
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
          success = await prepareFeaturesData(data);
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

  /// Saved groups are cached apart from the features whose rules use them.
  Future<void> _serveCachedSavedGroups() async {
    final receivedData =
        await manager.getContent(fileName: Constant.savedGroupsCache);
    if (receivedData == null) return;

    final SavedGroupsValues savedGroups;
    try {
      savedGroups =
          jsonDecode(utf8Decoder.convert(receivedData)) as SavedGroupsValues;
    } catch (e) {
      log('Failed to parse cached saved groups, clearing corrupt cache: $e');
      await manager.removeContent(fileName: Constant.savedGroupsCache);
      return;
    }
    delegate.savedGroupsFetchedSuccessfully(
      savedGroups: savedGroups,
      isRemote: false,
    );
  }

  /// Like saved groups, experiments are cached apart from the features.
  Future<void> _serveCachedExperiments() async {
    final receivedData =
        await manager.getContent(fileName: Constant.experimentsCache);
    if (receivedData == null) return;

    try {
      final experiments = GBExperiment.listFromJson(
          jsonDecode(utf8Decoder.convert(receivedData)));
      if (experiments == null) return;
      delegate.experimentsFetchedSuccessfully(
        experiments: experiments,
        isRemote: false,
      );
    } on FormatException catch (e) {
      log('Failed to parse cached experiments, clearing corrupt cache: $e');
      await manager.removeContent(fileName: Constant.experimentsCache);
    }
  }

  void _handleExperiments(FeaturedDataModel data) {
    final experiments = _experimentsOf(data);
    if (experiments == null) return;

    delegate.experimentsFetchedSuccessfully(
      experiments: experiments,
      isRemote: true,
    );
    manager.putData(
      fileName: Constant.experimentsCache,
      content: utf8Encoder.convert(jsonEncode(experiments)),
    );
  }

  /// The experiments of a payload, or `null` when they can't be decrypted and
  /// the previous ones should stay. A payload without any has none: the SDK
  /// Connection may have stopped including them.
  List<GBExperiment>? _experimentsOf(FeaturedDataModel data) {
    final encrypted = data.encryptedExperiments;
    if (encrypted == null) return data.experiments ?? const [];

    if (encryptionKey.isEmpty) {
      logError('Encryption key is missing.');
      return null;
    }
    try {
      return Crypto()
          .getExperimentsFromEncryptedExperiments(encrypted, encryptionKey);
    } catch (e) {
      logError('Failed to decrypt experiments.');
      return null;
    }
  }

  Future<bool> prepareFeaturesData(FeaturedDataModel data) async {
    try {
      // If both features and encryptedFeatures are null, log JSON as null
      if (data.features == null && data.encryptedFeatures == null) {
        log("JSON is null.");
        return false;
      } else {
        // First, as features notify the app that the payload is ready, and
        // sticky buckets are looked up by the attributes of both
        _handleExperiments(data);
        return await handleValidFeatures(data);
      }
    } catch (e, s) {
      handleException(e, s);
      return false;
    }
  }

  Future<bool> handleValidFeatures(FeaturedDataModel data) async {
    if (data.features != null && data.encryptedFeatures == null) {
      // Handle non-encrypted features
      await delegate.featuresAPIModelSuccessfully(data);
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
        isHandleEncryptedFeatures =
            handleEncryptedFeatures(data.encryptedFeatures!);
      }

      if (data.encryptedSavedGroups != null) {
        isHandleEncryptedSavedGroups =
            handleEncryptedSavedGroups(data.encryptedSavedGroups!);
      }
      return isHandleEncryptedFeatures && isHandleEncryptedSavedGroups;
    }
  }

  bool handleEncryptedFeatures(String encryptedFeatures) {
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
