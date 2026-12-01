import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/data/repositories/car_wash_repository.dart';

void main() {
  List<Map<String, dynamic>> rows(int n) =>
      List.generate(n, (i) => {'id': 'r$i'});

  Future<List<Map<String, dynamic>>> run(int total, {int serverMax = 1000}) {
    final all = rows(total);
    return CarWashRepository.readAllPages((from, to) async {
      if (from >= all.length) return [];
      final end = [
        to + 1,
        all.length,
        from + serverMax,
      ].reduce((a, b) => a < b ? a : b);
      return all.sublist(from, end);
    });
  }

  test('reads past the 1,000-row cap', () async {
    final got = await run(2599);
    expect(got, hasLength(2599));
    expect(got.map((r) => r['id']).toSet(), hasLength(2599));
    expect(got.last['id'], 'r2598');
  });

  test('exact multiple of page size', () async {
    expect(await run(2000), hasLength(2000));
  });

  test('empty table', () async {
    expect(await run(0), isEmpty);
  });

  test(
    'server max rows smaller than page size still reads everything',
    () async {
      final got = await run(2599, serverMax: 500);
      expect(got, hasLength(2599));
      expect(got.map((r) => r['id']).toSet(), hasLength(2599));
    },
  );
}
