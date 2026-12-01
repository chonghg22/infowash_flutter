import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/utils/region.dart';
import 'package:infowash/data/models/car_wash.dart';

CarWash _cw({String address = '', String? road}) => CarWash(
  id: 'x',
  name: 'n',
  address: address,
  roadAddress: road,
  lat: 0,
  lng: 0,
);

void main() {
  test('normalizes official and short province names to chip names', () {
    expect(normalizeCity('대전광역시'), '대전');
    expect(normalizeCity('대전'), '대전');
    expect(normalizeCity('경기도'), '경기');
    expect(normalizeCity('전북특별자치도'), '전북');
    expect(normalizeCity('전라북도'), '전북');
    expect(normalizeCity('강원특별자치도'), '강원');
    expect(normalizeCity('강원도'), '강원');
    expect(normalizeCity('충청남도'), '충남');
    expect(normalizeCity('제주특별자치도'), '제주');
    expect(normalizeCity('세종특별자치시'), '세종');
    expect(normalizeCity('우치로'), isNull);
  });

  test('public row: road address with official province name', () {
    final r = regionOf(_cw(address: '서구', road: '대전광역시 서구 대덕대로 188(둔산동)'));
    expect(r.city, '대전');
    expect(r.district, '서구');
  });

  test('kakao row: short province name', () {
    final r = regionOf(_cw(address: '경기 수원시 장안구 1', road: '경기 수원시 장안구 송원로 1'));
    expect(r.city, '경기');
    expect(r.district, '수원시');
  });

  test('falls back to lot address when road address lacks province', () {
    final r = regionOf(_cw(address: '광주광역시 북구 용봉동 1', road: '우치로 100'));
    expect(r.city, '광주');
    expect(r.district, '북구');
  });

  test('unknown region', () {
    final r = regionOf(_cw(address: '양산시'));
    expect(r.city, isNull);
    expect(r.district, isNull);
  });
}
