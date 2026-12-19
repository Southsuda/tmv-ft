#if os(iOS)
import Flutter
import UIKit
#elseif os(macOS)
import Cocoa
import FlutterMacOS
#endif

/// No-op iOS/macOS stub for the vendored `flutter_p2p_engine` plugin.
///
/// The upstream SwarmCloudKit XCFramework binary is compiled with a newer Swift
/// toolchain than GitHub Actions' `macos-15` Xcode ships, which breaks iOS
/// builds. Android keeps the full SwarmCloud implementation; on iOS/macOS P2P
/// stays disabled and streams pass straight through.
public class FlutterP2pEnginePlugin: NSObject, FlutterPlugin, FlutterStreamHandler {

  public static func register(with registrar: FlutterPluginRegistrar) {
    let instance = FlutterP2pEnginePlugin()
    #if os(iOS)
    let channel = FlutterMethodChannel(name: "p2p_engine", binaryMessenger: registrar.messenger())
    let events = FlutterEventChannel(name: "p2p_engine_stats", binaryMessenger: registrar.messenger())
    #elseif os(macOS)
    let channel = FlutterMethodChannel(name: "p2p_engine", binaryMessenger: registrar.messenger)
    let events = FlutterEventChannel(name: "p2p_engine_stats", binaryMessenger: registrar.messenger)
    #endif
    registrar.addMethodCallDelegate(instance, channel: channel)
    events.setStreamHandler(instance)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getSDKVersion":
      result("0.0.0-noop")
    case "init":
      result(0)
    case "parseStreamURL":
      let args = call.arguments as? [String: Any]
      result(args?["url"] as? String ?? "")
    case "isConnected":
      result(false)
    case "getPeerId":
      result("")
    default:
      result(nil)
    }
  }

  public func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    return nil
  }

  public func onCancel(withArguments arguments: Any?) -> FlutterError? {
    return nil
  }
}
