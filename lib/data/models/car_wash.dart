// ignore_for_file: invalid_annotation_target

import 'package:freezed_annotation/freezed_annotation.dart';

part 'car_wash.freezed.dart';
part 'car_wash.g.dart';

@freezed
class CarWash with _$CarWash {
  // DB(infowash.car_wash)·RPC 응답 컬럼은 snake_case(road_address, open_hours,
  // has_vacuum, distance_m ...)이므로 JSON 키를 snake_case로 매핑한다.
  @JsonSerializable(fieldRename: FieldRename.snake)
  const factory CarWash({
    // ── 기본 정보 ──────────────────────────────────────────────
    required String id,
    required String name,
    required String address,
    String? roadAddress,

    // ── 위치 ───────────────────────────────────────────────────
    required double lat,
    required double lng,

    // ── 연락처 / 운영 정보 ─────────────────────────────────────
    String? phone,
    String? openHours,
    @Default(0) int bayCount,
    String? priceInfo,

    // ── 편의시설 ───────────────────────────────────────────────
    @Default(false) bool hasVacuum,    // 청소기
    @Default(false) bool hasAirGun,   // 에어건
    @Default(false) bool hasMatWash,  // 매트세척기
    @Default(false) bool hasToilet,   // 화장실
    @Default(false) bool hasWaiting,  // 대기 공간

    // ── 이미지 ─────────────────────────────────────────────────
    @Default([]) List<String> images,

    // ── 메타 ───────────────────────────────────────────────────
    @Default('USER') String source,
    @Default('ACTIVE') String status,
    @Default(0) int reportedCount,
    DateTime? createdAt,
    DateTime? updatedAt,

    // ── RPC get_nearby_car_washes 응답 추가 필드(distance_m) ─────
    double? distanceM,  // 요청 위치로부터의 거리(미터)
  }) = _CarWash;

  factory CarWash.fromJson(Map<String, dynamic> json) =>
      _$CarWashFromJson(json);
}

extension CarWashStatus on CarWash {
  /// 지도·목록에 나오는 곳인지. 폐업·제외된 곳은 즐겨찾기나 링크로만 열린다.
  bool get isListed => status == 'ACTIVE';

  /// 폐업으로 처리한 곳인지. 그 밖의 이유로 목록에서 뺀 곳은 영업 중일 수 있다.
  bool get isClosed => status == 'CLOSED';
}

extension CarWashFacilities on CarWash {
  /// 편의시설 정보가 하나라도 있는지(전부 false면 상세에서 칸을 숨긴다)
  bool get hasAnyFacility =>
      hasVacuum || hasAirGun || hasMatWash || hasToilet || hasWaiting;
}
