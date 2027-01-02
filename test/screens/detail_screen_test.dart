import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:infowash/providers/favorite_provider.dart';
import 'package:infowash/providers/location_provider.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

void main() {
  final overrides = [
    locationNotifierProvider.overrideWith(_NoLocation.new),
  ];

  Future<FakeBackend> start(
    WidgetTester tester, {
    bool signedIn = false,
    Map<String, Map<String, dynamic>> rows = const {},
  }) async {
    final backend =
        (await tester.runAsync(() => FakeBackend.start(signedIn: signedIn)))!;
    backend.on('/car_wash', (req) {
      final id = req.url.queryParameters['id'];
      if (id == null) return jsonResponse([]);
      return jsonResponse([
        for (final e in rows.entries)
          if (id.contains(e.key)) e.value,
      ]);
    });
    return backend;
  }

  testWidgets('불러오기에 실패하면 원문 오류 대신 다시 시도와 뒤로 가기를 보여 준다', (tester) async {
    final backend = await start(tester, rows: {'a': carWashRow('a')});
    var fail = true;
    backend.on('/car_wash', (req) {
      if (fail) throw http.ClientException('offline', req.url);
      return jsonResponse([carWashRow('a', name: '워시존')]);
    });
    await pumpApp(tester, location: '/detail/a', overrides: overrides);
    expect(find.textContaining('ClientException'), findsNothing);
    expect(find.byType(BackButton), findsOneWidget);

    fail = false;
    await tester.tap(find.text('다시 시도').last);
    await settle(tester);
    expect(find.text('워시존'), findsOneWidget);
  });

  testWidgets('병합된 곳을 열면 남은 곳의 정보와 리뷰를 보여 준다', (tester) async {
    final backend = await start(tester, rows: {
      'dup': carWashRow('dup',
          name: '옛 이름', status: 'MERGED', mergedInto: 'keep'),
      'keep': carWashRow('keep', name: '남은 곳'),
    });
    final c = await pumpApp(tester,
        location: '/detail/dup', overrides: overrides);
    expect(find.text('남은 곳'), findsOneWidget);
    expect(
      backend.to('/review').map((r) => r.url.queryParameters['car_wash_id']),
      contains('eq.keep'),
    );
    await tester.tap(find.byIcon(Icons.favorite_border).first);
    await settle(tester);
    expect(c.read(favoriteProvider).value!.map((e) => e.id), ['keep']);
  });

  testWidgets('폐업한 곳은 폐업 안내를 보여 준다', (tester) async {
    await start(tester, rows: {'x': carWashRow('x', status: 'CLOSED')});
    await pumpApp(tester, location: '/detail/x', overrides: overrides);
    expect(find.textContaining('폐업 등의 이유로 목록에서 제외된 곳'), findsOneWidget);
  });

  for (final status in ['HIDDEN', 'EXCLUDED']) {
    testWidgets('$status: 영업 중일 수 있는 곳에는 폐업이라고 하지 않는다', (tester) async {
      await start(tester, rows: {'x': carWashRow('x', status: status)});
      await pumpApp(tester, location: '/detail/x', overrides: overrides);
      expect(find.textContaining('지금은 목록에서 보여 드리지 않는 곳'), findsOneWidget);
      expect(find.textContaining('폐업'), findsNothing);
    });
  }

  testWidgets('영업 중인 곳에는 제외 안내가 없다', (tester) async {
    await start(tester, rows: {'x': carWashRow('x')});
    await pumpApp(tester, location: '/detail/x', overrides: overrides);
    expect(find.textContaining('목록에서'), findsNothing);
  });

  testWidgets('리뷰 날짜는 기기 시간대 기준이다', (tester) async {
    final backend = await start(tester, rows: {'x': carWashRow('x')});
    final utc = DateTime.utc(2026, 12, 1, 20);
    backend.json('/review', [
      {
        'id': 'r1',
        'car_wash_id': 'x',
        'user_id': 'u',
        'content': '좋아요',
        'created_at': utc.toIso8601String(),
      },
    ]);
    await pumpApp(tester, location: '/detail/x', overrides: overrides);
    final l = utc.toLocal();
    final want = '${l.year}.${l.month.toString().padLeft(2, '0')}.'
        '${l.day.toString().padLeft(2, '0')}';
    expect(find.text(want), findsOneWidget);
  });

  testWidgets('리뷰를 못 불러오면 빈칸 대신 안내한다', (tester) async {
    final backend = await start(tester, rows: {'x': carWashRow('x')});
    backend.offline('/review');
    await pumpApp(tester, location: '/detail/x', overrides: overrides);
    expect(find.text('리뷰를 불러오지 못했어요'), findsOneWidget);
  });

  testWidgets('전화 앱이 없으면 안내한다', (tester) async {
    await start(tester, rows: {'x': carWashRow('x', phone: '02-1234-5678')});
    FakeLauncher(canLaunch: false);
    await pumpApp(tester, location: '/detail/x', overrides: overrides);
    await tester.tap(find.text('02-1234-5678'));
    await settle(tester);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('지도 앱도 웹도 열 수 없으면 멈추지 않고 안내한다', (tester) async {
    await start(tester, rows: {'x': carWashRow('x')});
    FakeLauncher(canLaunch: false, launches: false);
    await pumpApp(tester, location: '/detail/x', overrides: overrides);
    await tester.tap(find.text('길찾기'));
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('글자를 크게 해도 넘치지 않는다', (tester) async {
    tester.view.physicalSize = const Size(360 * 3, 740 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final backend = await start(tester, rows: {
      'x': carWashRow('x', name: '아주아주 긴 이름의 셀프세차장 강남본점', phone: '02-1234-5678'),
    });
    backend.json('/review', [
      {
        'id': 'r1',
        'car_wash_id': 'x',
        'user_id': 'u',
        'nickname': '반짝이는세차마스터999',
        'content': '좋아요',
        'created_at': '2026-12-01T00:00:00Z',
      },
    ]);
    await pumpApp(tester,
        location: '/detail/x', overrides: overrides, textScale: 2);
    expect(tester.takeException(), isNull);
  });

  group('옆으로 돌린 휴대폰', () {
    const name = '아주아주 긴 이름의 셀프세차장 강남본점';

    void view(WidgetTester tester, Size size, FakeViewPadding padding) {
      tester.view.physicalSize = size * 3;
      tester.view.devicePixelRatio = 3;
      tester.view.padding = padding;
      tester.view.viewPadding = padding;
      addTearDown(tester.view.reset);
    }

    for (final (label, scale, images) in [
      ('사진 없음', 1.0, <String>[]),
      ('사진 없음, 글자 2배', 2.0, <String>[]),
      ('사진 있음', 1.0, ['https://fake.invalid/a.jpg']),
      ('사진 있음, 글자 2배', 2.0, ['https://fake.invalid/a.jpg']),
    ]) {
      testWidgets('이름과 주소가 버튼 위에 다 보인다 ($label)', (tester) async {
        // 왼쪽 카메라 구멍 50, 위 상태 막대 28, 아래 내비게이션 24
        view(tester, const Size(914, 411),
            const FakeViewPadding(left: 150, top: 84, bottom: 72));
        await start(tester, rows: {
          'x': {...carWashRow('x', name: name), 'images': images},
        });
        await pumpApp(tester,
            location: '/detail/x', overrides: overrides, textScale: scale);
        // 가짜 서버의 사진은 받아지지 않는다.
        tester.takeException();

        final buttons = tester.getRect(find.byType(OutlinedButton));
        final title = tester.getRect(find.text(name));
        expect(title.bottom, lessThan(buttons.top - 8));
        expect(title.left, greaterThanOrEqualTo(50));
        expect(buttons.left, greaterThanOrEqualTo(50));
        final header = tester.getRect(find.byType(FlexibleSpaceBar));
        expect(buttons.top - header.bottom, greaterThan(140));

        // 밀면 주소까지 읽을 수 있다.
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -150));
        await tester.pump();
        expect(tester.getRect(find.text('서울 강남구 1')).bottom,
            lessThan(buttons.top));
      });
    }

    testWidgets('세로 화면은 머리 부분과 버튼 여백이 그대로다', (tester) async {
      view(tester, const Size(360, 740),
          const FakeViewPadding(top: 84, bottom: 72));
      await start(tester, rows: {'x': carWashRow('x', name: name)});
      await pumpApp(tester, location: '/detail/x', overrides: overrides);
      expect(tester.getRect(find.byType(FlexibleSpaceBar)).height, 260 + 28);
      expect(find.byIcon(Icons.local_car_wash), findsOneWidget);
      final button = tester.getRect(find.byType(OutlinedButton));
      expect(button.left, 16);
      expect(740 - button.bottom, 24 + 12);
    });
  });

  testWidgets('리뷰 작성에서 연 로그인 창은 리뷰를 말한다', (tester) async {
    await start(tester, rows: {'x': carWashRow('x')});
    await pumpApp(tester, location: '/detail/x', overrides: overrides);
    await tester.tap(find.widgetWithText(ElevatedButton, '리뷰 작성'));
    await settle(tester);
    expect(find.text('리뷰 작성은 로그인이 필요해요'), findsOneWidget);
  });

  testWidgets('전화와 즐겨찾기는 화면 읽기로 찾을 수 있다', (tester) async {
    final handle = tester.ensureSemantics();
    await start(tester, rows: {'x': carWashRow('x', phone: '02-1234-5678')});
    await pumpApp(tester, location: '/detail/x', overrides: overrides);
    expect(find.byTooltip('즐겨찾기 추가'), findsOneWidget);
    expect(
      tester.getSemantics(find.text('02-1234-5678')),
      isSemantics(
        label: '전화 걸기 02-1234-5678',
        isButton: true,
        hasTapAction: true,
      ),
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    handle.dispose();
  });
}

class _NoLocation extends LocationNotifier {
  @override
  Future<Never> build() async => throw Exception('no location');
}
