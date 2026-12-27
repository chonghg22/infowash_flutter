import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/constants/app_constants.dart';

/// 하단 내비게이션 쉘
///
/// 지도(첫 탭)는 다시 만들면 그림이 나올 때까지 1~2초 가려지므로 다른 탭에 있는 동안
/// 숨겨만 둔다. 목록과 즐겨찾기는 들어올 때마다 새로 만든다.
///
/// 탭 추가 시 AppConstants.bottomNavTabs 배열만 수정하면 됩니다.
class MainShell extends StatelessWidget {
  const MainShell({super.key, required this.shownIndex, required this.tabs});

  /// 지금 화면이 들어 있는 탭. 지도 검색창으로 연 목록은 지도 탭 위에 쌓이므로
  /// 켜 보이는 탭과 다를 수 있다.
  final int shownIndex;

  /// 탭 순서대로의 화면
  final List<Widget> tabs;

  static const _tabRoutes = [
    AppRoutes.home,
    AppRoutes.list,
    AppRoutes.favorite,
    // TODO v2.0: AppRoutes.market,
  ];

  static const _tabIcons = [
    Icons.map_outlined,
    Icons.list_alt_outlined,
    Icons.favorite_border,
    // TODO v2.0: Icons.store_outlined,
  ];

  static const _tabActiveIcons = [
    Icons.map,
    Icons.list_alt,
    Icons.favorite,
    // TODO v2.0: Icons.store,
  ];

  /// 켜 보이는 탭. 주소로 정한다.
  int _currentIndex(BuildContext context) {
    final location = GoRouterState.of(context).uri.toString();
    for (int i = 0; i < _tabRoutes.length; i++) {
      if (location.startsWith(_tabRoutes[i])) return i;
    }
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final currentIndex = _currentIndex(context);
    const items = AppConstants.bottomNavTabs;
    final onMap = shownIndex == 0;

    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            offstage: !onMap,
            child: ExcludeFocus(
              excluding: !onMap,
              child: TabVisibility(visible: onMap, child: tabs.first),
            ),
          ),
          if (!onMap) tabs[shownIndex],
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: currentIndex,
        onTap: (index) {
          if (index != currentIndex) {
            context.go(_tabRoutes[index]);
          }
        },
        items: List.generate(items.length, (i) {
          return BottomNavigationBarItem(
            icon: Icon(_tabIcons[i]),
            activeIcon: Icon(_tabActiveIcons[i]),
            label: items[i].label,
          );
        }),
      ),
    );
  }
}

/// 이 탭이 지금 보이는지. 숨은 채 살아 있는 화면이 할 일을 미루는 데 쓴다.
class TabVisibility extends InheritedWidget {
  const TabVisibility({
    super.key,
    required this.visible,
    required super.child,
  });

  final bool visible;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<TabVisibility>()
          ?.visible ??
      true;

  @override
  bool updateShouldNotify(TabVisibility oldWidget) =>
      visible != oldWidget.visible;
}

// AppRoutes 참조용 (circular import 방지를 위해 여기서 재정의)
class AppRoutes {
  static const home = '/home';
  static const list = '/list';
  static const favorite = '/favorite';
  // TODO v2.0: static const market = '/market';
}
