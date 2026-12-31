// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'remote_eval_model.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

RemoteEvalModel _$RemoteEvalModelFromJson(Map<String, dynamic> json) =>
    RemoteEvalModel(
      attributes: json['attributes'] as Map<String, dynamic>?,
      forcedFeatures: json['forcedFeatures'] as List<dynamic>?,
      forcedVariations: json['forcedVariations'] as Map<String, dynamic>?,
      url: json['url'] as String?,
    );

Map<String, dynamic> _$RemoteEvalModelToJson(RemoteEvalModel instance) {
  final val = <String, dynamic>{
    'attributes': instance.attributes,
    'forcedFeatures': instance.forcedFeatures,
    'forcedVariations': instance.forcedVariations,
  };

  void writeNotNull(String key, dynamic value) {
    if (value != null) {
      val[key] = value;
    }
  }

  writeNotNull('url', instance.url);
  return val;
}
