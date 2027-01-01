import Foundation
import ObjectiveC

/// 네이버 지도 SDK(3.23.0)는 지도 파일을 읽는 스레드의 우선순위를 0으로 낮춘다. 기기가 바쁘면
/// 이 스레드가 차례를 얻지 못해, 통신은 되는데도 마커만 나오고 지도 바탕이 계속 빈다.
/// SDK에 이를 바꾸는 설정이 없어, SDK의 스레드가 스스로 낮추는 것만 막아 기본 우선순위로 둔다.
/// 다른 스레드는 그대로다. SDK가 스레드 이름을 바꾸면 아무 일도 하지 않는다.
enum MapThreadPriority {
  static let threadPrefix = "com.naver.nmaps."

  /// 지도를 만들기 전에 한 번 부른다.
  static func keepDefault() { _ = installed }

  private static let installed: Void = {
    let selector = NSSelectorFromString("setThreadPriority:")
    guard let method = class_getInstanceMethod(Thread.self, selector) else { return }
    typealias Setter = @convention(c) (Thread, Selector, Double) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Setter.self)
    let setter: @convention(block) (Thread, Double) -> Void = { thread, priority in
      if thread === Thread.current, isMapThread() { return }
      original(thread, selector, priority)
    }
    method_setImplementation(method, imp_implementationWithBlock(setter))
  }()

  private static func isMapThread() -> Bool {
    var name = [CChar](repeating: 0, count: 64)
    guard pthread_getname_np(pthread_self(), &name, name.count) == 0 else { return false }
    return String(cString: name).hasPrefix(threadPrefix)
  }
}
