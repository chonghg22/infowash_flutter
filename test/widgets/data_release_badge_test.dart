import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/data/models/car_wash.dart';
import 'package:infowash/presentation/widgets/car_wash_card.dart';
import 'package:infowash/presentation/widgets/data_release_badge.dart';
import 'package:infowash/providers/data_release_provider.dart';

Widget _app(Override o, Widget child) => ProviderScope(
  overrides: [o],
  child: MaterialApp(home: Scaffold(body: child)),
);

const _cw = CarWash(id: '1', name: '테스트세차장', address: '서구', lat: 0, lng: 0);

void main() {
  testWidgets('shows release month when available', (t) async {
    await t.pumpWidget(
      _app(
        dataReleaseDateProvider.overrideWith(
          (_) async => DateTime(2026, 12, 1),
        ),
        const CarWashCard(carWash: _cw),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('정보 기준일 2026-12'), findsOneWidget);
    expect(find.text('운영중'), findsNothing);
  });

  testWidgets('hidden when no release (table missing / empty)', (t) async {
    await t.pumpWidget(
      _app(
        dataReleaseDateProvider.overrideWith((_) async => null),
        const CarWashCard(carWash: _cw),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('정보 기준일'), findsNothing);
    expect(find.text('운영중'), findsNothing);
    expect(find.text('테스트세차장'), findsOneWidget);
  });

  testWidgets('hidden on provider error, app does not break', (t) async {
    await t.pumpWidget(
      _app(
        dataReleaseDateProvider.overrideWith((_) async => throw Exception('x')),
        const DataReleaseBadge(large: true),
      ),
    );
    await t.pumpAndSettle();
    expect(find.textContaining('정보 기준일'), findsNothing);
    expect(t.takeException(), isNull);
  });

  test('hasAnyFacility', () {
    expect(_cw.hasAnyFacility, isFalse);
    expect(_cw.copyWith(hasToilet: true).hasAnyFacility, isTrue);
  });
}
