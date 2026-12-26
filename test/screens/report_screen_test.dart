import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/data/repositories/review_repository.dart';
import 'package:infowash/presentation/screens/report/report_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

const _duplicateId = {
  'code': '23505',
  'message': 'duplicate key value violates unique constraint "report_pkey"',
};

void main() {
  Future<FakeBackend> open(WidgetTester tester) async {
    final backend = (await tester.runAsync(FakeBackend.start))!;
    final c = await pumpApp(tester, location: AppRoutes.list);
    c.read(appRouterProvider).push(
      AppRoutes.report,
      extra: {'carWashId': 'x'},
    );
    await settle(tester);
    await tester.tap(find.text('폐업/이전'));
    await tester.enterText(find.byType(TextField), '문을 닫았어요');
    return backend;
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.ensureVisible(find.text('제출하기'));
    await tester.tap(find.text('제출하기'));
    await settle(tester);
  }

  List<Map<String, dynamic>> sent(FakeBackend backend) => [
        for (final r in backend.to('/report'))
          switch (jsonDecode(r.body)) {
            [final Map<String, dynamic> row] => row,
            final row => row as Map<String, dynamic>,
          },
      ];

  testWidgets('로그인하지 않아도 제보를 등록한다', (tester) async {
    final backend = await open(tester);
    await submit(tester);
    final row = sent(backend).single;
    expect(row['id'], matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(row['car_wash_id'], 'x');
    expect(row['user_id'], isNull);
    expect((row['data'] as Map)['content'], '[폐업/이전] 문을 닫았어요');
    expect(find.byType(ReportScreen), findsNothing);
    expect(find.textContaining('접수되었습니다'), findsOneWidget);
  });

  testWidgets('실패한 뒤 다시 보내면 같은 id를 쓰고, 이미 저장됐으면 성공으로 본다', (tester) async {
    final backend = await open(tester);
    backend.offline('/report');
    await submit(tester);
    expect(find.byType(ReportScreen), findsOneWidget);

    backend.json('/report', _duplicateId, status: 409);
    await submit(tester);
    final rows = sent(backend);
    expect(rows, hasLength(2));
    expect(rows[1]['id'], rows[0]['id']);
    expect(find.byType(ReportScreen), findsNothing);
  });

  testWidgets('다른 중복 제한에 걸리면 실패로 알린다', (tester) async {
    final backend = await open(tester);
    backend.json(
      '/report',
      {
        'code': '23505',
        'message':
            'duplicate key value violates unique constraint "report_daily_key"',
      },
      status: 409,
    );
    await submit(tester);
    expect(find.byType(ReportScreen), findsOneWidget);
    expect(find.textContaining('접수하지 못했어요'), findsOneWidget);
  });

  testWidgets('내용을 고쳐 보내면 새 id를 쓴다', (tester) async {
    final backend = await open(tester);
    backend.offline('/report');
    await submit(tester);
    await tester.enterText(find.byType(TextField), '이전했어요');
    await submit(tester);
    final rows = sent(backend);
    expect(rows[1]['id'], isNot(rows[0]['id']));
  });

  test('기본 키 중복만 이미 저장된 것으로 본다', () {
    bool saved(String code, String message) =>
        isAlreadySaved(PostgrestException(message: message, code: code));
    expect(saved('23505', 'violates unique constraint "review_pkey"'), isTrue);
    expect(saved('23505', 'violates unique constraint "review_key"'), isFalse);
    expect(saved('23503', 'violates foreign key "report_pkey"'), isFalse);
  });
}
