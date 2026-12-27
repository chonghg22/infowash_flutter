import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:infowash/presentation/screens/auth/login_screen.dart';
import 'package:infowash/presentation/screens/block/blocked_users_screen.dart';
import 'package:infowash/presentation/screens/detail/detail_screen.dart';
import 'package:infowash/presentation/widgets/review_report_sheet.dart';
import 'package:infowash/providers/block_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

const _author = 'aaaaaaaa-1111-4111-8111-111111111111';
const _other = 'bbbbbbbb-1111-4111-8111-111111111111';

Map<String, dynamic> _review(String id, String userId, String nickname) => {
      'id': id,
      'car_wash_id': 'x',
      'user_id': userId,
      'nickname': nickname,
      'score_clean': 3,
      'score_facility': 3,
      'score_price': 3,
      'content': '$nickname의 글',
      'created_at': '2026-12-01T00:00:00Z',
    };

void main() {
  Future<FakeBackend> open(
    WidgetTester tester, {
    bool signedIn = false,
    Size size = const Size(411, 1600),
    double textScale = 1,
    Map<String, Object> prefs = const {},
    List<Map<String, dynamic>>? reviews,
    List<Override> overrides = const [],
    void Function(FakeBackend)? setUp,
  }) async {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final backend = (await tester.runAsync(
      () => FakeBackend.start(signedIn: signedIn, prefs: prefs),
    ))!;
    backend.on(
      '/car_wash',
      (req) => jsonResponse([
        if (req.url.queryParameters['id'] != null) carWashRow('x'),
      ]),
    );
    backend.json(
      '/review',
      reviews ??
          [_review('r1', _author, '작성자A'), _review('r2', _other, '작성자B')],
    );
    setUp?.call(backend);
    await pumpApp(
      tester,
      location: '/detail/x',
      textScale: textScale,
      overrides: overrides,
    );
    return backend;
  }

  Finder menuOf(String nickname) => find.byTooltip('$nickname님의 리뷰 신고, 차단');

  Future<void> choose(
    WidgetTester tester,
    String action, {
    String nickname = '작성자A',
  }) async {
    await tester.ensureVisible(menuOf(nickname));
    await Scrollable.ensureVisible(
      tester.element(menuOf(nickname)),
      alignment: 0.5,
    );
    await tester.pump();
    await tester.tap(menuOf(nickname));
    await settle(tester, 4);
    await tester.tap(find.text(action));
    await settle(tester);
  }

  Future<void> tapSend(WidgetTester tester) async {
    await tester.ensureVisible(find.text('신고하기'));
    await tester.pump();
    await tester.tap(find.text('신고하기'));
    await settle(tester);
  }

  Future<void> pick(WidgetTester tester, String reason) async {
    await tester.ensureVisible(find.text(reason));
    await tester.tap(find.text(reason));
    await tester.pump();
  }

  Future<void> logIn(
    WidgetTester tester, [
    String id = FakeBackend.userId,
  ]) async {
    final session = FakeBackend.sessionJson();
    (session['user'] as Map)['id'] = id;
    await tester.runAsync(() => Supabase.instance.client.auth
        .recoverSession(jsonEncode(session)));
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

  List<Map<String, dynamic>> sent(FakeBackend backend) => [
        for (final r in backend.to('/report'))
          switch (jsonDecode(r.body)) {
            [final Map<String, dynamic> row] => row,
            final row => row as Map<String, dynamic>,
          },
      ];

  bool selected(WidgetTester tester, String reason) => tester
      .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, reason))
      .selected;

  final received = find.text('신고가 접수되었습니다. 운영팀이 확인합니다.');
  final sheet = find.text('신고하는 이유');

  group('신고', () {
    for (final (action, type) in [('리뷰 신고', 'REVIEW'), ('작성자 신고', 'USER')]) {
      testWidgets('$action는 이유와 함께 본인 이름으로 한 건 보낸다', (tester) async {
        final backend = await open(tester, signedIn: true);
        await choose(tester, action);
        expect(find.byType(LoginScreen), findsNothing);
        final button = find.widgetWithText(ElevatedButton, '신고하기');
        expect(tester.widget<ElevatedButton>(button).enabled, isFalse);

        await pick(tester, '광고·도배');
        await tapSend(tester);

        final request = backend.to('/report').single;
        expect(request.headers['Content-Profile'], 'infowash');
        final row = sent(backend).single;
        expect(row.remove('id'), matches(RegExp(r'^[0-9a-f-]{36}$')));
        // 작성자의 id나 글은 보내지 않는다.
        expect(row, {
          'car_wash_id': 'x',
          'user_id': FakeBackend.userId,
          'type': type,
          'data': {'review_id': 'r1', 'reason': '광고·도배'},
          'status': 'PENDING',
        });
        expect(sheet, findsNothing);
        expect(received, findsOneWidget);
        expect(find.byType(DetailScreen), findsOneWidget);
      });
    }

    testWidgets('실패하면 알리고 고른 이유를 남긴다. 다시 보내면 같은 id를 쓴다', (tester) async {
      final backend = await open(tester, signedIn: true);
      backend.offline('/report');
      await choose(tester, '리뷰 신고');
      await pick(tester, '기타');
      await tapSend(tester);
      expect(find.textContaining('접수하지 못했어요. 네트워크'), findsOneWidget);
      expect(received, findsNothing);
      expect(selected(tester, '기타'), isTrue);

      // 앞의 것이 실제로는 저장돼 있던 경우
      backend.json(
        '/report',
        {
          'code': '23505',
          'message':
              'duplicate key value violates unique constraint "report_pkey"',
        },
        status: 409,
      );
      await tapSend(tester);
      final rows = sent(backend);
      expect(rows, hasLength(2));
      expect(rows[0]['id'], rows[1]['id']);
      expect(received, findsOneWidget);
      expect(sheet, findsNothing);
    });

    testWidgets('빠르게 두 번 눌러도 한 번만 보낸다', (tester) async {
      final backend = await open(tester, signedIn: true);
      final hold = Completer<http.Response>();
      backend.on('/report', (_) => hold.future);
      await choose(tester, '리뷰 신고');
      await pick(tester, '기타');
      final at = tester.getCenter(find.text('신고하기'));
      await tester.tapAt(at);
      await tester.tapAt(at);
      await tester.pump();
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 100));
      hold.complete(jsonResponse(null, status: 201));
      await settle(tester);
      expect(backend.to('/report'), hasLength(1));
      expect(received, findsOneWidget);
    });

    testWidgets('보내는 사이 창을 닫아도 결과를 알리고 상세 화면은 그대로다', (tester) async {
      final backend = await open(tester, signedIn: true);
      final hold = Completer<http.Response>();
      backend.on('/report', (_) => hold.future);
      await choose(tester, '리뷰 신고');
      await pick(tester, '기타');
      await tester.tap(find.text('신고하기'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(const Offset(200, 20));
      await tester.pump();
      hold.complete(jsonResponse(null, status: 201));
      await settle(tester);
      expect(sheet, findsNothing);
      expect(received, findsOneWidget);
      expect(find.byType(DetailScreen), findsOneWidget);
    });

    testWidgets('창이 닫히는 순간 실패해도 알린다', (tester) async {
      final backend = await open(tester, signedIn: true);
      final hold = Completer<http.Response>();
      backend.on('/report', (_) => hold.future);
      await choose(tester, '리뷰 신고');
      await pick(tester, '기타');
      await tester.tap(find.text('신고하기'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(const Offset(200, 20));
      await tester.pump();
      hold.completeError(http.ClientException('offline'));
      await tester.runAsync(FakeBackend.idle);
      await tester.pump(const Duration(milliseconds: 20));
      expect(sheet, findsOneWidget, reason: '아직 닫히는 중이어야 한다');
      await settle(tester);
      expect(sheet, findsNothing);
      expect(find.textContaining('접수하지 못했어요. 네트워크'), findsOneWidget);
      expect(find.byType(DetailScreen), findsOneWidget);
    });

    testWidgets('창이 닫힌 뒤 로그인이 풀렸으면 로그인 창 대신 알린다', (tester) async {
      final backend = await open(tester, signedIn: true);
      final hold = Completer<http.Response>();
      backend.on('/report', (_) => hold.future);
      await choose(tester, '리뷰 신고');
      await pick(tester, '기타');
      await tester.tap(find.text('신고하기'));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tapAt(const Offset(200, 20));
      await logOut(tester);
      hold.complete(jsonResponse({'message': 'JWT expired'}, status: 401));
      await settle(tester);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.textContaining('접수하지 못했어요. 로그인이 만료됐어요'), findsOneWidget);
    });

    testWidgets('로그인하지 않았으면 로그인한 뒤 신고 창이 열린다', (tester) async {
      final backend = await open(tester);
      await choose(tester, '작성자 신고');
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.text(reviewReportLoginMessage), findsOneWidget);
      expect(sheet, findsNothing);

      await logIn(tester);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.text('작성자A님을 신고합니다.'), findsOneWidget);
      await pick(tester, '기타');
      await tapSend(tester);
      expect(sent(backend).single['type'], 'USER');
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.byType(DetailScreen), findsOneWidget);
    });

    testWidgets('로그인을 취소하면 상세 화면으로 돌아온다', (tester) async {
      final backend = await open(tester);
      await choose(tester, '리뷰 신고');
      await tester.tap(find.text('취소'));
      await settle(tester);
      expect(find.byType(LoginScreen), findsNothing);
      expect(sheet, findsNothing);
      expect(find.byType(DetailScreen), findsOneWidget);
      expect(backend.to('/report'), isEmpty);
    });

    testWidgets('로그인하고 보니 내 리뷰면 신고 창 대신 알린다', (tester) async {
      final backend = await open(tester);
      await choose(tester, '리뷰 신고');
      await logIn(tester, _author);
      expect(sheet, findsNothing);
      expect(find.text(ownReviewMessage), findsOneWidget);
      expect(menuOf('작성자A'), findsNothing);
      expect(backend.to('/report'), isEmpty);
    });

    testWidgets('이유를 고르는 사이 로그인이 풀리면 로그인한 뒤 이어서 보낸다', (tester) async {
      final backend = await open(tester, signedIn: true);
      await choose(tester, '리뷰 신고');
      await pick(tester, '개인정보 노출');
      await logOut(tester);
      await tapSend(tester);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(backend.to('/report'), isEmpty);

      await logIn(tester);
      expect(find.byType(LoginScreen), findsNothing);
      expect(selected(tester, '개인정보 노출'), isTrue);
      await tapSend(tester);
      expect((sent(backend).single['data'] as Map)['reason'], '개인정보 노출');
      expect(received, findsOneWidget);
    });

    testWidgets('창을 연 뒤 리뷰를 쓴 계정으로 바꿔 로그인하면 보내지 않는다', (tester) async {
      final backend = await open(tester, signedIn: true);
      await choose(tester, '리뷰 신고');
      await pick(tester, '기타');
      await logOut(tester);
      await tapSend(tester);
      await logIn(tester, _author);
      await tapSend(tester);
      expect(find.text(ownReviewMessage), findsOneWidget);
      expect(backend.to('/report'), isEmpty);
    });
  });

  group('차단', () {
    Future<void> block(WidgetTester tester) async {
      await choose(tester, '작성자 차단');
      await tester.tap(find.text('차단'));
      await settle(tester);
    }

    testWidgets('로그인 없이 차단하면 그 작성자의 리뷰만 숨기고, 해제하면 다시 보인다',
        (tester) async {
      final backend = await open(tester);
      await block(tester);
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.text('작성자A의 글'), findsNothing);
      expect(find.text('작성자B의 글'), findsOneWidget);
      expect(find.text('차단한 작성자의 리뷰 1개를 숨겼어요'), findsOneWidget);
      expect(find.text('차단했어요. 이 작성자의 리뷰를 숨겼습니다.'), findsOneWidget);
      expect(backend.to('/report'), isEmpty);

      await tester.tap(find.text('차단 관리'));
      await settle(tester);
      expect(find.byType(BlockedUsersScreen), findsOneWidget);
      expect(find.text('작성자A'), findsOneWidget);
      await tester.tap(find.text('해제'));
      await settle(tester);
      expect(find.text('차단한 작성자가 없어요'), findsOneWidget);
      expect(find.text('차단을 해제했어요'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await settle(tester);
      expect(find.text('작성자A의 글'), findsOneWidget);
      expect(find.textContaining('숨겼어요'), findsNothing);
    });

    testWidgets('확인 창에서 취소하면 차단하지 않는다', (tester) async {
      await open(tester);
      await choose(tester, '작성자 차단');
      await tester.tap(find.text('취소'));
      await settle(tester);
      expect(find.text('작성자A의 글'), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('blocked_users'), isNull);
    });

    testWidgets('숨긴 리뷰는 보여 주는 다섯 개에 넣지 않는다', (tester) async {
      await open(
        tester,
        size: const Size(411, 2400),
        prefs: {
          'blocked_users': [
            jsonEncode({'id': _author, 'nickname': '작성자A'}),
          ],
        },
        reviews: [
          for (var i = 0; i < 3; i++) _review('a$i', _author, '작성자A'),
          for (var i = 0; i < 6; i++) _review('b$i', _other, '작성자$i'),
        ],
      );
      expect(find.text('차단한 작성자의 리뷰 3개를 숨겼어요'), findsOneWidget);
      expect(find.text('작성자A의 글'), findsNothing);
      expect(find.textContaining('의 글'), findsNWidgets(5));
    });

    /// 최신순 [all]을 요청한 범위만큼 준다.
    void pages(FakeBackend backend, List<Map<String, dynamic>> all) =>
        backend.on('/review', (req) {
          final q = req.url.queryParameters;
          return jsonResponse(all
              .skip(int.parse(q['offset'] ?? '0'))
              .take(int.parse(q['limit']!))
              .toList());
        });

    List<Map<String, dynamic>> many(int fromA, int fromB) => [
          for (var i = 0; i < fromA; i++) _review('a$i', _author, '작성자A'),
          for (var i = 0; i < fromB; i++) _review('b$i', _other, '작성자$i'),
        ];
    final blockedA = {
      'blocked_users': [
        jsonEncode({'id': _author, 'nickname': '작성자A'}),
      ],
    };

    testWidgets('차단한 사람의 리뷰가 앞을 채워도 다섯 개가 찰 때까지 더 받는다', (tester) async {
      final backend = await open(
        tester,
        size: const Size(411, 2400),
        prefs: blockedA,
        setUp: (b) => pages(b, many(19, 10)),
      );
      expect(find.textContaining('의 글'), findsNWidgets(5));
      expect(backend.to('/review'), hasLength(2));
    });

    testWidgets('지금 막 차단해서 모자라도 이어서 받는다', (tester) async {
      final backend = await open(
        tester,
        size: const Size(411, 2400),
        setUp: (b) => pages(b, many(20, 6)),
      );
      expect(backend.to('/review'), hasLength(1));
      await tester.tap(menuOf('작성자A').first);
      await settle(tester, 4);
      await tester.tap(find.text('작성자 차단'));
      await settle(tester);
      await tester.tap(find.text('차단'));
      await settle(tester);
      expect(find.text('차단한 작성자의 리뷰 20개를 숨겼어요'), findsOneWidget);
      expect(find.textContaining('의 글'), findsNWidgets(5));
      expect(backend.to('/review'), hasLength(2));
    });

    testWidgets('모두 차단한 사람의 리뷰여도 요청은 다섯 번에서 멈춘다', (tester) async {
      final backend = await open(
        tester,
        prefs: blockedA,
        setUp: (b) => pages(b, many(300, 5)),
      );
      await settle(tester);
      expect(backend.to('/review'), hasLength(5));
      expect(find.text('차단한 작성자의 리뷰 100개를 숨겼어요'), findsOneWidget);
    });

    testWidgets('차단이 없으면 한 번만 받는다', (tester) async {
      final backend = await open(
        tester,
        setUp: (b) => pages(b, many(0, 60)),
      );
      expect(backend.to('/review'), hasLength(1));
    });

    testWidgets('이어서 받지 못하면 이미 받은 리뷰는 그대로 둔다', (tester) async {
      final backend = await open(
        tester,
        size: const Size(411, 2400),
        setUp: (b) => pages(b, [
          _review('b0', _other, '작성자B'),
          ...many(19, 0),
          _review('b1', _other, '작성자B'),
        ]),
      );
      backend.offline('/review');
      await tester.tap(menuOf('작성자A').first);
      await settle(tester, 4);
      await tester.tap(find.text('작성자 차단'));
      await settle(tester);
      await tester.tap(find.text('차단'));
      await settle(tester);
      expect(find.text('작성자B의 글'), findsOneWidget);
      expect(find.text('차단한 작성자의 리뷰 19개를 숨겼어요'), findsOneWidget);
      expect(find.text('리뷰를 불러오지 못했어요'), findsNothing);
    });

    /// [failAt]번째 요청만 실패한다.
    void pagesFailingAt(
      FakeBackend backend,
      List<Map<String, dynamic>> all,
      int failAt,
    ) {
      var n = 0;
      backend.on('/review', (req) {
        if (++n == failAt) throw http.ClientException('offline', req.url);
        final q = req.url.queryParameters;
        return jsonResponse(all
            .skip(int.parse(q['offset'] ?? '0'))
            .take(int.parse(q['limit']!))
            .toList());
      });
    }

    List<String?> offsets(FakeBackend backend) => [
          for (final r in backend.to('/review'))
            r.url.queryParameters['offset'] ?? '0',
        ];

    testWidgets('처음 열 때 둘째 묶음을 못 받아도 받은 리뷰는 보여 준다', (tester) async {
      final backend = await open(
        tester,
        size: const Size(411, 2400),
        prefs: blockedA,
        setUp: (b) => pagesFailingAt(b, many(18, 10), 2),
      );
      expect(backend.to('/review'), hasLength(2));
      expect(find.textContaining('의 글'), findsNWidgets(2));
      expect(find.text('차단한 작성자의 리뷰 18개를 숨겼어요'), findsOneWidget);
      expect(find.text('리뷰를 불러오지 못했어요'), findsNothing);
    });

    testWidgets('첫 묶음부터 못 받으면 실패를 알리고 다시 받을 수 있다', (tester) async {
      await open(
        tester,
        size: const Size(411, 2400),
        setUp: (b) => pagesFailingAt(b, many(0, 3), 1),
      );
      expect(find.text('리뷰를 불러오지 못했어요'), findsOneWidget);
      await tester.tap(find.text('다시 시도'));
      await settle(tester);
      expect(find.textContaining('의 글'), findsNWidgets(3));
    });

    testWidgets('더 받다가 끊겨도 받은 묶음을 버리지 않고 그다음부터 이어 받는다', (tester) async {
      final backend = await open(
        tester,
        size: const Size(411, 2400),
        // 38개가 작성자A, 그다음은 다른 사람. 셋째 묶음을 받다가 끊긴다.
        setUp: (b) => pagesFailingAt(b, many(38, 10), 3),
      );
      await tester.tap(menuOf('작성자A').first);
      await settle(tester, 4);
      await tester.tap(find.text('작성자 차단'));
      await settle(tester);
      await tester.tap(find.text('차단'));
      await settle(tester);
      expect(offsets(backend), ['0', '20', '40']);
      expect(find.text('차단한 작성자의 리뷰 38개를 숨겼어요'), findsOneWidget);
      expect(find.textContaining('의 글'), findsNWidgets(2));

      // 차단 목록이 다시 바뀌면 못 받은 묶음부터 받는다.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DetailScreen)),
      );
      await tester.runAsync(
        () => container
            .read(blockListProvider.notifier)
            .block(const BlockedUser(id: 'someone', nickname: '작성자C')),
      );
      await settle(tester);
      expect(offsets(backend), ['0', '20', '40', '40']);
      for (var i = 0; i < 5; i++) {
        expect(find.text('작성자$i의 글'), findsOneWidget);
      }
    });

    testWidgets('저장하지 못하면 숨기지 않고 알린다', (tester) async {
      await open(
        tester,
        overrides: [
          blockListProvider.overrideWith((ref) => _BrokenBlockList()),
        ],
      );
      await block(tester);
      expect(find.text('작성자A의 글'), findsOneWidget);
      expect(find.textContaining('차단하지 못했어요'), findsOneWidget);
    });
  });

  testWidgets('내 리뷰에는 메뉴가 없고, 차단한 적이 있어도 숨기지 않는다', (tester) async {
    await open(
      tester,
      signedIn: true,
      prefs: {
        'blocked_users': [
          jsonEncode({'id': FakeBackend.userId, 'nickname': '나'}),
        ],
      },
      reviews: [
        _review('r1', FakeBackend.userId, '나'),
        _review('r2', _other, '작성자B'),
      ],
    );
    expect(find.text('나의 글'), findsOneWidget);
    expect(menuOf('나'), findsNothing);
    expect(menuOf('작성자B'), findsOneWidget);
    expect(find.textContaining('숨겼어요'), findsNothing);
  });

  testWidgets('화면 읽기로 메뉴와 해제 단추를 구분할 수 있다', (tester) async {
    final handle = tester.ensureSemantics();
    await open(tester, prefs: {
      'blocked_users': [
        jsonEncode({'id': 'someone', 'nickname': '작성자C'}),
      ],
    });
    expect(menuOf('작성자A'), findsOneWidget);
    expect(menuOf('작성자B'), findsOneWidget);
    expect(
      tester.getSemantics(menuOf('작성자A')),
      isSemantics(isButton: true, hasTapAction: true),
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));

    await choose(tester, '작성자 차단');
    await tester.tap(find.text('차단'));
    await settle(tester);
    await tester.tap(find.text('차단 관리'));
    await settle(tester);
    expect(find.bySemanticsLabel('작성자A님 차단 해제'), findsOneWidget);
    expect(find.bySemanticsLabel('작성자C님 차단 해제'), findsOneWidget);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('신고 이유는 화면 폭이 달라도 잘리지 않는다', (tester) async {
    await open(tester, signedIn: true, textScale: 2);
    await choose(tester, '리뷰 신고');
    await pick(tester, '거짓이거나 관련 없는 내용');
    // 한 줄에 겨우 들어가거나 조금 모자란 폭에서 아랫줄이 잘리기 쉽다.
    for (var width = 320.0; width <= 440; width += 6) {
      tester.view.physicalSize = Size(width, 1600) * 3;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      for (final reason in reviewReportReasons) {
        final text = tester.renderObject<RenderParagraph>(find.descendant(
          of: find.text(reason),
          matching: find.byType(RichText),
        ));
        expect(
          text.size.height,
          greaterThanOrEqualTo(text.getMinIntrinsicHeight(text.size.width)),
          reason: '폭 $width, $reason',
        );
      }
      expect(tester.takeException(), isNull);
    }
  });

  for (final (name, size) in [
    ('폭 320', const Size(320, 568)),
    ('가로 화면', const Size(640, 320)),
  ]) {
    testWidgets('$name, 글자 200%에서 넘치지 않는다', (tester) async {
      final backend = await open(
        tester,
        signedIn: true,
        size: size,
        textScale: 2,
        reviews: [_review('r1', _author, '반짝이는세차마스터999')],
      );
      backend.offline('/report');
      const nickname = '반짝이는세차마스터999';
      expect(tester.takeException(), isNull);
      await choose(tester, '작성자 신고', nickname: nickname);
      expect(tester.takeException(), isNull);
      // 긴 이유도 잘리지 않고 줄을 바꾼다.
      const long = '거짓이거나 관련 없는 내용';
      await pick(tester, long);
      await tester.pump(const Duration(milliseconds: 300));
      final chip = tester.getRect(find.widgetWithText(ChoiceChip, long));
      final text = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(long), matching: find.byType(RichText)),
      );
      final fitsInOneLine =
          text.getMaxIntrinsicWidth(double.infinity) <= text.size.width;
      final oneLine = text.getMinIntrinsicHeight(double.infinity);
      expect(fitsInOneLine || text.size.height > oneLine * 1.5, isTrue);
      expect(chip.right, lessThanOrEqualTo(size.width));
      await tapSend(tester);
      expect(find.textContaining('접수하지 못했어요'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await settle(tester);

      await choose(tester, '작성자 차단', nickname: nickname);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('차단'));
      await tester.tap(find.text('차단'));
      await settle(tester);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('차단 관리'));
      await Scrollable.ensureVisible(
        tester.element(find.text('차단 관리')),
        alignment: 0.3,
      );
      await tester.pump();
      await tester.tap(find.text('차단 관리'));
      await settle(tester);
      expect(find.text('해제'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

class _BrokenBlockList extends BlockListNotifier {
  @override
  Future<void> block(BlockedUser user) async => throw Exception('저장소 오류');
}
