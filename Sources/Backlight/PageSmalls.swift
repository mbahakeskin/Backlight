import AppKit
import WebKit

// Small things a page is given, each a script or a decision of its own.
enum PageSmalls {
    /// A picture opened in a tab of its own sat on the page's white, glaring beside a dark window: as in Safari and
    /// Chrome it gets a neutral dark grey (Search's ImageBackdrop). Only a document that is the image itself.
    static let imageBackdrop = WKUserScript(source: """
    (() => {
      if (!(document.contentType || '').startsWith('image/') || !document.body) return;
      document.body.style.background = '#262626';
      document.body.style.margin = '0';
    })();
    """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)

    /// A window a page asked for and didn't get (WebKit lets a page open one only for a click or a key just before):
    /// it used to vanish without a word, and an "Open receipt" that waited on a fetch did nothing. The page's own
    /// window.open is watched, in the page's world (it is the page's function), and a refusal is said in the window with
    /// an Open (Search's BlockedPopups).
    static let blockedName = "backlightBlocked"
    static let blockedWatch = WKUserScript(source: """
    (() => {
      const open = window.open;
      if (!open || open.__backlight) return;
      const watched = function (url, ...rest) {
        const made = open.call(this, url, ...rest);
        if (!made && url) {
          try { window.webkit.messageHandlers.\(blockedName).postMessage(String(new URL(url, location.href))); } catch (e) {}
        }
        return made;
      };
      watched.__backlight = true;
      try { Object.defineProperty(window, 'open', { value: watched, writable: true, configurable: true }); } catch (e) {}
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)

    /// A file on this Mac that reads as text, whatever its name says (.log, .md, .py…): shown rather than saved to
    /// Downloads (Search's LocalText). Only a regular file of a few megabytes at most, UTF-8 with no NUL in it.
    static func text(at url: URL) -> Data? {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= 4 << 20,
              let data = try? Data(contentsOf: url), !data.contains(0), String(data: data, encoding: .utf8) != nil
        else { return nil }
        return data
    }
}

/// A page's window.open that WebKit refused, said in the window with an Open.
final class BlockedPopups: NSObject, WKScriptMessageHandler {
    static let shared = BlockedPopups()

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            guard let string = message.body as? String, let url = URL(string: string), ["http", "https"].contains(url.scheme ?? ""),
                  let tab = message.webView?.uiDelegate as? Tab, !tab.agentUnasked,
                  let window = tab.host as? BrowserWindow, window.shell.selected === tab else { return }
            let site = tab.url?.host() ?? "This page"
            window.say("\(site) wanted to open a window", actions: [
                Toast.Action(title: "Open", symbol: "macwindow.badge.plus", help: "Open it in a new tab", label: "Open the window it asked for") { [weak window, weak tab] in
                    window?.open(url, from: tab, select: true)
                }
            ])
        }
    }
}

/// The web's EyeDropper, which Chrome has and WebKit doesn't: `new EyeDropper().open()` shows the Mac's own magnifier
/// and gives the colour clicked anywhere on the screen, as colour pickers and design sites ask (yab's EyeDropper). Esc
/// gives the page the AbortError the standard says.
final class PageEyeDropper: NSObject, WKScriptMessageHandlerWithReply {
    static let shared = PageEyeDropper()
    static let name = "backlightEyeDropper"
    private var sampler: NSColorSampler?

    static let script = WKUserScript(source: """
    (() => {
      if (window.EyeDropper) return;
      class EyeDropper {
        open(options) {
          if (options && options.signal && options.signal.aborted) return Promise.reject(new DOMException('Aborted', 'AbortError'));
          return window.webkit.messageHandlers.\(name).postMessage('open').then((hex) => {
            if (hex === 0) throw new DOMException('A click or a key press is needed first.', 'NotAllowedError');
            if (!hex) throw new DOMException('The user canceled the selection.', 'AbortError');
            return { sRGBHex: hex };
          });
        }
      }
      Object.defineProperty(window, 'EyeDropper', { value: EyeDropper, writable: true, configurable: true });
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)

    /// Whether the person has just clicked or pressed a key in the frame: asked in a world the page can't reach, by the one
    /// way that doesn't count as a click itself (WebKit's public ones run a script as if the person had asked for it, and
    /// the answer was always yes). No, on a WebKit without it.
    private static func isActive(_ frame: WKFrameInfo, of web: WKWebView, _ done: @escaping @MainActor (Bool) -> Void) {
        let ask = NSSelectorFromString("_evaluateJavaScript:withSourceURL:inFrame:inContentWorld:withUserGesture:completionHandler:")
        guard web.responds(to: ask) else { return done(false) }
        typealias Ask = @convention(c) (AnyObject, Selector, NSString, NSURL?, WKFrameInfo?, WKContentWorld, Bool, @escaping @convention(block) (AnyObject?, NSError?) -> Void) -> Void
        unsafeBitCast(web.method(for: ask), to: Ask.self)(web, ask, "navigator.userActivation.isActive", nil, frame, .defaultClient, false) { answer, _ in
            MainActor.assumeIsolated { done(answer as? Bool == true) }
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        // As the standard says, only just after a click or a key in that page or frame, and never two at once.
        guard let web = message.webView else { return replyHandler(0, nil) }
        Self.isActive(message.frameInfo, of: web) { [weak self] active in
            guard let self, active, self.sampler == nil else { return replyHandler(0, nil) }
            let made = NSColorSampler()
            sampler = made
            made.show { [weak self] colour in
                MainActor.assumeIsolated {
                    self?.sampler = nil
                    guard let rgb = colour?.usingColorSpace(.sRGB) else { return replyHandler(NSNull(), nil) }
                    let hex = String(format: "#%02x%02x%02x", Int((rgb.redComponent * 255).rounded()), Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
                    replyHandler(hex, nil)
                }
            }
        }
    }
}

/// A page the blocker broke. Someone reloading the same site three times in twenty seconds is most likely looking at a
/// player that won't start or a checkout that won't finish: the window asks "Page not working?" and offers uBlock's
/// own panel, where the site can be let off. Once a visit at most; only reloads the person asked for (⌘R, the button)
/// count, in memory only (yab's Unbreak, after DuckDuckGo's).
@MainActor
enum Unbreak {
    private static var reloads: [ObjectIdentifier: (site: String, times: [Date])] = [:]
    private static var asked: Set<String> = []

    static func reloaded(_ tab: Tab, in window: BrowserWindow) {
        guard let site = tab.url?.host(), Extensions.shared.hasBlocker, !asked.contains(site) else { return }
        let id = ObjectIdentifier(tab)
        let now = Date()
        var entry: (site: String, times: [Date]) = reloads[id].flatMap { $0.site == site ? $0 : nil } ?? (site, [])
        entry.times = entry.times.filter { now.timeIntervalSince($0) < 20 } + [now]
        reloads[id] = entry
        guard entry.times.count >= 3 else { return }
        asked.insert(site)
        reloads[id] = nil
        window.say("Page not working? The ad blocker may have taken something it needs", actions: [
            Toast.Action(title: "uBlock", symbol: "shield.slash", help: "Open uBlock to let this site off", label: "Open uBlock's panel") { [weak tab] in
                guard let tab, let blocker = Extensions.shared.contexts.first(where: { $0.uniqueIdentifier == Extensions.blockerID }) else { return }
                blocker.performAction(for: tab.stand)
            }
        ], lasting: true)
    }
}
