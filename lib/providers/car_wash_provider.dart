import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/analytics/analytics.dart';
import '../data/models/car_wash.dart';
import '../data/repositories/car_wash_repository.dart';
import 'location_provider.dart';

// ── Repository ────────────────────────────────────────────────────────────────
final carWashRepositoryProvider = Provider<CarWashRepository>((ref) {
  return CarWashRepository(Supabase.instance.client);
});

// ── Nearby Car Washes — RPC 호출 ──────────────────────────────────────────────
final nearbyCarWashesProvider =
    FutureProvider.autoDispose<List<CarWash>>((ref) async {
  try {
    final position = await ref.watch(locationNotifierProvider.future);
    if (position == null) return [];

    final response = await Supabase.instance.client
        .schema('infowash')
        .rpc('get_nearby_car_washes', params: {
      'user_lat': position.latitude,
      'user_lng': position.longitude,
      'radius_km': 5,
      'max_limit': 20,
    });

    final data = response as List<dynamic>;
    return data
        .map((e) => CarWash.fromJson(e as Map<String, dynamic>))
        .toList();
  } catch (e) {
    debugPrint('[nearbyCarWashesProvider] error: ${e.runtimeType}');
    return [];
  }
});

// ── Car Wash List (검색/필터) ──────────────────────────────────────────────────
final carWashListProvider =
    FutureProvider.autoDispose.family<List<CarWash>, String?>((ref, query) async {
  try {
    final repo = ref.watch(carWashRepositoryProvider);
    return await repo.fetchList(searchQuery: query);
  } catch (e) {
    debugPrint('[carWashListProvider] error: ${e.runtimeType}');
    return [];
  }
});

// ── Car Wash Detail ───────────────────────────────────────────────────────────
final carWashDetailProvider =
    FutureProvider.autoDispose.family<CarWash?, String>((ref, id) {
  final repo = ref.watch(carWashRepositoryProvider);
  return repo.fetchById(id);
});

// ── 지도 검색 파라미터 (홈 화면 카메라 중심 기준) ─────────────────────────────
typedef MapSearchParams = ({double lat, double lng, double radiusKm});

final mapSearchParamsProvider = StateProvider<MapSearchParams?>(
  (ref) => null,
);

/// '10km까지 넓히기'로 보고 있는지.
final mapWidenedProvider = StateProvider<bool>((ref) => false);

/// 지도에서 한 번에 받는 최대 수. 이만큼 왔으면 주변에 더 있을 수 있다.
const mapResultLimit = 20;

// ── 지도 중심 기반 주변 세차장 검색 (RPC + 캐싱) ──────────────────────────────
class _MapNearbyNotifier extends AsyncNotifier<List<CarWash>> {
  List<CarWash>? _cache;
  double? _cacheLat;
  double? _cacheLng;
  double? _cacheRadiusKm;

  /// 가장 최근 검색 번호. 늦게 끝난 이전 검색이 새 결과를 덮지 못하게 한다.
  int _latest = 0;

  bool _isSameLocation(double lat, double lng) {
    if (_cacheLat == null || _cacheLng == null) return false;
    return Geolocator.distanceBetween(_cacheLat!, _cacheLng!, lat, lng) < 1000;
  }

  @override
  Future<List<CarWash>> build() async {
    final params = ref.watch(mapSearchParamsProvider);
    final request = ++_latest;
    if (params == null) return _cache ?? [];

    // 반경이 달라졌거나 앞선 결과가 0곳이면 새 결과를 기다린다. 그대로 돌려주면
    // 아직 찾지 않은 범위를 '없다'고 말하게 된다.
    if ((_cache?.isNotEmpty ?? false) &&
        _cacheRadiusKm == params.radiusKm &&
        _isSameLocation(params.lat, params.lng)) {
      // 캐시 즉시 반환 후 백그라운드에서 업데이트
      Future.delayed(Duration.zero, () async {
        try {
          final fresh = await _doFetch(request, params);
          if (request == _latest) state = AsyncData(fresh);
        } catch (_) {}
      });
      return _cache!;
    }

    return _doFetch(request, params);
  }

  Future<List<CarWash>> _doFetch(int request, MapSearchParams params) async {
    final response = await Supabase.instance.client
        .schema('infowash')
        .rpc('get_nearby_car_washes', params: {
      'user_lat': params.lat,
      'user_lng': params.lng,
      'radius_km': params.radiusKm,
      'max_limit': mapResultLimit,
    });

    final data = response as List<dynamic>;
    final result = data
        .map((e) => CarWash.fromJson(e as Map<String, dynamic>))
        .toList();

    if (request != _latest) return result;
    Analytics.instance.mapResults(result.length);
    _cache = result;
    _cacheLat = params.lat;
    _cacheLng = params.lng;
    _cacheRadiusKm = params.radiusKm;
    debugPrint('[mapNearbyCarWashesProvider] fetched ${result.length}개');
    return result;
  }
}

final mapNearbyCarWashesProvider =
    AsyncNotifierProvider<_MapNearbyNotifier, List<CarWash>>(
  _MapNearbyNotifier.new,
);

// ── Search Query State ────────────────────────────────────────────────────────
final searchQueryProvider = StateProvider<String>((ref) => '');

// ── Selected Car Wash (지도 마커 선택) ────────────────────────────────────────
final selectedCarWashProvider = StateProvider<CarWash?>((ref) => null);
