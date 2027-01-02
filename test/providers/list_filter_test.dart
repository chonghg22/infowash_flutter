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
    await FakeBackend.idle();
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

  group('전남광주통합특별시', () {
    Future<ProviderContainer> open() async {
      const merged = '전남광주통합특별시';
      final c = ProviderContainer(overrides: [
        allCarWashListProvider.overrideWith((ref) async => [
              for (final (id, road) in [
                ('gj', '$merged 북구 시험로 1'),
                ('sc', '$merged 순천시 시험로 1'),
                ('old', '광주 서구 시험로 1'),
                ('dg', '대구광역시 북구 시험로 1'),
              ])
                CarWash.fromJson(carWashRow(id,
                    name: '워시 $id', address: road, roadAddress: road)),
            ]),
      ]);
      addTearDown(c.dispose);
      c.listen(filteredCarWashListProvider, (_, __) {});
      await FakeBackend.idle();
      return c;
    }

    Set<String> ids(ProviderContainer c, ListFilterState filter) {
      c.read(listFilterStateProvider.notifier).state = filter;
      return {
        for (final e in c.read(filteredCarWashListProvider).value!) e.id,
      };
    }

    test('광주와 전남을 고르면 각각의 곳만 나온다', () async {
      final c = await open();
      expect(ids(c, const ListFilterState(selectedCity: '광주')), {'gj', 'old'});
      expect(ids(c, const ListFilterState(selectedCity: '전남')), {'sc'});
      expect(c.read(districtListProvider('광주')), ['북구', '서구']);
      expect(c.read(districtListProvider('전남')), ['순천시']);
      expect(
        ids(c,
            const ListFilterState(selectedCity: '대구', selectedDistrict: '북구')),
        {'dg'},
      );
    });

    test('검색도 통합 이름에 든 글자가 아니라 지역으로 찾는다', () async {
      final c = await open();
      Set<String> find(String q) => ids(c, ListFilterState(searchQuery: q));
      expect(find('광주'), {'gj', 'old'});
      expect(find('전남'), {'sc'});
      expect(find('광주 북구'), {'gj'});
      expect(find('순천'), {'sc'});
      expect(find('전남광주통합특별시'), {'gj', 'sc'});
    });
  });
}
