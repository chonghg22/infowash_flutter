import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/router/app_router.dart';
import 'package:infowash/presentation/screens/auth/login_screen.dart';

import '../support/fake_backend.dart';
import '../support/pump_app.dart';

/// iPad 11인치의 세로, 가로와 화면 분할 폭에서 넘치는 곳이 없어야 한다.
/// 넘치면 Flutter가 예외를 내므로 화면을 그리는 것만으로 걸린다.
void main() {
  const sizes = {
    '세로': Size(834, 1210),
    '가로': Size(1210, 834),
    '가로 절반': Size(600, 834),
    '좁은 분할': Size(320, 834),
  };

  Future<void> start(WidgetTester tester, Size size, bool signedIn) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final backend =
        (await tester.runAsync(() => FakeBackend.start(signedIn: signedIn)))!;
    final row = carWashRow(
      'x',
      name: '이름이 아주 길어서 좁은 화면에서는 두 줄이 되는 셀프세차장',
      roadAddress: '경기도 성남시 분당구 판교역로 긴주소길 123번길 45',
      phone: '031-000-0000',
    );
    // 목록은 빈 쪽이 나올 때까지 이어서 읽는다.
    var served = false;
    backend.on('/car_wash', (req) {
      if (req.url.queryParameters['id']?.startsWith('eq.') ?? false) {
        return jsonResponse([row]);
      }
      if (served) return jsonResponse([]);
      served = true;
      return jsonResponse([row]);
    });
    backend.json('/user_profile', [
      {'id': FakeBackend.userId, 'nickname': '세차왕'},
    ]);
  }

  for (final MapEntry(key: name, value: size) in sizes.entries) {
    group('$name ${size.width.toInt()}x${size.height.toInt()}', () {
      for (final location in [
        AppRoutes.home,
        AppRoutes.list,
        AppRoutes.favorite,
        '/detail/x',
        '/review/x',
        AppRoutes.report,
        AppRoutes.blockedUsers,
        AppRoutes.accountDelete,
      ]) {
        testWidgets(location, (tester) async {
          await start(tester, size, true);
          await pumpApp(tester, location: location, base: AppRoutes.list);
          expect(tester.takeException(), isNull);
        });
      }

      testWidgets('로그인 창', (tester) async {
        await start(tester, size, false);
        await pumpApp(tester, location: AppRoutes.home, base: AppRoutes.home);
        await tester.tap(find.byTooltip('로그인'));
        await settle(tester, 4);
        expect(find.byType(LoginScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    });
  }
}
