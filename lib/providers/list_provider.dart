import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../core/constants/app_constants.dart';
import '../core/utils/region.dart';
import '../data/models/car_wash.dart';
import 'car_wash_provider.dart';
import 'location_provider.dart';

// ── 필터 상태 ──────────────────────────────────────────────────────────────────
class ListFilterState {
  const ListFilterState({
    this.searchQuery = '',
    this.selectedCity,
    this.selectedDistrict,
  });

  final String searchQuery;
  final String? selectedCity;
  final String? selectedDistrict;

  ListFilterState copyWith({
    String? searchQuery,
    // null을 명시적으로 설정할 수 있도록 Object? 패턴 사용
    Object? selectedCity = _sentinel,
    Object? selectedDistrict = _sentinel,
  }) {
    return ListFilterState(
      searchQuery: searchQuery ?? this.searchQuery,
      selectedCity: identical(selectedCity, _sentinel)
          ? this.selectedCity
          : selectedCity as String?,
      selectedDistrict: identical(selectedDistrict, _sentinel)
          ? this.selectedDistrict
          : selectedDistrict as String?,
    );
  }
}

const _sentinel = Object();

final listFilterStateProvider =
    StateProvider<ListFilterState>((ref) => const ListFilterState());

// ── 전체 세차장 목록 (서버에서 받은 그대로) ───────────────────────────────────
final allCarWashListProvider = FutureProvider<List<CarWash>>(
  (ref) => ref.watch(carWashRepositoryProvider).fetchAllActive(),
);

// ── 거리순 정렬 ───────────────────────────────────────────────────────────────
/// 위치가 나중에 정해지거나 바뀌면 다시 받지 않고 거리와 순서만 다시 계산한다.
/// 위치를 모르면 서울시청 기준으로 정렬만 하고 거리는 비워 둔다
/// (그 값을 보여 주면 내 위치에서 잰 거리로 오해한다).
final _sortedCarWashListProvider =
    Provider<AsyncValue<List<CarWash>>>((ref) {
  final allAsync = ref.watch(allCarWashListProvider);
  final here = ref.watch(locationNotifierProvider.select((v) {
    final p = v.valueOrNull;
    return p == null ? null : (lat: p.latitude, lng: p.longitude);
  }));
  final all = allAsync.valueOrNull;
  // 새로고침에 실패해도 이미 받은 목록은 계속 보여 준다.
  if (all == null) return allAsync;

  final lat = here?.lat ?? AppConstants.defaultLatitude;
  final lng = here?.lng ?? AppConstants.defaultLongitude;
  final measured = [
    for (final cw in all)
      (cw: cw, m: Geolocator.distanceBetween(lat, lng, cw.lat, cw.lng)),
  ]..sort((a, b) => a.m.compareTo(b.m));
  return AsyncData([
    for (final e in measured)
      here == null ? e.cw : e.cw.copyWith(distanceM: e.m),
  ]);
});

// ── 주소에서 시/도(칩 이름) · 구/군/시 추출 ───────────────────────────────────
String? _extractCity(CarWash cw) => regionOf(cw).city;

String? _extractDistrict(CarWash cw) => regionOf(cw).district;

// ── 선택된 시에 해당하는 구/군 목록 (DB 기반 동적 생성) ───────────────────────
final districtListProvider =
    Provider.family<List<String>, String>((ref, city) {
  final allAsync = ref.watch(allCarWashListProvider);
  final all = allAsync.valueOrNull ?? [];

  final districts = <String>{};
  for (final cw in all) {
    if (_extractCity(cw) == city) {
      final d = _extractDistrict(cw);
      if (d != null && d.isNotEmpty) districts.add(d);
    }
  }

  return districts.toList()..sort();
});

// ── 필터 적용된 목록 ──────────────────────────────────────────────────────────
final filteredCarWashListProvider =
    Provider<AsyncValue<List<CarWash>>>((ref) {
  final allAsync = ref.watch(_sortedCarWashListProvider);
  final filter = ref.watch(listFilterStateProvider);

  return allAsync.whenData((all) {
    var result = all;

    // 시/도 필터
    if (filter.selectedCity != null) {
      result = result
          .where((c) => _extractCity(c) == filter.selectedCity)
          .toList();
    }

    // 구/군 필터
    if (filter.selectedDistrict != null) {
      result = result
          .where((c) => _extractDistrict(c) == filter.selectedDistrict)
          .toList();
    }

    // 텍스트 검색 — 띄어 쓴 낱말이 이름·주소·지역 어딘가에 모두 있으면 찾는다.
    final words = filter.searchQuery
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .map((w) => (text: w, city: normalizeCity(w)))
        .toList();
    if (words.isNotEmpty) {
      result = result.where((c) {
        final full = '${c.name} ${c.address} ${c.roadAddress ?? ''}'
            .toLowerCase();
        // 통합 이름에는 '전남'과 '광주'가 다 들어 있다. 그대로 찾으면 '광주'에
        // 순천이, '전남'에 광주 북구가 나온다. 이 둘은 아래의 지역으로 찾는다.
        final text = full.replaceAll(mergedJeonnamGwangju, '');
        return words.every((w) =>
            text.contains(w.text) ||
            (w.text.startsWith('전남광주') && full.contains(w.text)) ||
            // '충북' ↔ '충청북도'처럼 표기가 다른 지역명
            (w.city != null && _extractCity(c) == w.city));
      }).toList();
    }

    return result;
  });
});
