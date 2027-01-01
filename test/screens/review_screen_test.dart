import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:infowash/presentation/screens/auth/login_screen.dart';
import 'package:infowash/presentation/screens/review/review_screen.dart';
import 'package:infowash/presentation/widgets/rating_bar.dart';
import 'package:infowash/providers/auth_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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

  for (final (platform, sent) in [
    (TargetPlatform.iOS, 0),
    (TargetPlatform.android, 1),
  ]) {
    testWidgets('욕설은 iOS에서만 올리기 전에 막는다', (tester) async {
      final backend =
          (await tester.runAsync(() => FakeBackend.start(signedIn: true)))!;
      await pumpApp(tester, location: '/review/w1');
      await fill(tester);
      await tester.enterText(find.byType(TextField), '아 씨발 물이 너무 약하네요');
      await submit(tester);
      final posts =
          backend.to('/rest/v1/review').where((r) => r.method == 'POST');
      expect(posts, hasLength(sent));
      expect(find.textContaining('욕설이 들어 있어'),
          sent == 0 ? findsOneWidget : findsNothing);
    }, variant: TargetPlatformVariant.only(platform));
  }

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
    Map<dynamic, dynamic>? pickerArgs;
    final jpeg = img.encodeJpg(img.Image(width: 4, height: 4));
    final png = img.encodePng(img.Image(width: 4, height: 4));

    setUp(() {
      dir = Directory.systemTemp.createTempSync('review_photo');
      addTearDown(() => dir.deleteSync(recursive: true));
      const channel = MethodChannel('plugins.flutter.io/image_picker');
      final m =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      m.setMockMethodCallHandler(channel, (call) async {
        pickerArgs = call.arguments as Map;
        return picks;
      });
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

    testWidgets('사진 보관함 권한이 필요한 정보는 요청하지 않는다', (tester) async {
      await open(tester);
      await pick(tester, [file('a.jpg', jpeg)]);
      expect(pickerArgs?['requestFullMetadata'], isFalse);
    });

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

    group('쓰는 중 로그인이 풀리면', () {
      const other = '22222222-2222-4222-8222-222222222222';

      Future<void> logOut(WidgetTester tester) async {
        await tester.runAsync(() => Supabase.instance.client.auth
            .signOut(scope: SignOutScope.local));
        await settle(tester);
      }

      Future<void> logIn(WidgetTester tester,
          [String id = FakeBackend.userId]) async {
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

      void expectDraftKept(WidgetTester tester, {int photos = 1}) {
        expect(find.byType(LoginScreen), findsNothing);
        expect(find.byType(ReviewScreen), findsOneWidget);
        expect(find.text('물이 세고 자리가 넓어서 좋았어요'), findsOneWidget);
        expect(find.text('4점'), findsNWidgets(3));
        expect(find.byIcon(Icons.close), findsNWidgets(photos));
      }

      testWidgets('로그인 창을 띄우고, 다시 로그인하면 쓴 내용 그대로 한 번만 등록한다', (tester) async {
        final (backend, inserts) = await open(tester);
        await pick(tester, [file('a.jpg', jpeg)]);
        await logOut(tester);
        await submit(tester);
        expect(find.byType(LoginScreen), findsOneWidget);
        expect(find.text('리뷰 작성은 로그인이 필요해요'), findsOneWidget);
        expect(uploads(backend), isEmpty);
        expect(inserts, isEmpty);

        await tester.tap(find.text('취소'));
        await settle(tester);
        expectDraftKept(tester);
        // 자판이 다시 올라와 사진과 등록 버튼을 가리지 않는다.
        expect(tester.testTextInput.isVisible, isFalse);

        await submit(tester);
        await logIn(tester);
        expectDraftKept(tester);
        expect(inserts, isEmpty);

        await submit(tester);
        expect(uploads(backend), hasLength(1));
        expect(inserts.single['user_id'], FakeBackend.userId);
        expect(inserts.single['images'], hasLength(1));
        expect(find.byType(ReviewScreen), findsNothing);
      });

      testWidgets('등록할 때 로그인 갱신이 거절돼도 로그인 없이 보내지 않는다', (tester) async {
        final (backend, inserts) = await open(tester);
        await pick(tester, [file('a.jpg', jpeg)]);
        backend.json(
          '/auth/v1/token',
          {'error': 'invalid_grant', 'error_description': 'Invalid'},
          status: 400,
        );
        final expired = FakeBackend.sessionJson()
          ..['access_token'] =
              'e30.${base64Url.encode(utf8.encode('{"exp":1}'))}.s';
        await tester.runAsync(() => Supabase.instance.client.auth
            .setInitialSession(jsonEncode(expired)));
        await submit(tester);
        expect(find.byType(LoginScreen), findsOneWidget);
        expect(uploads(backend), isEmpty);
        expect(inserts, isEmpty);
      });

      testWidgets('사진을 올리는 도중에 풀려도 로그인 창을 띄운다', (tester) async {
        final (backend, inserts) = await open(tester);
        await pick(tester, [file('a.jpg', jpeg)]);
        backend.on('/user_profile', (_) => jsonResponse([]));
        backend.on('.jpg', (_) async {
          await Supabase.instance.client.auth
              .signOut(scope: SignOutScope.local);
          return jsonResponse(
            {'statusCode': '403', 'error': 'Unauthorized', 'message': 'x'},
            status: 400,
          );
        });
        await submit(tester);
        expect(find.byType(LoginScreen), findsOneWidget);
        expect(inserts, isEmpty);
        await tester.tap(find.text('취소'));
        await settle(tester);
        expectDraftKept(tester);
      });

      for (final wait in [0, 60, 150]) {
        testWidgets('로그인 창을 닫는 사이 로그인이 끝나도 쓰던 화면은 남는다($wait ms)',
            (tester) async {
          await open(tester);
          await pick(tester, [file('a.jpg', jpeg)]);
          await logOut(tester);
          await submit(tester);
          await tester.tap(find.text('취소'));
          await tester.pump();
          await tester.pump(Duration(milliseconds: wait));
          await logIn(tester);
          expectDraftKept(tester);
        });
      }

      /// 응답이 오지 않은 채로 화면만 진행시킨다. settle은 갱신이 끝나기를 기다린다.
      Future<void> pumpOnly(WidgetTester tester) async {
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 5)));
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      /// 등록을 누른 뒤 응답을 기다리지 않고 목록으로 나가 검색 칸에 쓰기 시작한다.
      Future<void> leaveToSearch(WidgetTester tester) async {
        await tester.pump(const Duration(seconds: 6));
        await tester.ensureVisible(find.text('리뷰 등록'));
        await tester.pump();
        await tester.tap(find.text('리뷰 등록'));
        await pumpOnly(tester);
        await tester.binding.handlePopRoute();
        await pumpOnly(tester);
        expect(find.byType(ReviewScreen), findsNothing);
        await tester.tap(find.byType(TextField));
        await tester.pump();
        expect(tester.testTextInput.isVisible, isTrue);
      }

      void expectUndisturbed(WidgetTester tester) {
        expect(tester.takeException(), isNull);
        expect(find.byType(LoginScreen), findsNothing);
        // 떠난 화면이 다른 화면의 자판을 내리지 않는다.
        expect(tester.testTextInput.isVisible, isTrue);
      }

      testWidgets('화면을 나간 뒤 로그인 갱신이 거절되면 아무 일도 하지 않는다', (tester) async {
        final (backend, inserts) = await open(tester);
        final gate = Completer<void>();
        backend.on('/auth/v1/token', (_) async {
          await gate.future;
          return jsonResponse(
            {'error': 'invalid_grant', 'error_description': 'Invalid'},
            status: 400,
          );
        });
        final expired = FakeBackend.sessionJson()
          ..['access_token'] =
              'e30.${base64Url.encode(utf8.encode('{"exp":1}'))}.s';
        await tester.runAsync(() => Supabase.instance.client.auth
            .setInitialSession(jsonEncode(expired)));
        await leaveToSearch(tester);
        expect(backend.to('/auth/v1/token'), isNotEmpty);
        gate.complete();
        await settle(tester);
        expect(Supabase.instance.client.auth.currentUser, isNull);
        expectUndisturbed(tester);
        expect(inserts, isEmpty);
      });

      testWidgets('화면을 나간 뒤 사진 올리기가 거절되면 아무 일도 하지 않는다', (tester) async {
        final (backend, inserts) = await open(tester);
        await pick(tester, [file('a.jpg', jpeg)]);
        final gate = Completer<void>();
        backend.on('.jpg', (_) async {
          await gate.future;
          await Supabase.instance.client.auth
              .signOut(scope: SignOutScope.local);
          return jsonResponse(
            {'statusCode': '403', 'error': 'Unauthorized', 'message': 'x'},
            status: 400,
          );
        });
        await leaveToSearch(tester);
        expect(uploads(backend), isNotEmpty);
        gate.complete();
        await settle(tester);
        expect(Supabase.instance.client.auth.currentUser, isNull);
        expectUndisturbed(tester);
        expect(inserts, isEmpty);
      });

      testWidgets('다른 계정에 다녀와도 처음 올린 사진과 id를 다시 쓴다', (tester) async {
        final (backend, inserts) = await open(tester, failures: 2);
        await pick(tester, [file('a.jpg', jpeg)]);
        await submit(tester);
        await logOut(tester);
        await logIn(tester, other);
        await submit(tester);
        await logOut(tester);
        await logIn(tester);
        await submit(tester);
        expect(uploads(backend), hasLength(2));
        expect([for (final row in inserts) row['user_id']],
            [FakeBackend.userId, other, FakeBackend.userId]);
        expect(inserts[1]['id'], isNot(inserts[0]['id']));
        expect(inserts[2]['id'], inserts[0]['id']);
        expect(inserts[2]['images'], inserts[0]['images']);
      });

      testWidgets('같은 계정으로 돌아오면 올린 사진과 id를 다시 쓴다', (tester) async {
        final (backend, inserts) = await open(tester, failures: 1);
        await pick(tester, [file('a.jpg', jpeg)]);
        await submit(tester);
        await logOut(tester);
        await logIn(tester);
        await submit(tester);
        expect(uploads(backend), hasLength(1));
        expect(inserts, hasLength(2));
        expect(inserts[1]['id'], inserts[0]['id']);
        expect(inserts[1]['images'], inserts[0]['images']);
      });

      for (final photos in [1, 0]) {
        testWidgets('다른 계정으로 로그인하면 그 계정의 새 리뷰가 된다(사진 $photos장)',
            (tester) async {
          final (backend, inserts) = await open(tester, failures: 1);
          backend.on('/user_profile', (req) {
            final id = req.url.queryParameters['id']!.substring(3);
            return jsonResponse([
              {'id': id, 'nickname': id == other ? '다른사람' : '세차왕'},
            ]);
          });
          if (photos > 0) await pick(tester, [file('a.jpg', jpeg)]);
          await submit(tester);
          await logOut(tester);
          await submit(tester);
          await logIn(tester, other);
          expectDraftKept(tester, photos: photos);
          await submit(tester);

          // 앞 사람이 올린 사진을 쓰면 그 사람이 탈퇴할 때 함께 지워진다.
          expect(uploads(backend), hasLength(photos * 2));
          expect(inserts, hasLength(2));
          expect(inserts[0]['user_id'], FakeBackend.userId);
          expect(inserts[1]['user_id'], other);
          expect(inserts[1]['nickname'], '다른사람');
          expect(inserts[1]['id'], isNot(inserts[0]['id']));
          expect(inserts[1]['images'], hasLength(photos));
          if (photos > 0) {
            expect(inserts[1]['images'], isNot(inserts[0]['images']));
          }
        });
      }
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
