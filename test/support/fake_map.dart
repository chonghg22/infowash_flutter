import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_naver_map/flutter_naver_map.dart';
// ignore: implementation_imports
import 'package:flutter_naver_map/src/util/math.dart';

/// 네이버 지도 대신 쓰는 가짜 지도. 카메라와 마커만 흉내 낸다.
class FakeMap {
  late final controller = FakeMapController(() => _onCameraIdle?.call());
  void Function(NaverMapController)? _onMapReady;
  void Function(NCameraUpdateReason, bool)? _onCameraChange;
  VoidCallback? _onCameraIdle;
  VoidCallback? _onMapLoaded;

  Widget build({
    required NaverMapViewOptions options,
    required void Function(NaverMapController) onMapReady,
    required void Function(NCameraUpdateReason, bool) onCameraChange,
    required VoidCallback onCameraIdle,
    required VoidCallback onMapLoaded,
    required VoidCallback onMapTapped,
  }) {
    _onMapReady = onMapReady;
    _onCameraChange = onCameraChange;
    _onCameraIdle = onCameraIdle;
    _onMapLoaded = onMapLoaded;
    return const SizedBox.expand();
  }

  void ready() => _onMapReady!(controller);

  /// 지도 그림까지 다 불러온 상황(오프라인이면 오지 않는다).
  void loaded() => _onMapLoaded!();

  /// 사용자가 손으로 지도를 옮긴 상황.
  void drag(double lat, double lng, {double zoom = 14}) {
    controller.position = NCameraPosition(target: NLatLng(lat, lng), zoom: zoom);
    _onCameraChange!(NCameraUpdateReason.gesture, false);
    _onCameraIdle!();
  }

  void idle() => _onCameraIdle!();
}

class FakeMapController implements NaverMapController {
  FakeMapController(this._onMoved);
  final VoidCallback _onMoved;

  NCameraPosition position =
      const NCameraPosition(target: NLatLng(37.5665, 126.978), zoom: 12);

  /// 값이 있으면 [getCameraPosition] 응답을 이 시점까지 미룬다.
  Completer<void>? hold;
  int cameraUpdates = 0;
  int markerDraws = 0;
  Set<NAddableOverlay> overlays = {};

  @override
  Future<NCameraPosition> getCameraPosition() async {
    await hold?.future;
    return position;
  }

  @override
  Future<bool> updateCamera(NCameraUpdate update) async {
    cameraUpdates++;
    final to = update.toNPayload().map;
    final target = to['target'] as Map?;
    position = NCameraPosition(
      target: target == null
          ? position.target
          : NLatLng(target['lat'] as double, target['lng'] as double),
      zoom: to['zoom'] as double? ?? position.zoom,
    );
    _onMoved();
    return false;
  }

  @override
  Future<void> clearOverlays({NOverlayType? type}) async => overlays = {};

  @override
  Future<void> addOverlayAll(Set<NAddableOverlay> added) async {
    markerDraws++;
    overlays = {...overlays, ...added};
  }

  @override
  double getMeterPerDpAtLatitude({
    required double latitude,
    required double zoom,
  }) =>
      MathUtil.calcMeterPerDp(latitude, zoom);

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}
