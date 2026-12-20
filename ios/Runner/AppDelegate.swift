import Flutter
import UIKit
import WebKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    WKWebView.swizzleInlineMediaPlayback()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
  }
}

private extension WKWebView {
  static var inlineSwizzled = false

  static let inlineVideoScriptSource = """
  (function() {
    function patch(v) {
      if (!v || v.tagName !== 'VIDEO') return;
      try {
        v.setAttribute('playsinline', '');
        v.setAttribute('webkit-playsinline', '');
        v.playsInline = true;
        v.webkitEnterFullscreen = function() {};
        v.webkitEnterFullScreen = function() {};
        v.requestFullscreen = function() { return Promise.resolve(); };
        v.webkitRequestFullscreen = function() {};
        v.webkitRequestFullScreen = function() {};
      } catch (_) {}
    }
    try {
      if (window.HTMLVideoElement && HTMLVideoElement.prototype) {
        HTMLVideoElement.prototype.webkitEnterFullscreen = function() {};
        HTMLVideoElement.prototype.webkitEnterFullScreen = function() {};
        HTMLVideoElement.prototype.requestFullscreen = function() { return Promise.resolve(); };
        HTMLVideoElement.prototype.webkitRequestFullscreen = function() {};
        HTMLVideoElement.prototype.webkitRequestFullScreen = function() {};
      }
    } catch (_) {}
    function scan(root) {
      try {
        (root || document).querySelectorAll('video').forEach(patch);
      } catch (_) {}
    }
    scan(document);
    try {
      new MutationObserver(function(muts) {
        for (var i = 0; i < muts.length; i++) {
          var added = muts[i].addedNodes || [];
          for (var j = 0; j < added.length; j++) {
            var n = added[j];
            if (n.tagName === 'VIDEO') patch(n);
            else if (n.querySelectorAll) scan(n);
          }
        }
      }).observe(document.documentElement || document, { childList: true, subtree: true });
    } catch (_) {}
  })();
  """

  static func swizzleInlineMediaPlayback() {
    guard !inlineSwizzled else { return }
    inlineSwizzled = true

    let originalSelector = #selector(WKWebView.init(frame:configuration:))
    let swizzledSelector = #selector(WKWebView.init(tm_frame:configuration:))
    guard
      let originalMethod = class_getInstanceMethod(WKWebView.self, originalSelector),
      let swizzledMethod = class_getInstanceMethod(WKWebView.self, swizzledSelector)
    else { return }
    method_exchangeImplementations(originalMethod, swizzledMethod)
  }

  @objc dynamic convenience init(tm_frame frame: CGRect, configuration: WKWebViewConfiguration) {
    configuration.allowsInlineMediaPlayback = true
    configuration.mediaTypesRequiringUserActionForPlayback = []
    if #available(iOS 15.4, *) {
      configuration.preferences.isElementFullscreenEnabled = false
    }
    let script = WKUserScript(
      source: WKWebView.inlineVideoScriptSource,
      injectionTime: .atDocumentStart,
      forMainFrameOnly: false
    )
    configuration.userContentController.addUserScript(script)
    self.init(tm_frame: frame, configuration: configuration)
  }
}
