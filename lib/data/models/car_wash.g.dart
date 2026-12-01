// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'car_wash.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

_$CarWashImpl _$$CarWashImplFromJson(Map<String, dynamic> json) =>
    _$CarWashImpl(
      id: json['id'] as String,
      name: json['name'] as String,
      address: json['address'] as String,
      roadAddress: json['road_address'] as String?,
      lat: (json['lat'] as num).toDouble(),
      lng: (json['lng'] as num).toDouble(),
      phone: json['phone'] as String?,
      openHours: json['open_hours'] as String?,
      bayCount: (json['bay_count'] as num?)?.toInt() ?? 0,
      priceInfo: json['price_info'] as String?,
      hasVacuum: json['has_vacuum'] as bool? ?? false,
      hasAirGun: json['has_air_gun'] as bool? ?? false,
      hasMatWash: json['has_mat_wash'] as bool? ?? false,
      hasToilet: json['has_toilet'] as bool? ?? false,
      hasWaiting: json['has_waiting'] as bool? ?? false,
      images:
          (json['images'] as List<dynamic>?)
              ?.map((e) => e as String)
              .toList() ??
          const [],
      source: json['source'] as String? ?? 'USER',
      status: json['status'] as String? ?? 'ACTIVE',
      reportedCount: (json['reported_count'] as num?)?.toInt() ?? 0,
      createdAt: json['created_at'] == null
          ? null
          : DateTime.parse(json['created_at'] as String),
      updatedAt: json['updated_at'] == null
          ? null
          : DateTime.parse(json['updated_at'] as String),
      distanceM: (json['distance_m'] as num?)?.toDouble(),
    );

Map<String, dynamic> _$$CarWashImplToJson(_$CarWashImpl instance) =>
    <String, dynamic>{
      'id': instance.id,
      'name': instance.name,
      'address': instance.address,
      'road_address': instance.roadAddress,
      'lat': instance.lat,
      'lng': instance.lng,
      'phone': instance.phone,
      'open_hours': instance.openHours,
      'bay_count': instance.bayCount,
      'price_info': instance.priceInfo,
      'has_vacuum': instance.hasVacuum,
      'has_air_gun': instance.hasAirGun,
      'has_mat_wash': instance.hasMatWash,
      'has_toilet': instance.hasToilet,
      'has_waiting': instance.hasWaiting,
      'images': instance.images,
      'source': instance.source,
      'status': instance.status,
      'reported_count': instance.reportedCount,
      'created_at': instance.createdAt?.toIso8601String(),
      'updated_at': instance.updatedAt?.toIso8601String(),
      'distance_m': instance.distanceM,
    };
