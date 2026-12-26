import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/data/models/car_wash.dart';
import 'package:infowash/providers/list_provider.dart';

import '../support/fake_backend.dart';

void main() {
  Future<List<String>> search(String q) async {
    final c = ProviderContainer(overrides: [
      allCarWashListProvider.overrideWith((ref) async => [
            CarWash.fromJson(carWashRow('cb',
                name: '워시존', address: '충청북도 청주시 상당구 1')),
            CarWash.fromJson(
                carWashRow('gn', name: '반짝 셀프세차', address: '서울 강남구 2')),
          ]),
    ]);
    addTearDown(c.dispose);
    c.listen(filteredCarWashListProvider, (_, __) {});
    c.read(listFilterStateProvider.notifier).state =
        ListFilterState(searchQuery: q);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    return [
      for (final e in c.read(filteredCarWashListProvider).value!) e.id,
    ];
  }

  setUp(() => FakeBackend.start());

  test('앞뒤 공백이 있어도 찾는다', () async {
    expect(await search('워시존 '), ['cb']);
    expect(await search('  '), ['cb', 'gn']);
  });

  test('지역 약칭으로 정식 명칭 주소를 찾는다', () async {
    expect(await search('충북'), ['cb']);
    expect(await search('충북 청주'), ['cb']);
  });

  test('지역과 이름을 함께 쳐도 찾는다', () async {
    expect(await search('강남 셀프'), ['gn']);
    expect(await search('강남 워시존'), isEmpty);
  });
}
