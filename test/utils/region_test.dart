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

  group('전남광주통합특별시', () {
    ({String? city, String? district}) of(String rest) =>
        regionOf(_cw(road: '전남광주통합특별시$rest'));

    test('광주의 다섯 구는 광주로 나온다', () {
      for (final gu in ['동구', '서구', '남구', '북구', '광산구']) {
        expect(of(' $gu 시험로 1'), (city: '광주', district: gu));
      }
    });

    test('시와 군은 전남으로 나온다', () {
      for (final name in ['순천시', '목포시', '곡성군', '해남군']) {
        expect(of(' $name 시험로 1'), (city: '전남', district: name));
      }
    });

    test('도로명주소가 없으면 지번주소로 나눈다', () {
      final r = regionOf(_cw(address: '전남광주통합특별시 여수시 시험동 1'));
      expect(r, (city: '전남', district: '여수시'));
    });

    test('모르는 이름이 이어지면 짐작하지 않는다', () {
      expect(of('').city, isNull);
      expect(of(' 시험로 1').city, isNull);
      expect(of(' 중구 시험로 1').city, isNull);
    });
  });

  group('시·도 없이 적힌 주소', () {
    test('서울에만 있는 구는 서울로 나온다', () {
      final r = regionOf(_cw(address: '성동구', road: '성동구 시험로 1 (시험동)'));
      expect(r, (city: '서울', district: '성동구'));
    });

    test('여러 시·도에 있는 구는 어디로도 넣지 않는다', () {
      for (final gu in ['중구', '동구', '서구', '남구', '북구', '강서구']) {
        expect(regionOf(_cw(address: gu, road: '$gu 시험로 1')).city, isNull);
      }
    });

    test('길이나 동 이름만으로는 정하지 않는다', () {
      final r = regionOf(_cw(address: '용두동 1', road: '하서로 1(용두동)'));
      expect(r.city, isNull);
    });
  });

  test('다른 시·도의 같은 이름 구는 그대로다', () {
    for (final (road, city) in [
      ('대전광역시 동구 시험로 1', '대전'),
      ('대구광역시 북구 시험로 1', '대구'),
      ('울산광역시 남구 시험로 1', '울산'),
      ('인천광역시 서구 시험로 1', '인천'),
      ('부산광역시 강서구 시험로 1', '부산'),
      ('경기도 광주시 시험로 1', '경기'),
    ]) {
      expect(regionOf(_cw(road: road)).city, city);
    }
  });

  test('unknown region', () {
    final r = regionOf(_cw(address: '양산시'));
    expect(r.city, isNull);
    expect(r.district, isNull);
  });
}
