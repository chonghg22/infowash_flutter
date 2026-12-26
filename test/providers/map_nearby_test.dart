import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:infowash/providers/car_wash_provider.dart';

import '../support/fake_backend.dart';

void main() {
  const settle = FakeBackend.idle;

  test('늦게 끝난 이전 위치의 응답이 새 위치 결과를 덮지 않는다', () async {
    final backend = await FakeBackend.start();
    final slow = Completer<http.Response>();
    var callsAtA = 0;
    backend.on('/rpc/get_nearby_car_washes', (req) {
      final lat = (jsonDecode(req.body) as Map)['user_lat'] as num;
      if (lat < 37) {
        return jsonResponse([carWashRow('b', lat: 36)]);
      }
      callsAtA++;
      // 첫 조회는 바로, 같은 자리 재조회(캐시 뒤 갱신)는 늦게 끝난다.
      return callsAtA == 1 ? jsonResponse([carWashRow('a')]) : slow.future;
    });

    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.listen(mapNearbyCarWashesProvider, (_, __) {});
    void moveTo(double lat, double radius) =>
        container.read(mapSearchParamsProvider.notifier).state =
            (lat: lat, lng: 127, radiusKm: radius);

    moveTo(37.5, 5);
    await settle();
    moveTo(37.5, 10); // 같은 중심에서 축소 → 캐시를 보여 주며 뒤에서 갱신
    await settle();
    moveTo(36, 5); // 다른 곳으로 이동
    await settle();
    expect(container.read(mapNearbyCarWashesProvider).value!.single.id, 'b');

    slow.complete(jsonResponse([carWashRow('a')]));
    await settle();
    expect(container.read(mapNearbyCarWashesProvider).value!.single.id, 'b');
  });

  test('늦게 끝난 이전 검색이 새 위치의 캐시를 바꾸지 않는다', () async {
    final backend = await FakeBackend.start();
    final slowA = Completer<http.Response>();
    final slowB = Completer<http.Response>();
    var callsAtB = 0;
    backend.on('/rpc/get_nearby_car_washes', (req) {
      final lat = (jsonDecode(req.body) as Map)['user_lat'] as num;
      if (lat > 37) return slowA.future;
      callsAtB++;
      return callsAtB == 1
          ? jsonResponse([carWashRow('b', lat: 36)])
          : slowB.future;
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.listen(mapNearbyCarWashesProvider, (_, __) {});
    void moveTo(double lat) => container
        .read(mapSearchParamsProvider.notifier)
        .state = (lat: lat, lng: 127, radiusKm: 5);

    moveTo(37.5);
    await settle();
    moveTo(36);
    await settle();
    slowA.complete(jsonResponse([carWashRow('a')]));
    await settle();

    // 새 위치 바로 옆: 캐시가 그대로면 기다리지 않고 바로 보여 준다.
    moveTo(36.001);
    await settle();
    final state = container.read(mapNearbyCarWashesProvider);
    expect(state.isLoading, isFalse);
    expect(state.value!.single.id, 'b');
    slowB.complete(jsonResponse([]));
    await settle();
  });
}
