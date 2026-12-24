import 'package:growthbook_sdk_flutter/growthbook_sdk_flutter.dart';
import 'package:growthbook_sdk_flutter/src/Features/gb_features_converter.dart';
import 'package:json_annotation/json_annotation.dart';

part 'features_model.g.dart';

@JsonSerializable()
class FeaturedDataModel {
  FeaturedDataModel({
    required this.features,
    required this.encryptedFeatures,
    this.savedGroups,
    this.encryptedSavedGroups,
    this.interleavings,
    this.encryptedInterleavings,
  });

  @GBFeaturesConverter()
  final GBFeatures? features;

  final String? encryptedFeatures;

  final SavedGroupsValues? savedGroups;

  final String? encryptedSavedGroups;

  /// Interleaving experiment definitions, keyed by experiment key. Kept as
  /// raw JSON and parsed leniently on use, so a section that doesn't fit
  /// never fails the payload it came with: anything but an object reads as
  /// none.
  ///
  /// Left out of [toJson], which caches the features: the definitions have
  /// their own cache file, which a payload without them empties.
  @JsonKey(fromJson: _objectOrNull, includeToJson: false)
  final Map<String, dynamic>? interleavings;

  @JsonKey(fromJson: _stringOrNull, includeToJson: false)
  final String? encryptedInterleavings;

  factory FeaturedDataModel.fromJson(Map<String, dynamic> json) =>
      _$FeaturedDataModelFromJson(json);

  Map<String, dynamic> toJson() => _$FeaturedDataModelToJson(this);
}

Map<String, dynamic>? _objectOrNull(Object? json) =>
    json is Map<String, dynamic> ? json : null;

String? _stringOrNull(Object? json) => json is String ? json : null;
