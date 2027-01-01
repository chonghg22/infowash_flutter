import AuthenticationServices
import Flutter
import UIKit

/// 로그인 웹 화면을 앱 안의 인증 창으로 연다.
///
/// Apple은 로그인하러 기본 브라우저로 나가는 것을 허용하지 않는다(심사 지침 4).
/// `start`는 돌아온 주소를 주고, 사용자가 창을 닫으면 nil을 준다.
/// 돌아올 주소는 세션에만 알려 준다. Info.plist에 등록하면 다른 앱이 보낸 링크도 들어온다.
final class WebLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
  static let channelName = "com.infowash.app/web_login"

  private var session: ASWebAuthenticationSession?
  private var anchor: UIWindow?
  private var reply: FlutterResult?

  func register(with messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "start" else { return result(FlutterMethodNotImplemented) }
        guard let args = call.arguments as? [String: String],
          let url = args["url"].flatMap(URL.init(string:)),
          let scheme = args["scheme"]
        else { return result(FlutterError(code: "bad_arguments", message: nil, details: nil)) }
        self.start(url: url, scheme: scheme, result: result)
      }
  }

  private func start(url: URL, scheme: String, result: @escaping FlutterResult) {
    guard reply == nil else {
      return result(FlutterError(code: "already_running", message: nil, details: nil))
    }
    // 창 없이 시작하면 완료 처리가 불리지 않아 로그인 버튼이 계속 돈다.
    guard let window = Self.visibleWindow() else {
      return result(FlutterError(code: "no_window", message: nil, details: nil))
    }
    let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) {
      [weak self] callback, error in
      if let callback {
        self?.finish(callback.absoluteString)
      } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
        self?.finish(nil)
      } else {
        self?.finish(FlutterError(code: "failed", message: error?.localizedDescription, details: nil))
      }
    }
    session.presentationContextProvider = self
    self.session = session
    anchor = window
    reply = result
    if !session.start() {
      finish(FlutterError(code: "not_started", message: nil, details: nil))
    }
  }

  /// 답은 한 번만 보낸다. 시작하지 못한 뒤에 완료 처리가 늦게 불려도 무시한다.
  private func finish(_ value: Any?) {
    let reply = self.reply
    self.reply = nil
    session = nil
    anchor = nil
    reply?(value)
  }

  private static func visibleWindow() -> UIWindow? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
    return windows.first(where: \.isKeyWindow) ?? windows.first
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    anchor ?? ASPresentationAnchor()
  }
}
