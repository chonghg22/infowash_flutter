import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/data/models/car_wash.dart';
import 'package:infowash/data/models/favorite.dart';

void main() {
  // infowash.car_wash 행 / get_nearby_car_washes RPC 응답과 같은 snake_case 키
  final dbRow = <String, dynamic>{
    'id': 'cw-1',
    'name': '88셀프세차장',
    'address': '중구',
    'road_address': '대전광역시 중구 계룡로 1',
    'lat': 36.3,
    'lng': 127.4,
    'location': '0101000020E6100000',
    'phone': '042-000-0000',
    'open_hours': '06:00~22:00',
    'bay_count': 4,
    'price_info': '기본 3,000원',
    'has_vacuum': true,
    'has_air_gun': true,
    'has_mat_wash': false,
    'has_toilet': true,
    'has_waiting': false,
    'images': null,
    'source': 'PUBLIC',
    'status': 'ACTIVE',
    'reported_count': 2,
    'created_at': '2026-03-20T03:16:02.261962+00:00',
    'updated_at': '2026-04-01T00:00:00+00:00',
    'kakao_id': null,
    'external_id': null,
    'distance_m': 193.9,
  };

  test('CarWash.fromJson reads snake_case DB columns', () {
    final cw = CarWash.fromJson(dbRow);
    expect(cw.roadAddress, '대전광역시 중구 계룡로 1');
    expect(cw.openHours, '06:00~22:00');
    expect(cw.bayCount, 4);
    expect(cw.priceInfo, '기본 3,000원');
    expect(cw.hasVacuum, isTrue);
    expect(cw.hasAirGun, isTrue);
    expect(cw.hasMatWash, isFalse);
    expect(cw.hasToilet, isTrue);
    expect(cw.hasWaiting, isFalse);
    expect(cw.images, isEmpty);
    expect(cw.reportedCount, 2);
    expect(cw.createdAt, DateTime.parse('2026-03-20T03:16:02.261962+00:00'));
    expect(cw.updatedAt, isNotNull);
    expect(cw.distanceM, closeTo(193.9, 1e-9));
  });

  test('CarWash.fromJson tolerates missing optional columns', () {
    final cw = CarWash.fromJson({
      'id': 'x',
      'name': 'n',
      'address': 'a',
      'lat': 1,
      'lng': 2,
    });
    expect(cw.roadAddress, isNull);
    expect(cw.hasVacuum, isFalse);
    expect(cw.status, 'ACTIVE');
    expect(cw.distanceM, isNull);
  });

  test(
    'CarWash toJson/fromJson round-trips (favorites in SharedPreferences)',
    () {
      final cw = CarWash.fromJson(dbRow);
      final restored = CarWash.fromJson(
        jsonDecode(jsonEncode(cw.toJson())) as Map<String, dynamic>,
      );
      expect(restored, cw);
      expect(cw.toJson().keys, contains('road_address'));
    },
  );

  test('Favorite.fromJson reads snake_case columns', () {
    final f = Favorite.fromJson({
      'id': 'f1',
      'user_id': 'u1',
      'car_wash_id': 'cw-1',
      'created_at': '2026-01-01T00:00:00Z',
    });
    expect(f.userId, 'u1');
    expect(f.carWashId, 'cw-1');
    expect(f.createdAt, isNotNull);
  });
}
