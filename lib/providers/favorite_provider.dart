import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/models/car_wash.dart';
import 'car_wash_provider.dart';

class FavoriteNotifier extends AsyncNotifier<List<CarWash>> {
  static const _key = 'favorite_car_washes';

  @override
  Future<List<CarWash>> build() async {
    final list = await _loadFromPrefs();
    if (list.isNotEmpty) unawaited(_refreshFromServer(list));
    return list;
  }

  Future<List<CarWash>> _loadFromPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final list = <CarWash>[];
    for (final s in prefs.getStringList(_key) ?? const <String>[]) {
      try {
        list.add(CarWash.fromJson(jsonDecode(s) as Map<String, dynamic>));
      } catch (e) {
        // 한 건이 깨졌다고 나머지까지 못 보게 하지 않는다.
        debugPrint('[favorite] 읽을 수 없는 항목을 건너뜀: ${e.runtimeType}');
      }
    }
    return list;
  }

  /// 저장해 둔 정보를 서버의 최신 값으로 바꾼다. 병합된 곳은 남은 곳으로 옮기고,
  /// 영업하지 않는 곳은 지우지 않고 status만 바꿔 화면에서 알린다.
  Future<void> _refreshFromServer(List<CarWash> saved) async {
    try {
      final latest = await ref
          .read(carWashRepositoryProvider)
          .fetchByIds([for (final cw in saved) cw.id]);
      if (latest.isEmpty) return;
      await _update((current) {
        final seen = <String>{};
        return [
          for (final cw in current)
            if (latest[cw.id] ?? cw case final fresh when seen.add(fresh.id))
              fresh,
        ];
      });
    } catch (e) {
      debugPrint('[favorite] 최신 정보 확인 실패(저장된 값 사용): ${e.runtimeType}');
    }
  }

  Future<void> _saving = Future.value();

  /// 화면 상태를 먼저 바꾸고, 저장은 부른 순서대로 한다.
  Future<void> _update(List<CarWash> Function(List<CarWash>) change) async {
    // 아직 읽는 중이면 다 읽을 때까지 기다린다(빈 목록에서 시작하면 덮어쓴다).
    final current = state.valueOrNull ?? await future;
    final updated = change(state.valueOrNull ?? current);
    state = AsyncData(updated);
    final save = _saving.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _key,
        updated.map((cw) => jsonEncode(cw.toJson())).toList(),
      );
    });
    _saving = save.catchError((Object _) {});
    return save;
  }

  Future<void> addFavorite(CarWash carWash) => _update(
        (list) => list.any((cw) => cw.id == carWash.id)
            ? list
            : [carWash, ...list],
      );

  Future<void> removeFavorite(String id) =>
      _update((list) => list.where((cw) => cw.id != id).toList());

  bool isFavorite(String id) =>
      state.valueOrNull?.any((cw) => cw.id == id) ?? false;

  /// 계정 삭제 시 이 기기에 저장된 즐겨찾기를 지운다.
  Future<void> clearAll() => _update((_) => const []);
}

final favoriteProvider =
    AsyncNotifierProvider<FavoriteNotifier, List<CarWash>>(
  () => FavoriteNotifier(),
);
