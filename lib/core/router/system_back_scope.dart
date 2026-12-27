import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

/// Android에 '뒤로 가기를 앱이 처리한다'고 알리는 값을 바로잡는다.
///
/// 이 값이 false면 Android는 앱에 묻지 않고 바로 나간다. Flutter는 화면 목록이 바뀐
/// Navigator만 보고 값을 정한다. 그래서 상세를 닫으면 바깥 Navigator에는 닫을 것이
/// 없다며 false를 보내고, 지도 탭 안에 남아 있는 목록은 놓친다. 라우터는 안쪽까지
/// 알고 있으므로 닫을 화면이 남아 있으면 true로 바꿔 보낸다.
class SystemBackScope extends StatelessWidget {
  const SystemBackScope({super.key, required this.router, required this.child});

  final GoRouter router;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return NotificationListener<NavigationNotification>(
      onNotification: (notification) {
        if (notification.canHandlePop || !router.canPop()) return false;
        const NavigationNotification(canHandlePop: true).dispatch(context);
        return true;
      },
      child: child,
    );
  }
}
