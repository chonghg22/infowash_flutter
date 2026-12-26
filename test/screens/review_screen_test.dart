import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/presentation/screens/review/review_screen.dart';
import 'package:infowash/presentation/widgets/rating_bar.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

void main() {
  Future<void> tapStar(WidgetTester tester, int row, double star) async {
    final rect = tester.getRect(find.byType(InteractiveRatingBar).at(row));
    await tester.tapAt(Offset(
      rect.left + rect.width / 5 * star,
      rect.center.dy,
    ));
    await tester.pump();
  }

  Future<void> fill(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tapStar(tester, i, 3.5);
    }
    await tester.enterText(find.byType(TextField), '물이 세고 자리가 넓어서 좋았어요');
    await tester.pump();
  }

  Future<void> submit(WidgetTester tester) async {
    final button = find.text('리뷰 등록');
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await settle(tester);
  }

  testWidgets('별을 누른 만큼 표시되고 점수와 같다', (tester) async {
    await tester.runAsync(() => FakeBackend.start(signedIn: true));
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Center(child: _Bar())),
    ));
    // 세 번째 별의 왼쪽 절반
    final rect = tester.getRect(find.byType(InteractiveRatingBar));
    await tester.tapAt(
        Offset(rect.left + rect.width / 5 * 2.2, rect.center.dy));
    await tester.pump();
    expect(find.byIcon(Icons.star), findsNWidgets(3));
    expect(find.byIcon(Icons.star_half), findsNothing);
  });

  testWidgets('등록한 리뷰가 상세 화면에 바로 나온다', (tester) async {
    final backend =
        (await tester.runAsync(() => FakeBackend.start(signedIn: true)))!;
    backend.json('/user_profile', [
      {'id': FakeBackend.userId, 'nickname': '세차왕'},
    ]);
    final saved = <Map<String, dynamic>>[];
    backend.on('/review', (req) {
      if (req.method == 'POST') {
        final body = jsonDecode(req.body);
        final row = {
          ...(body is List ? body.first : body) as Map<String, dynamic>,
          'id': 'r1',
          'created_at': '2026-12-01T00:00:00Z',
        };
        saved.add(row);
        return jsonResponse(row, status: 201);
      }
      return jsonResponse(saved);
    });
    backend.on('/car_wash', (req) => jsonResponse([
          if (req.url.queryParameters['id'] != null) carWashRow('x'),
        ]));
    await pumpApp(tester, location: '/detail/x');
    await tester.tap(find.text('리뷰 작성').last);
    await settle(tester);
    expect(find.byType(ReviewScreen), findsOneWidget);
    await fill(tester);
    await submit(tester);
    expect(saved.single['score_clean'], 4);
    expect(find.byType(ReviewScreen), findsNothing);
    expect(find.text('물이 세고 자리가 넓어서 좋았어요'), findsOneWidget);
  });

  testWidgets('등록 실패는 원문 오류 없이 알리고 쓴 내용을 남긴다', (tester) async {
    final backend =
        (await tester.runAsync(() => FakeBackend.start(signedIn: true)))!;
    backend.offline('/review');
    await pumpApp(tester, location: '/review/x');
    await fill(tester);
    await submit(tester);
    expect(find.textContaining('ClientException'), findsNothing);
    expect(find.textContaining('네트워크'), findsOneWidget);
    expect(find.text('물이 세고 자리가 넓어서 좋았어요'), findsOneWidget);
  });
}

class _Bar extends StatefulWidget {
  const _Bar();
  @override
  State<_Bar> createState() => _BarState();
}

class _BarState extends State<_Bar> {
  @override
  Widget build(BuildContext context) =>
      InteractiveRatingBar(initialRating: 0, onRatingChanged: (_) {});
}
