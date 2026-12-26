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

  testWidgets('목록에서 빠진 곳은 안내를 보여 준다', (tester) async {
    await start(tester, rows: {'x': carWashRow('x', status: 'CLOSED')});
    await pumpApp(tester, location: '/detail/x', overrides: overrides);
    expect(find.textContaining('목록에서 제외된 곳'), findsOneWidget);
  });

  testWidgets('영업 중인 곳에는 제외 안내가 없다', (tester) async {
    await start(tester, rows: {'x': carWashRow('x')});
    await pumpApp(tester, location: '/detail/x', overrides: overrides);
    expect(find.textContaining('목록에서 제외된 곳'), findsNothing);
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
