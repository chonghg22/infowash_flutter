import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let webLogin = WebLogin()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    MapThreadPriority.keepDefault()
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    webLogin.register(with: engineBridge.applicationRegistrar.messenger())
  }
}
