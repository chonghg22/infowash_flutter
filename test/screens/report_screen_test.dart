import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/data/repositories/review_repository.dart';
import 'package:infowash/presentation/screens/auth/login_screen.dart';
import 'package:infowash/presentation/screens/detail/detail_screen.dart';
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
    final backend =
        (await tester.runAsync(() => FakeBackend.start(signedIn: true)))!;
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

  Future<FakeBackend> openDetail(
    WidgetTester tester, {
    bool signedIn = false,
  }) async {
    final backend = (await tester
        .runAsync(() => FakeBackend.start(signedIn: signedIn)))!;
    backend.on(
      '/car_wash',
      (req) => jsonResponse([
        if (req.url.queryParameters['id'] != null) carWashRow('x'),
      ]),
    );
    await pumpApp(tester, location: '/detail/x');
    return backend;
  }

  Future<void> tapReport(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      find.text('정보 수정 제보'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    // 하단 고정 버튼에 가리지 않게 화면 가운데로 올린다.
    await Scrollable.ensureVisible(
      tester.element(find.text('정보 수정 제보')),
      alignment: 0.5,
    );
    await tester.pump();
    await tester.tap(find.text('정보 수정 제보'));
    await settle(tester);
  }

  Future<void> logIn(
    WidgetTester tester, [
    String id = FakeBackend.userId,
  ]) async {
    final session = FakeBackend.sessionJson();
    (session['user'] as Map)['id'] = id;
    await tester.runAsync(() => Supabase.instance.client.auth
        .recoverSession(jsonEncode(session)));
    // 브라우저에서 돌아온 링크로 로그인하면 이 이벤트가 온다.
    Supabase.instance.client.auth
        // ignore: invalid_use_of_internal_member
        .notifyAllSubscribers(AuthChangeEvent.signedIn);
    await settle(tester);
  }

  Future<void> logOut(WidgetTester tester) async {
    await tester.runAsync(() => Supabase.instance.client.auth
        .signOut(scope: SignOutScope.local));
    await settle(tester);
  }

  Future<void> fill(WidgetTester tester) async {
    await tester.tap(find.text('폐업/이전'));
    await tester.enterText(find.byType(TextField), '문을 닫았어요');
  }

  void expectDraftKept(WidgetTester tester) {
    expect(find.byType(ReportScreen), findsOneWidget);
    expect(find.text('문을 닫았어요'), findsOneWidget);
    final chip = find.widgetWithText(ChoiceChip, '폐업/이전');
    expect(tester.widget<ChoiceChip>(chip).selected, isTrue);
  }

  testWidgets('로그인한 사람은 상세에서 바로 제보를 쓰고 보낸다', (tester) async {
    final backend = await openDetail(tester, signedIn: true);
    await tapReport(tester);
    expect(find.byType(LoginScreen), findsNothing);
    await fill(tester);
    await submit(tester);
    final row = sent(backend).single;
    expect(row['id'], matches(RegExp(r'^[0-9a-f-]{36}$')));
    expect(row['car_wash_id'], 'x');
    expect(row['user_id'], FakeBackend.userId);
    expect((row['data'] as Map)['content'], '[폐업/이전] 문을 닫았어요');
    expect(find.byType(ReportScreen), findsNothing);
    expect(find.textContaining('접수되었습니다'), findsOneWidget);
  });

  testWidgets('로그인하지 않으면 제보 화면 전에 로그인을 안내하고, 로그인하면 이어 쓴다',
      (tester) async {
    final backend = await openDetail(tester);
    await tapReport(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text(reportLoginMessage), findsOneWidget);
    expect(find.byType(ReportScreen), findsNothing);

    await logIn(tester);
    expect(find.byType(LoginScreen), findsNothing);
    expect(find.byType(ReportScreen), findsOneWidget);
    await fill(tester);
    await submit(tester);
    expect(sent(backend).single['user_id'], FakeBackend.userId);
    expect(find.byType(ReportScreen), findsNothing);
    expect(find.byType(DetailScreen), findsOneWidget);
  });

  for (final (name, cancel) in <(String, Future<void> Function(WidgetTester))>[
    ('취소 버튼', (t) => t.tap(find.text('취소'))),
    ('뒤로 가기', (t) async => t.binding.handlePopRoute()),
  ]) {
    testWidgets('로그인 창을 $name(으)로 닫으면 상세에 머문다', (tester) async {
      final backend = await openDetail(tester);
      await tapReport(tester);
      await cancel(tester);
      await settle(tester);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.byType(ReportScreen), findsNothing);
      expect(find.byType(DetailScreen), findsOneWidget);
      expect(sent(backend), isEmpty);

      // 창을 닫은 뒤에 로그인해도 제보 화면이 갑자기 열리지 않는다.
      await logIn(tester);
      expect(find.byType(ReportScreen), findsNothing);
    });
  }

  testWidgets('작성 중에 로그인이 풀리면 보내지 않고 안내하며 쓴 내용을 지킨다', (tester) async {
    final backend = await open(tester);
    await logOut(tester);
    expectDraftKept(tester);

    await submit(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text(reportLoginMessage), findsOneWidget);
    expect(sent(backend), isEmpty);

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(LoginScreen), findsNothing);
    expectDraftKept(tester);

    await submit(tester);
    await logIn(tester);
    expect(find.byType(LoginScreen), findsNothing);
    expectDraftKept(tester);
    expect(sent(backend), isEmpty);

    await submit(tester);
    expect(sent(backend).single['user_id'], FakeBackend.userId);
    expect(find.byType(ReportScreen), findsNothing);
  });

  for (final wait in [0, 60, 150]) {
    testWidgets('로그인 창을 닫는 사이 로그인이 끝나도 쓰던 제보는 남는다($wait ms)', (tester) async {
      await open(tester);
      await logOut(tester);
      await submit(tester);
      await tester.tap(find.text('취소'));
      await tester.pump();
      await tester.pump(Duration(milliseconds: wait));
      await logIn(tester);
      expect(find.byType(LoginScreen), findsNothing);
      expectDraftKept(tester);
    });

    testWidgets('상세에서 취소하는 사이 로그인이 끝나면 상세에 머문다($wait ms)', (tester) async {
      await openDetail(tester);
      await tapReport(tester);
      await tester.tap(find.text('취소'));
      await tester.pump();
      await tester.pump(Duration(milliseconds: wait));
      await logIn(tester);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.byType(ReportScreen), findsNothing);
      expect(find.byType(DetailScreen), findsOneWidget);
    });
  }

  testWidgets('다른 계정으로 바꿔 같은 내용을 보내면 새 id로 보낸다', (tester) async {
    const other = '22222222-2222-4222-8222-222222222222';
    final backend = await open(tester);
    backend.offline('/report');
    await submit(tester);
    await logOut(tester);
    await logIn(tester, other);
    await submit(tester);
    await logOut(tester);
    await logIn(tester);
    await submit(tester);
    final rows = sent(backend);
    expect([for (final row in rows) row['user_id']],
        [FakeBackend.userId, other, FakeBackend.userId]);
    expect(rows[1]['id'], isNot(rows[0]['id']));
    // 처음 계정으로 돌아오면 처음 id를 다시 쓴다.
    expect(rows[2]['id'], rows[0]['id']);
  });

  testWidgets('보낼 때 로그인 갱신이 거절돼도 로그인 없이 보내지 않는다', (tester) async {
    final backend = await open(tester);
    backend.json(
      '/auth/v1/token',
      {'error': 'invalid_grant', 'error_description': 'Invalid Refresh Token'},
      status: 400,
    );
    final expired = FakeBackend.sessionJson()
      ..['access_token'] = 'e30.${base64Url.encode(utf8.encode('{"exp":1}'))}.s';
    await tester.runAsync(() => Supabase.instance.client.auth
        .setInitialSession(jsonEncode(expired)));

    await submit(tester);
    expect(backend.to('/auth/v1/token'), isNotEmpty);
    expect(sent(backend), isEmpty);
    expect(find.byType(LoginScreen), findsOneWidget);
    await tester.tap(find.text('취소'));
    await settle(tester);
    expectDraftKept(tester);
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
