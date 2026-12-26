import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../core/analytics/analytics.dart';
import '../core/constants/app_constants.dart';

/// 현재 위치를 얻지 못한 이유. 안내와 해결 방법이 서로 다르다.
enum LocationProblem { serviceOff, denied, deniedForever, unavailable }

class LocationFailure implements Exception {
  const LocationFailure(this.problem);
  final LocationProblem problem;

  /// 분류하지 못한 오류(시간 초과 등)는 '지금은 찾지 못함'으로 본다.
  static LocationProblem of(Object? error) =>
      error is LocationFailure ? error.problem : LocationProblem.unavailable;

  @override
  String toString() => 'LocationFailure(${problem.name})';
}

// ── LocationNotifier (AsyncNotifier) ─────────────────────────────────────────
class LocationNotifier extends AsyncNotifier<Position?> {
  /// 앱을 켤 때는 권한 창을 띄우지 않는다. 허용한 적이 없으면 null(아직 모름)이고,
  /// 사용자가 '내 위치로 찾기'를 누르면 [refresh]가 권한을 요청한다.
  @override
  Future<Position?> build() => _fetch(ask: false);

  Future<Position?> _fetch({required bool ask}) async {
    var permission = await Geolocator.checkPermission();
    if (!ask && !_isGranted(permission)) return null;

    // 위치 서비스 활성화 확인
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      Analytics.instance.locationPermission('service_off', step: 'already');
      throw const LocationFailure(LocationProblem.serviceOff);
    }

    var step = 'already';
    if (permission == LocationPermission.denied) {
      step = 'requested';
      permission = await Geolocator.requestPermission();
    }

    if (permission == LocationPermission.denied) {
      Analytics.instance.locationPermission('denied', step: step);
      throw const LocationFailure(LocationProblem.denied);
    }
    if (permission == LocationPermission.deniedForever) {
      Analytics.instance.locationPermission('denied_forever', step: step);
      throw const LocationFailure(LocationProblem.deniedForever);
    }
    Analytics.instance.locationPermission('granted', step: step);

    // 마지막으로 알려진 위치가 있으면 즉시 반환 후 백그라운드에서 고정밀 업데이트
    final lastKnown = await Geolocator.getLastKnownPosition();
    if (lastKnown != null) {
      Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      ).then((position) {
        state = AsyncData(position);
      }).catchError((_) {});
      return lastKnown;
    }

    // 저장된 위치가 없다(처음 실행). 저정밀 요청은 휴대폰에 캐시된 위치가 없으면
    // 답이 없을 수 있으므로 GPS와 Wi-Fi를 모두 쓰는 요청으로 첫 위치를 받는다.
    return Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.high,
      timeLimit: const Duration(seconds: 15),
    );
  }

  static bool _isGranted(LocationPermission p) =>
      p == LocationPermission.always || p == LocationPermission.whileInUse;

  Future<void>? _refreshing;

  /// 위치 새로고침. 이미 하는 중이면 그 결과를 기다린다.
  /// [ask]가 false면 권한이 없어도 요청하지 않는다(설정에서 돌아왔을 때).
  Future<void> refresh({bool ask = true}) =>
      _refreshing ??= _refresh(ask).whenComplete(() => _refreshing = null);

  Future<void> _refresh(bool ask) async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(() => _fetch(ask: ask));
  }

  /// 길찾기 출발지로 쓸 위치. 앱을 켠 뒤 이동했을 수 있어 휴대폰이 아는
  /// 최근 위치를 먼저 쓴다. 권한이 없거나 위치를 모르면 null.
  Future<Position?> forDirections() async {
    try {
      if (!_isGranted(await Geolocator.checkPermission())) return null;
      return await Geolocator.getLastKnownPosition() ?? state.valueOrNull;
    } catch (_) {
      return state.valueOrNull;
    }
  }
}

final locationNotifierProvider =
    AsyncNotifierProvider<LocationNotifier, Position?>(
  () => LocationNotifier(),
);

// ── 위치 스트림 (실시간 추적) ──────────────────────────────────────────────────
final locationStreamProvider = StreamProvider<Position>((ref) {
  return Geolocator.getPositionStream(
    locationSettings: const LocationSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: 50,
    ),
  );
});

// ── 기본 좌표 (위치 권한 없을 때 fallback) ────────────────────────────────────
final mapCenterProvider = Provider<({double lat, double lng})>((ref) {
  return (
    lat: AppConstants.defaultLatitude,
    lng: AppConstants.defaultLongitude,
  );
});
