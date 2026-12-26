import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/analytics/analytics.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/map_apps.dart';
import '../../data/models/car_wash.dart';
import '../../providers/location_provider.dart';
import 'app_sheet.dart';

/// 상세 화면과 즐겨찾기가 함께 쓰는 전화·길찾기.

Future<void> callPhone(BuildContext context, String phone) async {
  final messenger = ScaffoldMessenger.of(context);
  Analytics.instance.callClick();
  final uri = Uri(scheme: 'tel', path: phone);
  try {
    if (await canLaunchUrl(uri) && await launchUrl(uri)) return;
  } catch (e) {
    debugPrint('전화 연결 실패: ${e.runtimeType}');
  }
  messenger.showSnackBar(const SnackBar(content: Text('전화 앱을 열 수 없어요')));
}

const _lastMapAppKey = 'last_map_app';

/// 설치된 지도 앱이 하나면 바로 열고, 둘 다 있으면 고르게 한다(지난번 앱이 맨 위).
/// 하나도 없으면 카카오맵 웹으로 연다.
Future<void> openDirections(
  BuildContext context,
  WidgetRef ref,
  CarWash carWash,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final location = ref.read(locationNotifierProvider.notifier);
  final apps = [
    for (final app in MapApp.values)
      if (await _isInstalled(app.uri(carWash))) app,
  ];
  final prefs = await SharedPreferences.getInstance();

  MapApp? app = apps.firstOrNull;
  if (apps.length > 1) {
    final last = prefs.getString(_lastMapAppKey);
    apps.sort((a, b) =>
        (a.name == last ? 0 : 1).compareTo(b.name == last ? 0 : 1));
    if (!context.mounted) return;
    app = await _pickMapApp(context, carWash, apps, last);
    if (app == null) return;
  }

  // 출발 위치는 카카오맵 앱에만 보낸다.
  Position? from;
  if (app == MapApp.kakao) {
    if (_findingOrigin) return; // 확인하는 사이 또 누른 경우
    _findingOrigin = true;
    try {
      from = await _findOrigin(location, messenger);
    } finally {
      _findingOrigin = false;
    }
  }

  Analytics.instance
      .directionsClick(app == null ? 'kakao_web' : '${app.name}_app');
  try {
    final opened = await launchUrl(
      app?.uri(carWash, from: from) ?? MapApp.web(carWash),
      mode: LaunchMode.externalApplication,
    );
    if (opened) {
      if (app != null) await prefs.setString(_lastMapAppKey, app.name);
      return;
    }
  } catch (e) {
    debugPrint('길찾기 열기 실패: ${e.runtimeType}');
  }
  messenger.showSnackBar(const SnackBar(content: Text('지도를 열 수 없어요')));
}

bool _findingOrigin = false;

/// 최근 위치가 없으면 짧게 새로 찾는다. 그래도 없으면 null(도착지만 표시).
Future<Position?> _findOrigin(
  LocationNotifier location,
  ScaffoldMessengerState messenger,
) async {
  final recent = await location.recentPosition();
  if (recent != null || !await location.canLocate()) return recent;
  messenger
    ..removeCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text('출발 위치를 확인하고 있어요')));
  final fresh = await location.freshPosition();
  messenger.hideCurrentSnackBar();
  return fresh;
}

Future<bool> _isInstalled(Uri uri) async {
  try {
    return await canLaunchUrl(uri);
  } catch (_) {
    return false;
  }
}

Future<MapApp?> _pickMapApp(
  BuildContext context,
  CarWash carWash,
  List<MapApp> apps,
  String? last,
) =>
    showAppSheet<MapApp>(
      context,
      title: '어떤 앱으로 길을 찾을까요?',
      body: '도착지: ${carWash.name}',
      builder: (context) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Column(
          children: [
            for (final app in apps)
              ListTile(
                minTileHeight: 60,
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: const CircleAvatar(
                  backgroundColor: Color(0xFFE3F2FD),
                  child: Icon(Icons.directions, color: AppTheme.primary),
                ),
                title: Text(
                  app.label,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: app.name == last
                    ? const Text(
                        '지난번에 사용',
                        style: TextStyle(fontSize: 12, color: AppTheme.primary),
                      )
                    : null,
                trailing: const Icon(
                  Icons.chevron_right,
                  color: AppTheme.textSecondary,
                ),
                onTap: () => Navigator.pop(context, app),
              ),
          ],
        ),
      ),
    );
