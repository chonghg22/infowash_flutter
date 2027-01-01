import Flutter
import UIKit
import XCTest

@testable import Runner

class RunnerTests: XCTestCase {

  /// 커널이 실제로 쓰는 값. pthread_getschedparam은 바뀌기 전 값을 준다.
  private func currentPriority() -> Int32 {
    var info = thread_extended_info()
    var count = mach_msg_type_number_t(
      MemoryLayout<thread_extended_info>.size / MemoryLayout<integer_t>.size)
    let size = Int(count)
    let status = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: size) {
        thread_info(pthread_mach_thread_np(pthread_self()),
          thread_flavor_t(THREAD_EXTENDED_INFO), $0, &count)
      }
    }
    return status == KERN_SUCCESS ? info.pth_priority : -1
  }

  /// 이름이 [name]인 스레드가 스스로 우선순위를 0으로 낮춘 뒤의 값
  private func priorityAfterLowering(name: String) -> Int32 {
    var result: Int32 = -1
    let done = expectation(description: name)
    let thread = Thread {
      pthread_setname_np(name)
      Thread.current.threadPriority = 0
      result = self.currentPriority()
      done.fulfill()
    }
    thread.start()
    wait(for: [done], timeout: 10)
    return result
  }

  func testOnlyMapThreadsKeepDefaultPriority() {
    MapThreadPriority.keepDefault()
    XCTAssertEqual(priorityAfterLowering(name: "other"), 0)
    XCTAssertGreaterThan(
      priorityAfterLowering(name: "com.naver.nmaps.DefaultFileSource"), 0)
  }

}
