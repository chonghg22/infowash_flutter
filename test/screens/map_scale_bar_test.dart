import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_naver_map/flutter_naver_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/presentation/screens/home/home_map.dart';

void main() {
  const camera = NCameraPosition(target: NLatLng(37.5665, 126.978), zoom: 12);

  Widget scaled(TextScaler scaler, Widget child) => MaterialApp(
        home: MediaQuery(data: MediaQueryData(textScaler: scaler), child: child),
      );

  /// 플러그인이 지도 위에 그리는 것과 같은 높이(네이버 로고의 17)의 칸에 진짜 축척을 그린다.
  Future<Size> pumpScaleBar(WidgetTester tester, TextScaler scaler) async {
    await tester.pumpWidget(scaled(
      scaler,
      const Center(
        child: SizedBox(
          height: 17,
          child: Center(child: NMapScaleBarWidget(initCameraPosition: camera)),
        ),
      ),
    ));
    return tester.getSize(find.text('1km'));
  }

  testWidgets('글자를 키워도 지도의 축척은 그대로이고 칸을 넘치지 않는다', (tester) async {
    final normal = await pumpScaleBar(tester, TextScaler.noScaling);
    // 그냥 두면 넘친다.
    await pumpScaleBar(tester, const TextScaler.linear(3));
    expect(tester.takeException().toString(), contains('overflowed'));

    // 앱이 지도에 넘기는 글자 크기를 본다.
    // 지도 위젯은 SDK 준비가 끝났는지를 이 값으로만 확인한다.
    // ignore: invalid_use_of_internal_member
    FlutterNaverMap.isInitialized = true;
    // ignore: invalid_use_of_internal_member
    addTearDown(() => FlutterNaverMap.isInitialized = false);
    await tester.pumpWidget(ProviderScope(
      child: scaled(
        const TextScaler.linear(3),
        Consumer(
          builder: (_, ref, __) => ref.watch(homeMapBuilderProvider)(
            options: const NaverMapViewOptions(initialCameraPosition: camera),
            onMapReady: (_) {},
            onCameraChange: (_, __) {},
            onCameraIdle: () {},
            onMapLoaded: () {},
            onMapTapped: () {},
          ),
        ),
      ),
    ));
    // 지도는 실제 iOS와 Android에서만 그려진다.
    expect(tester.takeException(), isA<PlatformException>());
    final given =
        MediaQuery.textScalerOf(tester.element(find.byType(NaverMap)));

    expect(await pumpScaleBar(tester, given), normal);
    expect(tester.takeException(), isNull);
  });
}
