import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/constants/app_constants.dart';
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/presentation/screens/block/blocked_users_screen.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

void main() {
  /// 문장 속 링크를 누른다.
  Future<void> tapLink(WidgetTester tester, String label) async {
    TapGestureRecognizer? recognizer;
    for (final w in tester.widgetList<RichText>(find.byType(RichText))) {
      w.text.visitChildren((span) {
        if (span is TextSpan && span.text == label) {
          recognizer = span.recognizer as TapGestureRecognizer?;
        }
        return recognizer == null;
      });
    }
    expect(recognizer, isNotNull, reason: '$label 링크가 없다');
    await tester.tapOnText(find.textRange.ofSubstring(label));
    await settle(tester, 2);
  }

  Future<void> open(
    WidgetTester tester,
    String location, {
    bool signedIn = false,
    Size size = const Size(411, 1000),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.runAsync(() => FakeBackend.start(signedIn: signedIn));
    await pumpApp(
      tester,
      location: location,
      base: location == AppRoutes.home ? AppRoutes.home : AppRoutes.list,
      textScale: textScale,
    );
  }

  testWidgets('로그인 화면에서 약관과 방침을 연다', (tester) async {
    final launcher = FakeLauncher();
    await open(tester, AppRoutes.login);
    await tapLink(tester, '이용약관');
    await tapLink(tester, '개인정보처리방침');
    expect(launcher.launched, [
      AppConstants.termsUrl,
      AppConstants.privacyPolicyUrl,
    ]);
  });

  testWidgets('리뷰 작성 화면에서 약관을 연다', (tester) async {
    final launcher = FakeLauncher();
    await open(tester, '/review/x', signedIn: true);
    await tapLink(tester, '이용약관');
    expect(launcher.launched, [AppConstants.termsUrl]);
  });

  testWidgets('문서를 열 수 없으면 알린다', (tester) async {
    FakeLauncher(launches: false);
    await open(tester, AppRoutes.login);
    await tapLink(tester, '이용약관');
    expect(find.text('페이지를 열 수 없어요'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('내 계정 창에서 약관, 방침, 차단한 작성자를 연다', (tester) async {
    final launcher = FakeLauncher();
    await open(tester, AppRoutes.home, signedIn: true);
    for (final label in ['이용약관', '개인정보처리방침', '차단한 작성자']) {
      await tester.tap(find.byTooltip('내 계정'));
      await settle(tester, 4);
      await tester.tap(find.text(label));
      await settle(tester, 4);
    }
    expect(launcher.launched, [
      AppConstants.termsUrl,
      AppConstants.privacyPolicyUrl,
    ]);
    expect(find.byType(BlockedUsersScreen), findsOneWidget);
  });

  for (final (name, size) in [
    ('폭 320', const Size(320, 568)),
    ('가로 화면', const Size(640, 320)),
  ]) {
    testWidgets('$name, 글자 200%에서도 로그인 화면이 넘치지 않는다', (tester) async {
      await open(tester, AppRoutes.login, size: size, textScale: 2);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('카카오 로그인'));
      await tester.ensureVisible(find.text('취소'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('$name, 글자 200%에서도 내 계정 창을 끝까지 쓸 수 있다', (tester) async {
      await open(
        tester,
        AppRoutes.home,
        signedIn: true,
        size: size,
        textScale: 2,
      );
      tester.takeException(); // 지도 화면 자체는 다른 시험에서 본다.
      await tester.tap(find.byTooltip('내 계정'));
      await settle(tester, 4);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('차단한 작성자'));
      await tester.pump();
      await tester.tap(find.text('차단한 작성자'));
      await settle(tester, 4);
      expect(find.byType(BlockedUsersScreen), findsOneWidget);
    });
  }
}
