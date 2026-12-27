import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/providers/block_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _saved(String id, String nickname) =>
    jsonEncode({'id': id, 'nickname': nickname});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ProviderContainer container() {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    return c;
  }

  List<String> ids(ProviderContainer c) =>
      [for (final u in c.read(blockListProvider)) u.id];

  test('차단과 해제는 앱을 다시 켜도 남는다', () async {
    SharedPreferences.setMockInitialValues({});
    final first = container();
    await first
        .read(blockListProvider.notifier)
        .block(const BlockedUser(id: 'a', nickname: '작성자A'));

    final second = container();
    second.read(blockListProvider);
    await pumpEventQueue();
    expect(second.read(blockListProvider).single.nickname, '작성자A');
    await second.read(blockListProvider.notifier).unblock('a');

    final third = container();
    third.read(blockListProvider);
    await pumpEventQueue();
    expect(ids(third), isEmpty);
  });

  test('저장된 목록을 읽기 전에 차단해도 앞서 차단한 사람이 남는다', () async {
    SharedPreferences.setMockInitialValues({
      'blocked_users': [_saved('a', '작성자A')],
    });
    final c = container();
    await c
        .read(blockListProvider.notifier)
        .block(const BlockedUser(id: 'b', nickname: '작성자B'));
    expect(ids(c), ['a', 'b']);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('blocked_users'), hasLength(2));
  });

  test('같은 사람을 두 번 차단해도 한 번만 남고, 이름은 나중 것이다', () async {
    SharedPreferences.setMockInitialValues({});
    final c = container();
    final notifier = c.read(blockListProvider.notifier);
    await Future.wait([
      notifier.block(const BlockedUser(id: 'a', nickname: '옛 이름')),
      notifier.block(const BlockedUser(id: 'a', nickname: '새 이름')),
    ]);
    expect(c.read(blockListProvider).single.nickname, '새 이름');
  });

  test('읽을 수 없는 값이 섞여도 나머지는 읽는다', () async {
    SharedPreferences.setMockInitialValues({
      'blocked_users': ['깨진 값', '{"id":1}', _saved('a', '작성자A')],
    });
    final c = container();
    c.read(blockListProvider);
    await pumpEventQueue();
    expect(ids(c), ['a']);
  });
}
