import '../../data/models/car_wash.dart';

/// 주소 첫 토큰(시·도)을 목록 화면 칩 이름(서울, 경기, 충북 ...)으로 맞춘다.
///
/// DB에는 같은 시·도가 공공데이터의 정식 명칭('대전광역시', '전북특별자치도',
/// '강원도')과 카카오 수집분의 약칭('대전', '경기')으로 섞여 있다.
const Map<String, String> _cityAliases = {
  '서울특별시': '서울',
  '서울시': '서울',
  '부산광역시': '부산',
  '대구광역시': '대구',
  '인천광역시': '인천',
  '광주광역시': '광주',
  '대전광역시': '대전',
  '울산광역시': '울산',
  '세종특별자치시': '세종',
  '경기도': '경기',
  '강원도': '강원',
  '강원특별자치도': '강원',
  '충청북도': '충북',
  '충청남도': '충남',
  '전라북도': '전북',
  '전북특별자치도': '전북',
  '전라남도': '전남',
  '경상북도': '경북',
  '경상남도': '경남',
  '제주도': '제주',
  '제주특별자치도': '제주',
};

/// 광주와 전남을 합친 이름. 목록에서는 지금처럼 광주와 전남으로 나눠 보여 준다.
const String mergedJeonnamGwangju = '전남광주통합특별시';

/// 합치기 전 광주광역시의 구. 전남에는 구가 없다.
const Set<String> _gwangjuDistricts = {'동구', '서구', '남구', '북구', '광산구'};

/// 시·도 없이 적혀 있어도 서울인 것을 아는 구. 다른 시·도에 같은 이름이 있는
/// 중구와 강서구는 넣지 않는다.
const Set<String> _seoulOnlyDistricts = {
  '종로구', '용산구', '성동구', '광진구', '동대문구', '중랑구', '성북구', '강북구', //
  '도봉구', '노원구', '은평구', '서대문구', '마포구', '양천구', '구로구', '금천구', //
  '영등포구', '동작구', '관악구', '서초구', '강남구', '송파구', '강동구',
};

/// 시·도 약칭. 지역을 고르는 화면이 보여 주는 순서와 같다.
const List<String> cityNames = [
  '서울', '부산', '대구', '인천', '광주', '대전', '울산', '세종', //
  '경기', '강원', '충북', '충남', '전북', '전남', '경북', '경남', '제주',
];

/// 시·도 이름을 약칭으로 정규화한다. 시·도가 아니면 null.
String? normalizeCity(String token) {
  final t = token.trim();
  if (cityNames.contains(t)) return t;
  return _cityAliases[t];
}

/// 세차장의 (시·도 약칭, 시·군·구) — 도로명주소를 먼저 보고,
/// 시·도를 알 수 없으면(예: '우치로 ...') 지번주소를 본다.
///
/// 길이나 동 이름, 여러 시·도에 있는 구 이름만으로는 정하지 않는다.
({String? city, String? district}) regionOf(CarWash cw) {
  for (final addr in [cw.roadAddress, cw.address]) {
    if (addr == null) continue;
    final parts = addr
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) continue;
    final first = parts[0];
    final second = parts.length >= 2 ? parts[1] : null;
    if (_seoulOnlyDistricts.contains(first)) {
      return (city: '서울', district: first);
    }
    final city = first == mergedJeonnamGwangju
        ? _splitJeonnamGwangju(second)
        : normalizeCity(first);
    if (city == null) continue;
    return (city: city, district: second);
  }
  return (city: null, district: null);
}

/// 통합특별시의 시·군·구가 광주인지 전남인지. 모르는 이름이면 null.
String? _splitJeonnamGwangju(String? district) {
  if (district == null) return null;
  if (_gwangjuDistricts.contains(district)) return '광주';
  return district.endsWith('시') || district.endsWith('군') ? '전남' : null;
}
