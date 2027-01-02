import AuthenticationServices
import CryptoKit
import Flutter
import UIKit

/// Apple 기본 인증 창을 띄우고 받은 값을 Flutter에 준다.
///
/// `start`는 `idToken`과 `code`를 주고, 사용자가 창을 닫으면 nil을 준다.
/// 이름과 이메일은 쓰지 않으므로 요청하지 않는다.
final class AppleLogin: NSObject {
  static let channelName = "com.infowash.app/apple_login"

  private var controller: ASAuthorizationController?
  private var anchor: UIWindow?
  private var reply: FlutterResult?

  func register(with registrar: FlutterBaseRegistrar) {
    FlutterMethodChannel(name: Self.channelName, binaryMessenger: registrar.messenger())
      .setMethodCallHandler { call, result in
        guard call.method == "start" else { return result(FlutterMethodNotImplemented) }
        self.start(nonce: (call.arguments as? [String: String])?["nonce"], result: result)
      }
    registrar.register(AppleButtonFactory(), withId: AppleButtonFactory.viewType)
  }

  private func start(nonce: String?, result: @escaping FlutterResult) {
    guard reply == nil else {
      return result(FlutterError(code: "already_running", message: nil, details: nil))
    }
    guard let window = UIWindow.visible else {
      return result(FlutterError(code: "no_window", message: nil, details: nil))
    }
    let request = ASAuthorizationAppleIDProvider().createRequest()
    // Apple에는 해시만 주고 원래 값은 Supabase에 준다. Supabase가 둘이 맞는지 본다.
    request.nonce = nonce.map { raw in
      SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    let controller = ASAuthorizationController(authorizationRequests: [request])
    controller.delegate = self
    controller.presentationContextProvider = self
    self.controller = controller
    anchor = window
    reply = result
    controller.performRequests()
  }

  /// 앞선 로그인의 늦은 답이 지금 로그인을 끝내지 않게 한다.
  private func finish(_ controller: ASAuthorizationController, _ value: Any?) {
    guard controller === self.controller else { return }
    let reply = self.reply
    self.reply = nil
    self.controller = nil
    anchor = nil
    reply?(value)
  }
}

extension AppleLogin: ASAuthorizationControllerDelegate,
  ASAuthorizationControllerPresentationContextProviding
{
  func authorizationController(
    controller: ASAuthorizationController,
    didCompleteWithAuthorization authorization: ASAuthorization
  ) {
    let credential = authorization.credential as? ASAuthorizationAppleIDCredential
    func text(_ data: Data?) -> String? { data.flatMap { String(data: $0, encoding: .utf8) } }
    finish(
      controller,
      ["idToken": text(credential?.identityToken), "code": text(credential?.authorizationCode)]
        .compactMapValues { $0 })
  }

  func authorizationController(
    controller: ASAuthorizationController, didCompleteWithError error: Error
  ) {
    let code = (error as? ASAuthorizationError)?.code
    if code == .canceled {
      finish(controller, nil)
    } else {
      finish(
        controller,
        FlutterError(
          code: code == .unknown ? "unknown" : "failed",
          message: error.localizedDescription, details: nil))
    }
  }

  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    anchor ?? ASPresentationAnchor()
  }
}

/// Apple이 제공하는 버튼. 로고, 문구, 비율이 늘 버튼 지침에 맞는다.
/// 모양만 쓰고 누르는 처리는 Flutter가 한다.
private final class AppleButtonFactory: NSObject, FlutterPlatformViewFactory {
  static let viewType = "com.infowash.app/apple_button"

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?
  ) -> FlutterPlatformView {
    AppleButton(radius: args as? Double ?? 0)
  }
}

private final class AppleButton: NSObject, FlutterPlatformView {
  private let button = ASAuthorizationAppleIDButton(type: .signIn, style: .black)

  init(radius: Double) {
    button.cornerRadius = radius
  }

  func view() -> UIView { button }
}
