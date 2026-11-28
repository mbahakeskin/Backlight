import AppKit
import WebKit

// A page's own full screen (a video's), as WebKit tells it through its full-screen delegate (`_setFullscreenDelegate:`,
// macOS: will/did enter, will/did exit, each with the page's view). Backlight's window keeps out of the way meanwhile:
// it leaves the menu bar and its own levels alone while the page has the screen, so the two don't fight over them as
// the page goes in and comes out.
@MainActor
final class PageFullScreen: NSObject {
    static let shared = PageFullScreen()
    /// A page of Backlight's is going into, in, or coming out of its own full screen.
    private(set) static var active = false
    private var watch: NSKeyValueObservation?

    static func attach(_ web: WKWebView) {
        let selector = NSSelectorFromString("_setFullscreenDelegate:")
        if web.responds(to: selector) { web.perform(selector, with: shared) }
        if Debug.enabled, shared.watch == nil {
            shared.watch = NSApp.observe(\.presentationOptions, options: [.new]) { app, _ in
                MainActor.assumeIsolated { Debug.log("fullscreen", "presentation options now \(app.presentationOptions.rawValue)") }
            }
        }
    }

    private func note(_ what: String, _ view: NSView) {
        Debug.log("fullscreen", "page \(what); window \(view.window.map { String(describing: type(of: $0)) } ?? "none"), options \(NSApp.presentationOptions.rawValue)")
    }

    @objc func _webViewWillEnterFullscreen(_ view: NSView) {
        PageFullScreen.active = true
        note("will enter", view)
    }
    @objc func _webViewDidEnterFullscreen(_ view: NSView) { note("did enter", view) }
    @objc func _webViewWillExitFullscreen(_ view: NSView) { note("will exit", view) }
    @objc func _webViewDidExitFullscreen(_ view: NSView) {
        PageFullScreen.active = false
        note("did exit", view)
        Windows.all.forEach { $0.pageLeftFullScreen() }
    }
}
