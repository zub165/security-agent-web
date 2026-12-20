import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SecurityChecks") else {
      return
    }
    let channel = FlutterMethodChannel(
      name: "com.securityagent.security_agent/checks",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "camera":
        // Enumerating devices does not need camera permission.
        let discovery = AVCaptureDevice.DiscoverySession(
          deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera],
          mediaType: .video,
          position: .unspecified
        )
        let ids = discovery.devices.map { $0.uniqueID }
        result(["count": ids.count, "ids": ids, "feature": !ids.isEmpty])
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
