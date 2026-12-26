import 'package:geolocator/geolocator.dart';

import '../../data/models/car_wash.dart';

/// 길찾기에 쓸 수 있는 지도 앱.
enum MapApp {
  naver('네이버지도'),
  kakao('카카오맵');

  const MapApp(this.label);
  final String label;

  /// 이 앱으로 [to]까지 길을 찾는 주소.
  ///
  /// - 네이버: 출발지를 비우면 현재 위치를 쓴다(공식 문서의 기본값).
  /// - 카카오: 공식 문서의 길찾기에는 늘 출발지가 있다. 위치를 모르면 문서에 있는
  ///   '좌표로 이동'으로 도착지를 표시해 앱에서 길찾기를 누르게 한다.
  Uri uri(CarWash to, {Position? from}) => switch (this) {
        naver => Uri.parse(
            'nmap://navigation?dlat=${to.lat}&dlng=${to.lng}'
            '&dname=${Uri.encodeComponent(to.name)}'
            '&appname=com.infowash.app',
          ),
        kakao => Uri.parse(
            from == null
                ? 'kakaomap://look?p=${to.lat},${to.lng}'
                : 'kakaomap://route?sp=${from.latitude},${from.longitude}'
                    '&ep=${to.lat},${to.lng}&by=car',
          ),
      };

  /// 지도 앱이 하나도 없을 때 여는 카카오맵 웹 길찾기.
  /// 주소를 쉼표로 나누는 형식이라 이름의 쉼표와 빗금은 뺀다.
  static Uri web(CarWash to) {
    final name = to.name.replaceAll(RegExp('[,/]'), ' ').trim();
    return Uri.parse(
      'https://map.kakao.com/link/to/'
      '${Uri.encodeComponent(name)},${to.lat},${to.lng}',
    );
  }
}
