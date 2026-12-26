import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/data/models/car_wash.dart';
import 'package:infowash/providers/list_provider.dart';
import 'package:infowash/providers/location_provider.dart';

import '../support/fake_backend.dart';

Map<String, dynamic> _pos(double lat) => {
      'latitude': lat,
      'longitude': 127.0,
      'timestamp': 0,
      'accuracy': 1.0,
      'altitude': 0.0,
      'heading': 0.0,
      'speed': 0.0,
      'speed_accuracy': 0.0,
    };

void main() {
  void geolocator(Future<Object?> Function(MethodCall) handler) {
    const channel = MethodChannel('flutter.baseflow.com/geolocator');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(channel, handler);
    addTearDown(() => m.setMockMethodCallHandler(channel, null));
  }

  test('목록 거리는 위치를 나중에 받아도 다시 계산되고, 다시 내려받지 않는다', () async {
    final backend = await FakeBackend.start();
    backend.on('/car_wash', (req) {
      final offset = req.url.queryParameters['offset'];
      return jsonResponse(offset == '0' || offset == null
          ? [carWashRow('north', lat: 37.6), carWashRow('south', lat: 35.0)]
          : []);
    });
    var ready = false;
    geolocator((call) async => switch (call.method) {
          'isLocationServiceEnabled' => ready,
          'checkPermission' => 2,
          'getLastKnownPosition' => null,
          _ => _pos(35.0),
        });
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.listen(locationNotifierProvider, (_, __) {});
    List<CarWash>? list;
    c.listen(filteredCarWashListProvider, (_, v) => list = v.valueOrNull);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // 위치를 모를 때: 서울시청 기준 거리를 내 거리처럼 보여 주지 않는다.
    expect(list, hasLength(2));
    expect(list!.every((e) => e.distanceM == null), isTrue);
    final requests = backend.to('/car_wash').length;

    ready = true;
    await c.read(locationNotifierProvider.notifier).refresh();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(list!.first.id, 'south');
    expect(list!.first.distanceM, closeTo(0, 1));
    expect(backend.to('/car_wash').length, requests);
  });
}
