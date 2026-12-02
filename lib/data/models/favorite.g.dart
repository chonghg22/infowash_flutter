// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'favorite.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_$FavoriteImpl _$$FavoriteImplFromJson(Map<String, dynamic> json) =>
    _$FavoriteImpl(
      id: json['id'] as String,
      userId: json['user_id'] as String,
      carWashId: json['car_wash_id'] as String,
      createdAt: json['created_at'] == null
          ? null
          : DateTime.parse(json['created_at'] as String),
      carWash: json['car_wash'] == null
          ? null
          : CarWashSummary.fromJson(json['car_wash'] as Map<String, dynamic>),
    );

Map<String, dynamic> _$$FavoriteImplToJson(_$FavoriteImpl instance) =>
    <String, dynamic>{
      'id': instance.id,
      'user_id': instance.userId,
      'car_wash_id': instance.carWashId,
      'created_at': instance.createdAt?.toIso8601String(),
      'car_wash': instance.carWash,
    };

_$CarWashSummaryImpl _$$CarWashSummaryImplFromJson(Map<String, dynamic> json) =>
    _$CarWashSummaryImpl(
      id: json['id'] as String,
      name: json['name'] as String,
      address: json['address'] as String,
      images:
          (json['images'] as List<dynamic>?)
              ?.map((e) => e as String)
              .toList() ??
          const [],
    );

Map<String, dynamic> _$$CarWashSummaryImplToJson(
  _$CarWashSummaryImpl instance,
) => <String, dynamic>{
  'id': instance.id,
  'name': instance.name,
  'address': instance.address,
  'images': instance.images,
};
