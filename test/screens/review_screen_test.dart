import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:infowash/presentation/screens/review/review_screen.dart';
import 'package:infowash/presentation/widgets/rating_bar.dart';
import 'package:infowash/providers/auth_provider.dart';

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
    // 앞서 뜬 알림이 버튼을 가리지 않을 때까지 기다린다.
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
    final button = find.text('리뷰 등록');
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await settle(tester, 16);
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

  group('사진', () {
    late Directory dir;
    late List<String> picks;
    final jpeg = img.encodeJpg(img.Image(width: 4, height: 4));
    final png = img.encodePng(img.Image(width: 4, height: 4));

    setUp(() {
      dir = Directory.systemTemp.createTempSync('review_photo');
      addTearDown(() => dir.deleteSync(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/image_picker');
      final m =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      m.setMockMethodCallHandler(channel, (_) async => picks);
      addTearDown(() => m.setMockMethodCallHandler(channel, null));
    });

    String file(String name, List<int> bytes) =>
        (File('${dir.path}/$name')..writeAsBytesSync(bytes)).path;

    Future<void> pick(WidgetTester tester, List<String> paths) async {
      picks = paths;
      await tester.ensureVisible(find.text('사진 추가'));
      await tester.tap(find.text('사진 추가'));
      await settle(tester);
    }

    /// 앞의 [failures]번은 등록에 실패하는 서버
    Future<(FakeBackend, List<Map<String, dynamic>>)> open(
      WidgetTester tester, {
      int failures = 0,
    }) async {
      final backend =
          (await tester.runAsync(() => FakeBackend.start(signedIn: true)))!;
      backend.json('/user_profile', [
        {'id': FakeBackend.userId, 'nickname': '세차왕'},
      ]);
      final inserts = <Map<String, dynamic>>[];
      backend.on('/review', (req) {
        if (req.method != 'POST') return jsonResponse([]);
        inserts.add(jsonDecode(req.body) as Map<String, dynamic>);
        if (inserts.length <= failures) {
          throw http.ClientException('offline', req.url);
        }
        return jsonResponse(null, status: 201);
      });
      await pumpApp(tester, location: '/review/x');
      await fill(tester);
      return (backend, inserts);
    }

    Iterable<http.Request> uploads(FakeBackend b) =>
        b.requests.where((r) => r.url.path.contains('/storage/v1/object/'));

    testWidgets('이름이 heic여도 내용이 JPEG면 JPEG로 올린다', (tester) async {
      final (backend, inserts) = await open(tester);
      await pick(tester, [file('scaled_a.heic', jpeg), file('b.webp', png)]);
      await submit(tester);
      final sent = uploads(backend).toList();
      expect(sent, hasLength(2));
      expect(sent[0].url.path, endsWith('.jpg'));
      expect(latin1.decode(sent[0].bodyBytes), contains('image/jpeg'));
      expect(sent[1].url.path, endsWith('.png'));
      expect(latin1.decode(sent[1].bodyBytes), contains('image/png'));
      expect(inserts.single['images'], hasLength(2));
    });

    testWidgets('올릴 수 없는 형식은 고를 때 알린다', (tester) async {
      final (backend, _) = await open(tester);
      await pick(tester, [
        file('a.heic', [0, 0, 0, 24, ...'ftypheic'.codeUnits]),
      ]);
      expect(find.textContaining('JPG나 PNG'), findsOneWidget);
      expect(find.bySemanticsLabel('사진 삭제'), findsNothing);
      expect(uploads(backend), isEmpty);
    });

    testWidgets('등록에 실패해 다시 눌러도 사진은 한 번만 올리고 같은 id로 보낸다', (tester) async {
      final (backend, inserts) = await open(tester, failures: 1);
      await pick(tester, [file('a.jpg', jpeg)]);
      await submit(tester);
      await submit(tester);
      expect(uploads(backend), hasLength(1));
      expect(inserts, hasLength(2));
      expect(inserts[1]['images'], inserts[0]['images']);
      expect(inserts[1]['id'], inserts[0]['id']);
    });

    testWidgets('사진을 이름이 같은 다른 사진으로 바꾸면 새 사진이 등록된다', (tester) async {
      final (backend, inserts) = await open(tester, failures: 1);
      final path = file('scaled_a.jpg', jpeg);
      await pick(tester, [path]);
      await submit(tester);
      await tester.pump(const Duration(seconds: 5)); // 실패 알림이 사라질 때까지
      await tester.pump(const Duration(seconds: 1));
      await tester.ensureVisible(find.bySemanticsLabel('사진 삭제'));
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pump();
      expect(find.byIcon(Icons.close), findsNothing);
      file('scaled_a.jpg', png); // 선택기가 같은 경로에 다른 사진을 덮어쓴다
      await pick(tester, [path]);
      await submit(tester);
      expect(uploads(backend), hasLength(2));
      expect(inserts[1]['images'], isNot(inserts[0]['images']));
      expect((inserts[1]['images'] as List).single, endsWith('.png'));
    });

    testWidgets('한 번에 고른 두 장이 한 파일로 겹치면 한 장만 담고 알린다', (tester) async {
      await open(tester);
      final path = file('scaled_a.jpg', jpeg);
      await pick(tester, [path, path]);
      expect(find.bySemanticsLabel('사진 삭제'), findsOneWidget);
      expect(find.textContaining('이름이 같은 사진'), findsOneWidget);
    });
  });

  testWidgets('이미 저장된 리뷰를 다시 보내면 성공으로 끝난다', (tester) async {
    final backend =
        (await tester.runAsync(() => FakeBackend.start(signedIn: true)))!;
    backend.on('/review', (req) => req.method == 'POST'
        ? jsonResponse({
            'code': '23505',
            'message': 'duplicate key value violates unique constraint '
                '"review_pkey"',
          }, status: 409)
        : jsonResponse([]));
    await pumpApp(tester, location: '/review/x');
    await fill(tester);
    await submit(tester);
    expect(find.text('리뷰가 등록되었습니다.'), findsOneWidget);
  });

  testWidgets('프로필 만들기에 실패했어도 등록할 때 다시 만들어 닉네임을 쓴다', (tester) async {
    final backend =
        (await tester.runAsync(() => FakeBackend.start(signedIn: true)))!;
    backend.offline('/user_profile');
    Map<String, dynamic>? saved;
    backend.on('/review', (req) {
      if (req.method == 'POST') {
        saved = jsonDecode(req.body) as Map<String, dynamic>;
      }
      return jsonResponse(null, status: 201);
    });
    final c = await pumpApp(tester, location: '/review/x');
    c.listen(userNicknameProvider, (_, __) {});
    await settle(tester);
    expect(c.read(userNicknameProvider).hasError, isTrue);

    String? created;
    backend.on('/user_profile', (req) {
      if (req.method != 'POST') return jsonResponse([]);
      created = (jsonDecode(req.body) as Map)['nickname'] as String;
      return jsonResponse(null, status: 201);
    });
    await fill(tester);
    await submit(tester);
    expect(created, isNotNull);
    expect(saved!['nickname'], created);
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
