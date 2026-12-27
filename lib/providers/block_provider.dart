import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 이 기기에서 차단한 작성자. 닉네임은 차단 목록에 보여 줄 이름이다.
@immutable
class BlockedUser {
  const BlockedUser({required this.id, required this.nickname});

  final String id;
  final String nickname;

  String _encode() => jsonEncode({'id': id, 'nickname': nickname});

  static BlockedUser? _decode(String raw) {
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return BlockedUser(
        id: json['id'] as String,
        nickname: json['nickname'] as String,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 차단한 작성자 목록. 로그인과 관계없이 이 기기에 저장한다.
class BlockListNotifier extends StateNotifier<List<BlockedUser>> {
  BlockListNotifier() : super(const []) {
    _ready();
  }

  static const _key = 'blocked_users';

  Future<bool>? _loading;

  /// 저장된 목록을 다 읽었는지. 앞서 실패했으면 다시 읽는다.
  Future<bool> _ready() async {
    final loading = _loading ??= _load();
    if (await loading) return true;
    if (identical(_loading, loading)) _loading = null;
    return false;
  }

  Future<bool> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_key) ?? const [];
      if (!mounted) return true;
      state = [for (final raw in saved) ?BlockedUser._decode(raw)];
      return true;
    } catch (e) {
      debugPrint('차단 목록 읽기 실패: ${e.runtimeType}');
      return false;
    }
  }

  Future<void> block(BlockedUser user) => _update(
        (list) => [
          for (final u in list)
            if (u.id != user.id) u,
          user,
        ],
      );

  Future<void> unblock(String userId) =>
      _update((list) => [
            for (final u in list)
              if (u.id != userId) u,
          ]);

  /// 읽거나 저장하지 못하면 화면도 되돌리고 오류를 낸다.
  Future<void> _update(
    List<BlockedUser> Function(List<BlockedUser>) change,
  ) async {
    // 읽지 못한 채 저장하면 앞서 차단한 사람이 지워진다.
    if (!await _ready()) throw Exception('차단 목록을 읽지 못함');
    final before = state;
    final next = state = change(before);
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = await prefs
          .setStringList(_key, [for (final u in next) u._encode()]);
      if (!saved) throw Exception('차단 목록을 저장하지 못함');
    } catch (_) {
      if (mounted) state = before;
      rethrow;
    }
  }

  /// 계정 삭제 시 이 기기에 저장된 차단 목록을 지운다.
  Future<void> clear() async {
    await _ready();
    state = const [];
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}

final blockListProvider =
    StateNotifierProvider<BlockListNotifier, List<BlockedUser>>((ref) {
  return BlockListNotifier();
});
