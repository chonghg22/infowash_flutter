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
  @override
  Future<Position?> build() => _fetch();

  Future<Position?> _fetch() async {
    // 위치 서비스 활성화 확인
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      Analytics.instance.locationPermission('service_off', step: 'already');
      throw const LocationFailure(LocationProblem.serviceOff);
    }

    // 권한 확인 및 요청
    var permission = await Geolocator.checkPermission();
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

    // 처음 실행: 저정밀로 빠르게 가져오기
    return Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.low,
      timeLimit: const Duration(seconds: 10),
    );
  }

  Future<void>? _refreshing;

  /// 위치 새로고침. 이미 하는 중이면 그 결과를 기다린다.
  Future<void> refresh() =>
      _refreshing ??= _refresh().whenComplete(() => _refreshing = null);

  Future<void> _refresh() async {
    state = const AsyncLoading();
    state = await AsyncValue.guard(_fetch);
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
