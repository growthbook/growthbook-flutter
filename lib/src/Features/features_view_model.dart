import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:flutter/foundation.dart';
import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Cache/caching_manager.dart';
import 'package:growthbook_sdk_flutter/src/Features/streaming_status.dart';
import 'package:growthbook_sdk_flutter/src/Model/remote_eval_model.dart';
import 'package:growthbook_sdk_flutter/src/Utils/crypto.dart';
import 'package:growthbook_sdk_flutter/src/Utils/feature_url_builder.dart';
import 'package:growthbook_sdk_flutter/src/Utils/logger.dart';

import 'gb_features_converter.dart';

class FeatureViewModel {
  FeatureViewModel({
    required this.delegate,
    required this.source,
    required this.encryptionKey,
    this.backgroundSync,
    this.ttlSeconds = 60,
    @visibleForTesting bool? isWeb,
  }) : _isWeb = isWeb ?? kIsWeb;

  final FeaturesFlowDelegate delegate;
  final FeatureDataSource source;
  final String encryptionKey;
  final bool? backgroundSync;
  final int ttlSeconds;
  int? _expiresAt;

  /// When a refresh triggered by reading a feature may next run after a
  /// failed fetch. A failed fetch leaves the cache expired, so without this
  /// every read would refetch from a host that is down, and report each
  /// failure, until it came back.
  int? _backgroundRetryAt;

  final bool _isWeb;

  /// Reasons already warned about, so each is logged once per instance
  /// rather than on every reconnect, as in the JS SDK.
  final Set<String> _streamingWarnings = {};

  /// Whether `backgroundSync` asked for a stream that could not start or has
  /// stopped for good. The SDK then refreshes features on read once the
  /// cache expires, as it does without `backgroundSync`, rather than serving
  /// the first payload forever.
  bool get streamingInactive => _streamingInactive;
  bool _streamingInactive = false;

  final CachingManager manager = CachingManager();
  final utf8Encoder = const Utf8Encoder();
  final utf8Decoder = const Utf8Decoder();

  Completer<void>? _ongoingFetch;

  /// Opens the feature stream, or warns why it cannot.
  ///
  /// A stream that cannot start used to leave the SDK serving its first
  /// payload for good with nothing in the log, or, on the web, with nothing
  /// at all. Each such case now logs a warning through the SDK logger, so
  /// `GrowthBookSDK.setLogLevel` applies.
  Future<void> connectBackgroundSync() async {
    final problem = streamingSetupProblem(
      apiKey: source.context.apiKey,
      hostUrl: source.context.hostURL,
      isWebDioClient: _isWeb && source.client is DioClient,
    );
    if (problem != null) {
      _warnStreamingUnavailable(problem);
      return;
    }
    await source.fetchFeatures(
      featureRefreshStrategy: FeatureRefreshStrategy.SERVER_SENT_EVENTS,
      (data) async {
        await prepareFeaturesData(data, fromStream: true);
      },
      (e, s) {
        final stopped = streamingStoppedReason(e);
        if (stopped != null) _warnStreamingUnavailable(stopped);
        delegate.streamingFailed(
          error: GBError(error: e, stackTrace: s.toString()),
        );
      },
    );
  }

  void _warnStreamingUnavailable(String reason) {
    _streamingInactive = true;
    if (!_streamingWarnings.add(reason)) return;
    // Worded after the JS SDK's warning.
    logger.w('Streaming is enabled, but not active: $reason. Features will '
        'be refreshed when read after the cache expires instead.');
  }

  /// Reports a payload that could not be applied. One that came over the
  /// stream goes to [FeaturesFlowDelegate.streamingFailed], since it is no
  /// more an initialization failure than the stream's own errors.
  void _reportPayloadFailure(GBError error,
      {required bool isRemote, required bool fromStream}) {
    if (fromStream) {
      delegate.streamingFailed(error: error);
    } else {
      delegate.featuresFetchFailed(error: error, isRemote: isRemote);
    }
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

        final featureMap =
            receivedData != null ? _fetchCachedFeatures(receivedData) : null;

        if (featureMap != null) {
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
      _deferBackgroundRefresh();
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
    } else {
      _deferBackgroundRefresh();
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
    } else {
      _deferBackgroundRefresh();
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

  /// [fromStream] marks a payload that arrived over the stream, so a
  /// failure to apply it is reported as a stream failure.
  Future<bool> prepareFeaturesData(FeaturedDataModel data,
      {bool fromStream = false}) async {
    try {
      // If both features and encryptedFeatures are null, log JSON as null
      if (data.features == null && data.encryptedFeatures == null) {
        log("JSON is null.");
        return false;
      } else {
        return await handleValidFeatures(data, fromStream: fromStream);
      }
    } catch (e, s) {
      handleException(e, s, fromStream: fromStream);
      return false;
    }
  }

  Future<bool> handleValidFeatures(FeaturedDataModel data,
      {bool fromStream = false}) async {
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
        isHandleEncryptedFeatures = handleEncryptedFeatures(
            data.encryptedFeatures!,
            fromStream: fromStream);
      }

      if (data.encryptedSavedGroups != null) {
        isHandleEncryptedSavedGroups = handleEncryptedSavedGroups(
            data.encryptedSavedGroups!,
            fromStream: fromStream);
      }
      return isHandleEncryptedFeatures && isHandleEncryptedSavedGroups;
    }
  }

  bool handleEncryptedFeatures(String encryptedFeatures,
      {bool fromStream = false}) {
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
      _reportPayloadFailure(
        GBError(error: e, stackTrace: s.toString()),
        isRemote: true,
        fromStream: fromStream,
      );
      return false;
    }
  }

  bool handleEncryptedSavedGroups(String encryptedSavedGroups,
      {bool fromStream = false}) {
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
      final error = GBError(error: e, stackTrace: s.toString());
      if (fromStream) {
        delegate.streamingFailed(error: error);
      } else {
        delegate.savedGroupsFetchFailed(error: error, isRemote: false);
      }
      return false;
    }
  }

  void handleException(dynamic e, dynamic s, {bool fromStream = false}) {
    _reportPayloadFailure(
      GBError(error: e, stackTrace: s.toString()),
      isRemote: false,
      fromStream: fromStream,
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
    _expiresAt = _nowSeconds() + ttlSeconds;
    _backgroundRetryAt = null;
  }

  /// A failed fetch waits a cache lifetime before a read retries it, as a
  /// successful one would. An explicit refresh is not held back.
  void _deferBackgroundRefresh() {
    _backgroundRetryAt = _nowSeconds() + ttlSeconds;
  }

  /// Whether reading a feature should start a refresh: the cache has
  /// expired and no failed fetch is waiting out its delay.
  bool isBackgroundRefreshDue() {
    if (!isCacheExpired()) return false;
    final retryAt = _backgroundRetryAt;
    return retryAt == null || _nowSeconds() >= retryAt;
  }

  int _nowSeconds() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  bool isCacheExpired() {
    if (_expiresAt == null) return true;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final result = now >= _expiresAt!;
    return result;
  }
}
