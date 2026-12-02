import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/providers/data_release_provider.dart';

void main() {
  test('uses collected_at of the latest APPLIED row', () {
    final d = parseDataReleaseDate([
      {
        'id': '2026-12',
        'collected_at': '2026-12-01T00:00:00Z',
        'applied_at': '2026-12-03T00:00:00Z',
      },
    ]);
    expect(d, isNotNull);
    expect(d!.toUtc(), DateTime.utc(2026, 12, 1));
  });

  test('falls back to applied_at', () {
    final d = parseDataReleaseDate([
      {
        'id': '2026-12',
        'collected_at': null,
        'applied_at': '2026-11-30T23:00:00Z',
      },
    ]);
    expect(d!.toUtc(), DateTime.utc(2026, 11, 30, 23));
  });

  test('no rows / bad values → null (badge hidden)', () {
    expect(parseDataReleaseDate([]), isNull);
    expect(
      parseDataReleaseDate([
        {'id': 'x'},
      ]),
      isNull,
    );
    expect(
      parseDataReleaseDate([
        {'collected_at': 'not-a-date'},
      ]),
      isNull,
    );
    expect(parseDataReleaseDate(['oops']), isNull);
  });

  test('label format', () {
    expect(formatDataReleaseLabel(DateTime(2026, 3, 15)), '정보 기준일 2026-03');
    expect(formatDataReleaseLabel(DateTime(2026, 12, 1)), '정보 기준일 2026-12');
  });
}
