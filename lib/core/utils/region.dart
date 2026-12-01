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

const Set<String> _cityShortNames = {
  '서울',
  '부산',
  '대구',
  '인천',
  '광주',
  '대전',
  '울산',
  '세종',
  '경기',
  '강원',
  '충북',
  '충남',
  '전북',
  '전남',
  '경북',
  '경남',
  '제주',
};

/// 시·도 이름을 약칭으로 정규화한다. 시·도가 아니면 null.
String? normalizeCity(String token) {
  final t = token.trim();
  if (_cityShortNames.contains(t)) return t;
  return _cityAliases[t];
}

/// 세차장의 (시·도 약칭, 시·군·구) — 도로명주소를 먼저 보고,
/// 시·도로 시작하지 않으면(예: '우치로 ...') 지번주소를 본다.
({String? city, String? district}) regionOf(CarWash cw) {
  for (final addr in [cw.roadAddress, cw.address]) {
    if (addr == null) continue;
    final parts = addr
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) continue;
    final city = normalizeCity(parts[0]);
    if (city == null) continue;
    return (city: city, district: parts.length >= 2 ? parts[1] : null);
  }
  return (city: null, district: null);
}
