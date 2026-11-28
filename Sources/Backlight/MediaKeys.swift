import AppKit
import WebKit

// A paused tab gives the media keys back.
//
// Once a page plays sound, WebKit makes Backlight the Mac's Now Playing app: the play/pause keys and a tap on AirPods
// come here, and stay here after the video is paused, for good, so a tab paused and forgotten took the keys from Spotify
// or Music. What WebKit goes by is the element's own `muted`: a muted element is never the Now Playing one, and with none
// left, the Mac gives the keys back to the app before (Search measured it, MediaKeys.swift there).
//
// So a tab that played and has been quiet for ten seconds has its paused media muted, by a script in Backlight's world,
// and unmuted the moment one of them plays again (their own play, never a page's made-up event). Ten seconds, so the key
// pressed twice still resumes the video; and while Backlight is the app in front the tab paused last keeps the keys
// (the Play key goes on meaning that video), handing them back as Backlight goes to the background. A page that mutes
// or unmutes its media itself has the last word. Only the page's own frame: a player inside another site's frame keeps
// the keys as before.
@MainActor
enum MediaKeys {
    static let watch = WKUserScript(source: """
    (() => {
      if (window.__backlightMedia) return;
      const played = new WeakSet(), held = new WeakSet();
      addEventListener('play', (e) => {
        if (!e.isTrusted) return;
        const el = e.target;
        played.add(el);
        if (held.has(el)) { held.delete(el); el.muted = false; }
      }, true);
      addEventListener('volumechange', (e) => { if (held.has(e.target) && !e.target.muted) held.delete(e.target); }, true);
      window.__backlightMedia = () => {
        let n = 0;
        document.querySelectorAll('audio, video').forEach((el) => {
          if (played.has(el) && el.paused && !el.muted) { held.add(el); el.muted = true; n++; }
        });
        return n;
      };
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)

    private static var timers: [ObjectIdentifier: DispatchWorkItem] = [:]
    /// Tabs whose ten seconds ran out while Backlight was in front: they hand back as it goes to the background.
    private static var waiting: [Weak] = []
    private final class Weak { weak var tab: Tab?; init(_ tab: Tab) { self.tab = tab } }
    private static var watching: NSObjectProtocol?

    static func heard(_ tab: Tab, playing: Bool) {
        let id = ObjectIdentifier(tab)
        timers.removeValue(forKey: id)?.cancel()
        waiting.removeAll { $0.tab == nil || $0.tab === tab }
        guard !playing else { return }
        start()
        let item = DispatchWorkItem { [weak tab] in
            MainActor.assumeIsolated {
                timers[id] = nil
                guard let tab, !tab.isPlayingAudio else { return }
                if NSApp.isActive { waiting.append(Weak(tab)) } else { handBack(tab) }
            }
        }
        timers[id] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: item)
    }

    private static func start() {
        guard watching == nil else { return }
        watching = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let tabs = waiting.compactMap(\.tab)
                waiting = []
                tabs.forEach(handBack)
            }
        }
    }

    private static func handBack(_ tab: Tab) {
        guard let web = tab.webView, !tab.isFrozen, !tab.isPlayingAudio else { return }
        web.evaluateJavaScript("window.__backlightMedia ? window.__backlightMedia() : 0", in: nil, in: .defaultClient) { result in
            if case .success(let count) = result, let count = count as? Int, count > 0 {
                Debug.log("mute", "\(tab.name): \(count) paused player(s) muted so the media keys go back")
            }
        }
    }
}
