import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 첫 실행 안내에서 '내 위치로 찾기'나 지역을 이미 골랐는지.
/// 한 번 고르면 다시 묻지 않는다.
class LocationGuideNotifier extends AsyncNotifier<bool> {
  static const _key = 'location_guide_done';

  @override
  Future<bool> build() async =>
      (await SharedPreferences.getInstance()).getBool(_key) ?? false;

  Future<void> markDone() async {
    if (state.valueOrNull ?? false) return;
    state = const AsyncData(true);
    await (await SharedPreferences.getInstance()).setBool(_key, true);
  }
}

final locationGuideProvider =
    AsyncNotifierProvider<LocationGuideNotifier, bool>(
  LocationGuideNotifier.new,
);
