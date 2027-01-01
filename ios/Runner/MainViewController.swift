import Flutter
import UIKit

/// iPadOS 26에서 창 크기를 줄이면 왼쪽 위에 창 조절 버튼이 생겨 뒤로 가기와 검색창을
/// 가린다. 그 높이만큼 안전 영역을 늘려 모든 화면이 버튼 아래에서 시작하게 한다.
final class MainViewController: FlutterViewController {
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // iPhone에는 이 버튼이 없지만 가로 화면에서 같은 계산이 0이 아닌 값을 준다.
    guard #available(iOS 26.0, *), traitCollection.userInterfaceIdiom == .pad,
      let window = view.window
    else { return }
    let below = window.edgeInsets(for: .safeArea(cornerAdaptation: .vertical)).top
    let extra = max(0, below - window.safeAreaInsets.top)
    if additionalSafeAreaInsets.top != extra { additionalSafeAreaInsets.top = extra }
  }
}
