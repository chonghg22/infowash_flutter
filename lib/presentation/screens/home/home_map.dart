import 'package:flutter/widgets.dart';
import 'package:flutter_naver_map/flutter_naver_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 홈 화면이 그리는 지도. 네이버 지도는 실제 기기에서만 그려지므로
/// 테스트에서는 이 provider를 바꿔 홈 화면의 동작만 확인한다.
typedef HomeMapBuilder = Widget Function({
  required NaverMapViewOptions options,
  required void Function(NaverMapController controller) onMapReady,
  required void Function(NCameraUpdateReason reason, bool animated)
      onCameraChange,
  required VoidCallback onCameraIdle,
  required VoidCallback onMapLoaded,
  required VoidCallback onMapTapped,
});

final homeMapBuilderProvider = Provider<HomeMapBuilder>(
  (ref) => ({
    required options,
    required onMapReady,
    required onCameraChange,
    required onCameraIdle,
    required onMapLoaded,
    required onMapTapped,
  }) =>
      NaverMap(
        options: options,
        onMapReady: onMapReady,
        onCameraChange: onCameraChange,
        onCameraIdle: onCameraIdle,
        onMapLoaded: onMapLoaded,
        onMapTapped: (_, __) => onMapTapped(),
      ),
);
