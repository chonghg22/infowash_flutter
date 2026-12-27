import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
      // 누른 적 없는 창이 뒤늦게 뜨지 않게, 창을 띄우지 않는 방법으로 받는다.
      _withoutDialog(const Duration(seconds: 30))
          .then((position) {
            state = AsyncData(position);
          })
          .catchError((_) {});
      return lastKnown;
    }

    // 저장된 위치가 없다(처음 실행). 저정밀 요청은 휴대폰에 캐시된 위치가 없으면
    // 답이 없을 수 있으므로 GPS와 Wi-Fi를 모두 쓰는 요청으로 첫 위치를 받는다.
    return _locating ??= _firstPosition().whenComplete(() => _locating = null);
  }

  /// 첫 위치를 받는 중. 겹쳐 요청하면 정확도 창도 겹쳐 뜬다.
  Future<Position>? _locating;

  /// Google 위치 정확도 창을 거절한 적이 있는지.
  static const _declinedKey = 'location_accuracy_declined';

  /// 앱이 앞에 있는 동안 위치를 기다리는 시간.
  static const _waitLimit = Duration(seconds: 15);

  /// 창을 띄운 요청을 아예 그만두는 시간. 앱이 앞에 없어도 흐른다.
  static const _dialogLimit = Duration(minutes: 2);

  Future<Position> _firstPosition() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(_declinedKey) ?? false)) {
      try {
        // Google 위치 정확도가 꺼져 있으면 이 요청이 켤지 묻는 창을 띄운다.
        return await _whileInForeground(
          Geolocator.getCurrentPosition(
            locationSettings: AndroidSettings(
              accuracy: LocationAccuracy.high,
              timeLimit: _dialogLimit,
            ),
          ),
          _waitLimit,
        );
      } on LocationServiceDisabledException {
        // 창을 거절해도 같은 오류가 온다. 휴대폰 위치가 켜져 있으면 거절한 것이다.
        if (!await Geolocator.isLocationServiceEnabled()) {
          throw const LocationFailure(LocationProblem.serviceOff);
        }
        await prefs.setBool(_declinedKey, true);
      }
    }
    return _withoutDialog(_waitLimit);
  }

  /// Google 위치 서비스를 거치지 않아 정확도 창이 뜨지 않는다.
  static Future<Position> _withoutDialog(Duration timeLimit) =>
      Geolocator.getCurrentPosition(
        locationSettings: AndroidSettings(
          accuracy: LocationAccuracy.high,
          forceLocationManager: true,
          timeLimit: timeLimit,
        ),
      );

  /// [budget]은 앱이 앞에 있는 동안에만 흐른다. 정확도 창은 앱 위에 뜨는 다른
  /// 화면이라, 창을 읽는 동안은 세지 않는다.
  static Future<T> _whileInForeground<T>(Future<T> future, Duration budget) {
    final result = Completer<T>();
    var left = budget.inSeconds;
    final ticks = Timer.periodic(const Duration(seconds: 1), (ticks) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != null && state != AppLifecycleState.resumed) return;
      if (--left > 0) return;
      ticks.cancel();
      result.completeError(TimeoutException('위치를 받지 못함', budget));
    });
    future.then(
      (value) {
        ticks.cancel();
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        ticks.cancel();
        if (!result.isCompleted) result.completeError(error, stack);
      },
    );
    return result.future;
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

  /// 길찾기 출발지로 쓸 수 있는 위치의 나이. 이보다 오래됐으면 이미 이동했을 수 있다.
  static const _maxOriginAge = Duration(minutes: 2);

  /// 휴대폰이 아는 위치와 앱이 받아 둔 위치 중 더 최근 것.
  /// 권한이 없거나 둘 다 오래됐으면 null.
  Future<Position?> recentPosition() async {
    try {
      if (!_isGranted(await Geolocator.checkPermission())) return null;
      Position? latest = state.valueOrNull;
      final known = await Geolocator.getLastKnownPosition();
      if (known != null &&
          (latest == null || known.timestamp.isAfter(latest.timestamp))) {
        latest = known;
      }
      if (latest == null) return null;
      final age = DateTime.now().difference(latest.timestamp);
      return age <= _maxOriginAge ? latest : null;
    } catch (_) {
      return null;
    }
  }

  /// 권한을 묻거나 설정을 열지 않고 위치를 새로 받을 수 있는지.
  Future<bool> canLocate() async {
    try {
      return _isGranted(await Geolocator.checkPermission()) &&
          await Geolocator.isLocationServiceEnabled();
    } catch (_) {
      return false;
    }
  }

  /// 길찾기 출발지로 쓸 위치를 짧게 새로 받는다. 못 받으면 null.
  Future<Position?> freshPosition() async {
    try {
      return await _withoutDialog(const Duration(seconds: 3));
    } catch (_) {
      return null;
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
