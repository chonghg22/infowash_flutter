import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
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
  Future<Position?> build() async {
    try {
      return await _fetch(ask: false);
    } catch (_) {
      // 그사이 사용자가 새로 눌렀으면, 앞선 실패를 알리지 않고 그 결과를 따른다.
      if (_refreshing == null) {
        final found = state.hasError ? null : state.valueOrNull;
        if (found == null) rethrow;
        return found;
      }
      await _refreshing;
      if (state.hasError) {
        Error.throwWithStackTrace(state.error!, state.stackTrace!);
      }
      return state.valueOrNull;
    }
  }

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
      _locate(ask: ask)
          .then((position) => state = AsyncData(position))
          .ignore();
      return lastKnown;
    }

    // 저장된 위치가 없다(처음 실행). 저정밀 요청은 휴대폰에 캐시된 위치가 없으면
    // 답이 없을 수 있으므로 GPS와 Wi-Fi를 모두 쓰는 요청으로 첫 위치를 받는다.
    return _firstPosition(ask: ask);
  }

  /// 앱이 보이는 동안 첫 위치를 기다리는 시간.
  static const _waitLimit = Duration(seconds: 15);

  /// 위치 요청을 아예 그만두는 시간. 앱이 보이지 않아도 흐른다.
  static const _requestLimit = Duration(minutes: 2);

  /// 네이티브 쪽은 MainActivity.kt에 있다.
  static const _accuracyChannel =
      MethodChannel('com.infowash.app/location_accuracy');

  /// Google 위치 정확도 창이 떠 있을 수 있는지.
  bool _dialogMayShow = false;

  /// Google 위치 정확도가 켜져 있는지. 창을 띄우지 않고 확인한다.
  /// Google Play 서비스가 없거나 [limit] 안에 답이 없으면 null(모름).
  static Future<bool?> _accuracyOn(Duration limit) async {
    try {
      return await _accuracyChannel.invokeMethod<bool>('isOn').timeout(limit);
    } catch (_) {
      return null;
    }
  }

  /// Google 위치 서비스는 실내에서도 잘 찾지만, 정확도가 꺼져 있으면 켤지 묻는 창을
  /// 띄운다. 그래서 켜져 있을 때와 사용자가 직접 눌렀을 때([ask])만 쓴다.
  Future<Position> _locate({
    required bool ask,
    Duration? checkLimit,
    Duration limit = _requestLimit,
  }) async {
    // iPhone과 iPad에는 Google 위치 정확도가 없다.
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return _request(google: false, limit: limit);
    }
    // 자동으로 찾을 때는 늦더라도 확인을 더 기다린다. 모르면 실내에서 못 찾을 수 있다.
    checkLimit ??= Duration(seconds: ask ? 1 : 3);
    final accuracyOn = await _accuracyOn(checkLimit) ?? false;
    if (ask || accuracyOn) {
      _dialogMayShow = !accuracyOn;
      try {
        return await _request(google: true, limit: limit);
      } on LocationServiceDisabledException {
        // 창을 거절해도 같은 오류가 온다. 휴대폰 위치가 켜져 있으면 다른 방법으로 받는다.
        if (!await Geolocator.isLocationServiceEnabled()) {
          throw const LocationFailure(LocationProblem.serviceOff);
        }
      } finally {
        _dialogMayShow = false;
      }
    }
    return _request(google: false, limit: limit);
  }

  /// 답을 기다리는 요청(키는 Google 위치 서비스를 쓰는지).
  final _requests = <bool, Future<Position>>{};

  /// 같은 방법으로 이미 찾는 중이면 그 결과를 함께 쓴다. 겹쳐 요청하면 창도 겹쳐 뜬다.
  Future<Position> _request({
    required bool google,
    required Duration limit,
  }) async {
    final running = _requests[google];
    if (running != null) {
      try {
        return await running;
      } on TimeoutException {
        // 먼저 시작한 요청의 남은 시간이 짧았다. 새로 요청한다.
      }
    }
    return _requests[google] ??= Geolocator.getCurrentPosition(
      locationSettings: AndroidSettings(
        accuracy: LocationAccuracy.high,
        forceLocationManager: !google,
        timeLimit: limit,
      ),
    ).whenComplete(() {
      _requests.remove(google);
    });
  }

  /// [_waitLimit]까지만 기다린다. 창을 읽는 동안은 세지 않고, 그 뒤에 온 위치도 쓴다.
  Future<Position> _firstPosition({required bool ask}) {
    final result = Completer<Position>();
    var left = _waitLimit.inSeconds;
    var dialogSeen = false;
    final ticks = Timer.periodic(const Duration(seconds: 1), (ticks) {
      final app = WidgetsBinding.instance.lifecycleState;
      if (app == AppLifecycleState.inactive) {
        // 정확도 창은 앱 위에 뜨는 다른 화면이다. 화면을 나눠 다른 앱을 만질 때도
        // 같은 상태가 되므로, 창이 떠 있을 수 있을 때만 멈춘다.
        if (_dialogMayShow) {
          dialogSeen = true;
          return;
        }
      } else if (app != null && app != AppLifecycleState.resumed) {
        return;
      } else if (dialogSeen) {
        _dialogMayShow = false;
      }
      if (--left > 0) return;
      ticks.cancel();
      result.completeError(TimeoutException('위치를 받지 못함', _waitLimit));
    });
    _locate(ask: ask).then(
      (position) {
        ticks.cancel();
        if (!result.isCompleted) {
          result.complete(position);
        } else if (state.hasError) {
          state = AsyncData(position);
        }
      },
      onError: (Object error, StackTrace stack) {
        ticks.cancel();
        if (!result.isCompleted) result.completeError(error, stack);
      },
    ).ignore();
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
    final next = await AsyncValue.guard(() => _fetch(ask: ask));
    // 기다리는 사이 앞선 요청이 위치를 받았으면, 이번에 못 찾았다고 지우지 않는다.
    if (!state.isLoading &&
        next.hasError &&
        LocationFailure.of(next.error) == LocationProblem.unavailable) {
      return;
    }
    state = next;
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
      const limit = Duration(seconds: 3);
      return await _locate(
        ask: false,
        checkLimit: const Duration(seconds: 1),
        limit: limit,
      ).timeout(limit);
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
