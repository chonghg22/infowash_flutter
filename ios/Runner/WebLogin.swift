import AuthenticationServices
import Flutter
import UIKit

/// 로그인 웹 화면을 앱 안의 인증 창으로 연다.
///
/// App Store 심사 지침 4는 로그인하러 기본 브라우저로 나가는 것을 허용하지 않는다.
/// `start`는 돌아온 주소를 주고, 사용자가 창을 닫으면 nil을 준다.
final class WebLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
  static let channelName = "com.infowash.app/web_login"

  private var session: ASWebAuthenticationSession?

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
    let session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) {
      [weak self] callback, error in
      self?.session = nil
      if let callback {
        result(callback.absoluteString)
      } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
        result(nil)
      } else {
        result(FlutterError(code: "failed", message: error?.localizedDescription, details: nil))
      }
    }
    session.presentationContextProvider = self
    self.session = session
    // false면 완료 처리도 불리지 않을 수 있다. 그때 답하지 않으면 로그인 버튼이 계속 돈다.
    if !session.start(), self.session != nil {
      self.session = nil
      result(FlutterError(code: "not_started", message: nil, details: nil))
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
    return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
  }
}
