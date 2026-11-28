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
