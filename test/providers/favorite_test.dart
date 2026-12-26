import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:infowash/data/models/car_wash.dart';
import 'package:infowash/providers/favorite_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_backend.dart';

const _key = 'favorite_car_washes';

void main() {
  CarWash cw(String id) => CarWash.fromJson(carWashRow(id));
  Future<List<String>> savedIds() async {
    final prefs = await SharedPreferences.getInstance();
    return [
      for (final s in prefs.getStringList(_key) ?? <String>[])
        (jsonDecode(s) as Map)['id'] as String,
    ];
  }

  ProviderContainer makeContainer() {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    return c;
  }

  test('목록을 다 읽기 전에 추가해도 저장돼 있던 즐겨찾기가 지워지지 않는다', () async {
    await FakeBackend.start(prefs: {
      _key: [jsonEncode(carWashRow('old'))],
    });
    await makeContainer().read(favoriteProvider.notifier).addFavorite(cw('new'));
    expect(await savedIds(), ['new', 'old']);
  });

  test('저장값 하나가 깨져도 나머지는 읽는다', () async {
    await FakeBackend.start(prefs: {
      _key: ['{broken', jsonEncode(carWashRow('ok'))],
    });
    final list = await makeContainer().read(favoriteProvider.future);
    expect(list.map((c) => c.id), ['ok']);
  });

  test('연달아 추가·삭제해도 마지막 상태가 저장된다', () async {
    await FakeBackend.start();
    final c = makeContainer();
    await c.read(favoriteProvider.future);
    final n = c.read(favoriteProvider.notifier);
    await Future.wait([
      n.addFavorite(cw('a')),
      n.addFavorite(cw('b')),
      n.removeFavorite('a'),
    ]);
    expect(c.read(favoriteProvider).value!.map((e) => e.id), ['b']);
    expect(await savedIds(), ['b']);
  });

  test('병합·제외된 곳은 서버의 최신 정보로 바뀐다', () async {
    final backend = await FakeBackend.start(prefs: {
      _key: [
        jsonEncode(carWashRow('dup', name: '옛 이름')),
        jsonEncode(carWashRow('gone')),
        jsonEncode(carWashRow('unknown')),
      ],
    });
    backend.on('/car_wash', (req) {
      final filter = req.url.queryParameters['id'] ?? '';
      return jsonResponse([
        if (filter.contains('dup'))
          carWashRow('dup', status: 'MERGED', mergedInto: 'keep'),
        if (filter.contains('gone')) carWashRow('gone', status: 'EXCLUDED'),
        if (filter.contains('keep')) carWashRow('keep', name: '새 이름'),
      ]);
    });
    final c = makeContainer();
    c.listen(favoriteProvider, (_, __) {});
    await c.read(favoriteProvider.future);
    await FakeBackend.idle();

    final list = c.read(favoriteProvider).value!;
    expect(list.map((e) => e.id), ['keep', 'gone', 'unknown']);
    expect(list.first.name, '새 이름');
    expect(list[1].status, 'EXCLUDED');
    expect(await savedIds(), ['keep', 'gone', 'unknown']);
  });

  test('서버 확인에 실패하면 저장된 즐겨찾기를 그대로 둔다', () async {
    final backend = await FakeBackend.start(prefs: {
      _key: [jsonEncode(carWashRow('a'))],
    });
    backend.offline('/car_wash');
    final c = makeContainer();
    c.listen(favoriteProvider, (_, __) {});
    await c.read(favoriteProvider.future);
    await FakeBackend.idle();
    expect(c.read(favoriteProvider).value!.single.id, 'a');
  });

  test('통신이 끊겨도 로그에 서버 주소를 남기지 않는다', () async {
    final backend = await FakeBackend.start(prefs: {
      _key: [jsonEncode(carWashRow('a'))],
    });
    // 실제 통신 오류처럼 주소가 든 오류를 던진다.
    backend.on('/car_wash',
        (req) => throw http.ClientException('Connection failed', req.url));
    final logs = <String>[];
    final original = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = original);

    final c = makeContainer();
    c.listen(favoriteProvider, (_, __) {});
    await c.read(favoriteProvider.future);
    await FakeBackend.idle();
    expect(logs.where((l) => l.contains('최신 정보 확인 실패')), isNotEmpty);
    expect(logs.join(), isNot(contains('fake.invalid')));
  });
}
