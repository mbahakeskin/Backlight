import WebKit

// Where a page was, beyond the window's own scroll, kept for when the tab
// comes back from an unload or a relaunch.
//
// A page that scrolls in a box of its own (Notion, a mail list, a page held
// in a frame that fills the window: the course notes that keep every chapter
// in one srcdoc iframe) is always at 0 to the window, so the window's scroll
// alone brought it back at its top. So as a tab leaves the screen the boxes
// that are scrolled, and the frames of the page's own origin, are noted too
// (by id, or by their place among their parent's children), and put back
// once the page has loaded again, a few times while it is still growing,
// until they fit or the person scrolls or clicks themself.
//
// And what the page kept for the length of its tab (sessionStorage: a form's
// step, a checkout's state, a filter) went with an unload, since a new web
// view starts with none. It is taken at the same moment with WebKit's own
// `fetchData(of:)` (every origin of the page, frames too, any size; the page's
// own JavaScript copied one origin's, under 500 000 characters), kept in memory
// only (never in the session file), and given back with `restoreData` before
// the new view loads, where WebKit keeps it to the origins it came from.
enum Keepsake {
    /// Run as the tab leaves the screen, in Backlight's world: whether something is typed and not sent, the window's
    /// scroll and the boxes and frames (as JSON). The page's session storage is WebKit's own to hand over
    /// (`Tab.keepSessionStorage`).
    static let collect = """
    (() => {
      const path = (el, doc) => {
        const p = [];
        while (el && el !== doc.documentElement) {
          const parent = el.parentElement;
          if (!parent) break;
          p.unshift(Array.prototype.indexOf.call(parent.children, el));
          el = parent;
        }
        return p;
      };
      const scan = (doc, depth) => {
        const out = {};
        const win = doc.defaultView;
        if (depth > 0 && win && (win.scrollX || win.scrollY)) { out.x = win.scrollX; out.y = win.scrollY; }
        const e = [];
        const root = doc.body || doc.documentElement;
        if (root) {
          const walker = doc.createTreeWalker(root, NodeFilter.SHOW_ELEMENT);
          let el, seen = 0;
          while ((el = walker.nextNode()) && e.length < 40 && seen++ < 30000) {
            if ((el.scrollTop > 0 || el.scrollLeft > 0) && el !== doc.body && el !== doc.scrollingElement) {
              e.push(el.id ? { id: el.id, x: el.scrollLeft, y: el.scrollTop } : { p: path(el, doc), x: el.scrollLeft, y: el.scrollTop });
            }
          }
        }
        if (e.length) out.e = e;
        if (depth < 3) {
          const f = [];
          doc.querySelectorAll('iframe, frame').forEach((frame, i) => {
            let inner = null;
            try { inner = frame.contentDocument; } catch (err) {}
            if (!inner) return;
            const s = scan(inner, depth + 1);
            if (s.x || s.y || s.e || s.f) { s.i = i; f.push(s); }
          });
          if (f.length) out.f = f;
        }
        return out;
      };
      let inner = null;
      try { const s = scan(document, 0); if (s.e || s.f) inner = JSON.stringify(s); } catch (err) {}
      return { typed: typeof typedAndNotSent === 'function' && typedAndNotSent(), x: scrollX, y: scrollY, inner: inner };
    })()
    """

    /// The body of an async function given `main` ([x, y] or null) and `inner` (the JSON `collect` made, or null):
    /// puts them back, again every quarter second while some don't fit yet, for six seconds at most, and once more
    /// half a second after they all did; never after the person scrolls, clicks or presses a key.
    static let restore = """
    let stopped = false;
    for (const kind of ['wheel', 'keydown', 'mousedown', 'touchstart']) {
      addEventListener(kind, () => { stopped = true; }, { once: true, capture: true, passive: true });
    }
    const until = Date.now() + 6000;
    const find = (doc, item) => {
      if (item.id) return doc.getElementById(item.id);
      let el = doc.documentElement;
      for (const i of item.p || []) { el = el && el.children[i]; }
      return el;
    };
    const near = (a, b) => Math.abs((a || 0) - (b || 0)) <= 2;
    const apply = (doc, s) => {
      let left = 0;
      const win = doc.defaultView;
      if (win && (s.x || s.y) && !(near(win.scrollX, s.x) && near(win.scrollY, s.y))) {
        win.scrollTo(s.x || 0, s.y || 0);
        if (!near(win.scrollY, s.y)) left++;
      }
      for (const item of s.e || []) {
        const el = find(doc, item);
        if (!el) { left++; continue; }
        if (!near(el.scrollTop, item.y) || !near(el.scrollLeft, item.x)) {
          el.scrollTop = item.y; el.scrollLeft = item.x;
          if (!near(el.scrollTop, item.y)) left++;
        }
      }
      if (s.f) {
        const frames = doc.querySelectorAll('iframe, frame');
        for (const f of s.f) {
          let inner = null;
          try { inner = frames[f.i] && frames[f.i].contentDocument; } catch (err) {}
          if (!inner || inner.readyState === 'loading' || !inner.body) { left++; continue; }
          left += apply(inner, f);
        }
      }
      return left;
    };
    let wanted = {};
    try { if (inner) wanted = JSON.parse(inner); } catch (err) {}
    if (main) { wanted.x = main[0]; wanted.y = main[1]; }
    const tick = () => {
      if (stopped) return;
      let left = 0;
      try { left = apply(document, wanted); } catch (err) {}
      if (left > 0 && Date.now() < until) setTimeout(tick, 250);
      else setTimeout(() => { if (!stopped) { try { apply(document, wanted); } catch (err) {} } }, 500);
    };
    tick();
    return true;
    """

    /// Back to a page that keeps its own scroll comes back where it was left. GitHub's issue and pull request pages
    /// say they put their scroll back themselves (history.scrollRestoration = 'manual'); Chrome brings them out of its
    /// back-forward cache where they were, WebKit at the very top, Safari included (Search, KeptScroll.swift, measured
    /// 1009 points down in Chrome, 0 in WebKit). So a page going into the cache in manual mode leaves its place here,
    /// and coming back out still at the top goes back there; its own pageshow handlers run after this, so a page that
    /// scrolls itself has the last word. A page reloaded, or that came back anywhere but the top, is never touched.
    static let manualScroll = WKUserScript(source: """
    (function () {
      var kept = null;
      addEventListener('pagehide', function (e) {
        kept = e.persisted && history.scrollRestoration === 'manual' ? [window.scrollX, window.scrollY] : null;
      });
      addEventListener('pageshow', function (e) {
        var was = kept;
        kept = null;
        if (!e.persisted || !was || !(was[0] || was[1])) return;
        if (window.scrollX === 0 && window.scrollY === 0) window.scrollTo(was[0], was[1]);
      });
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)

    /// Space and the arrow keys on a video with the browser's own controls, as in Chrome and Firefox: once such a video
    /// has been clicked, Space plays or pauses it and ← → go five seconds back or on. WebKit's controls take Space only in
    /// full screen; in the page the keys did nothing, in Safari too. Players a site draws itself (YouTube's) handle
    /// their own keys and are left alone: only a <video> or <audio> showing the browser's controls, holding the focus,
    /// and a key the page left unused, with no ⌘, ⌃ or ⌥ (Search, VideoKeys.swift).
    static let videoKeys = WKUserScript(source: #"""
    (() => {
      addEventListener('keydown', (e) => {
        if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey) return;
        const media = e.target;
        if (!(media instanceof HTMLMediaElement) || !media.controls) return;
        if (document.fullscreenElement || media.webkitDisplayingFullscreen) return;
        if (e.key === ' ' && !e.shiftKey) {
          if (media.paused || media.ended) media.play().catch(() => {}); else media.pause();
        } else if ((e.key === 'ArrowLeft' || e.key === 'ArrowRight') && !e.shiftKey && isFinite(media.duration)) {
          media.currentTime = Math.max(0, Math.min(media.duration, media.currentTime + (e.key === 'ArrowRight' ? 5 : -5)));
        } else return;
        e.preventDefault();
      });
    })();
    """#, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    static func remove(_ script: WKUserScript, from controller: WKUserContentController) {
        controller.removeOwn(script)
    }
}

extension Tab {
    /// Takes what `Keepsake.collect` answered.
    func noteKeepsake(_ state: [String: Any]) {
        let typed = (state["typed"] as? Bool) ?? false
        // Its frames are asked too, when something was typed in one; until they answer (one may be busy) it stays as it was.
        if typed || typedFrames.isEmpty { hasTypedInput = typed } else { askTyped { _ in } }
        if let x = state["x"] as? Double, let y = state["y"] as? Double { scrolled = CGPoint(x: x, y: y) }
        innerScroll = state["inner"] as? String
    }

    /// Takes the page's session storage from WebKit, to be given back to the view that brings the page back.
    func keepSessionStorage(of web: WKWebView) {
        guard !isPrivate else { sessionBlob = nil; return }
        web.fetchData(of: .sessionStorage) { [weak self] data, _ in
            MainActor.assumeIsolated {
                // Not more than is sensible to hold in memory for a tab that is not shown.
                self?.sessionBlob = (data.map { $0.count < 20_000_000 } ?? false) ? data : nil
            }
        }
    }

    /// For a view about to bring the page back: its session storage, given to its first document.
    func armKeepsake(_ web: WKWebView) {
        if let blob = sessionBlob {
            web.restoreData(blob) { _ in }
            sessionBlob = nil
        }
        innerBack = innerScroll
    }

    /// The page has loaded: the scroll is put back.
    func finishKeepsake(_ web: WKWebView) {
        let main = scrollBack
        let inner = innerBack
        scrollBack = nil
        innerBack = nil
        guard main != nil || inner != nil else { return }
        let point: Any = main.map { [$0.x, $0.y] } ?? NSNull()
        web.callAsyncJavaScript(Keepsake.restore, arguments: ["main": point, "inner": inner ?? NSNull()], in: nil, in: .defaultClient) { _ in }
    }
}
