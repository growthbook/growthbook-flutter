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
    this.experiments,
    this.encryptedExperiments,
  });

  @GBFeaturesConverter()
  final GBFeatures? features;

  final String? encryptedFeatures;

  final SavedGroupsValues? savedGroups;

  final String? encryptedSavedGroups;

  /// Experiments that run by URL instead of through a feature, such as URL
  /// redirects. Only sent when the SDK Connection includes them.
  @JsonKey(fromJson: GBExperiment.listFromJson)
  final List<GBExperiment>? experiments;

  final String? encryptedExperiments;

  factory FeaturedDataModel.fromJson(Map<String, dynamic> json) =>
      _$FeaturedDataModelFromJson(json);

  Map<String, dynamic> toJson() => _$FeaturedDataModelToJson(this);
}
