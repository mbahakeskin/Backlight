import AppKit
import Observation
import WebKit

// Tabs you aren't looking at, in two steps.
//
// Frozen: a tab leaves the screen and its web view leaves the window, and the
// page is suspended with WebKit's private page suspension (Freeze, below): no
// script, no layout, no timers, no CPU, nothing lost, back instantly. With it
// turned off (Settings › Tabs) WebKit only slows such a page down
// (inactiveSchedulingPolicy, measured: timers about once a second).
//
// Unloaded: after six hours off screen, or at once when macOS says memory is
// critically short, the page is let go and its memory with it. Its history is
// kept (WKWebView.interactionState), its scroll position is noted as it leaves
// the screen and restored, and a picture of it is shown while it loads again.
// A tab is never unloaded while it holds something typed and not sent, uses the
// camera or microphone, or plays sound.
//
// A site can be kept awake (the sun in the top bar): its tabs stay in the
// window, hidden, and are neither frozen nor unloaded. That is for mail and
// chat, which should keep notifying.
enum Sleep {
    /// How long a tab stays off screen before it is unloaded. Six hours, or
    /// `sleep.unloadHours` in the defaults; 0 means never.
    static var unloadAfter: TimeInterval? {
        let hours = UserDefaults.standard.object(forKey: "sleep.unloadHours") as? Double ?? 6
        return hours > 0 ? hours * 3600 : nil
    }

    static func keepsAwake(_ url: URL?) -> Bool { Awake.shared.contains(url) }

    /// How long a tab out of sight is left alone before it is frozen: 15 seconds unless Settings › Tabs says otherwise.
    /// Frozen at once, a page could not give back what it drew for the screen (about 40 MB of a page of Wikipedia, per
    /// tab: WebKit lets go of it some seconds after a page leaves the window, and a frozen page cannot); five pages
    /// out of sight held 404 MB that way against 281 MB, measured. It also keeps a page you flip back to ready.
    static var freezeAfter: TimeInterval { UserDefaults.standard.object(forKey: "sleep.freezeAfter") as? Double ?? 15 }

    /// Windows a page opened by script (window.open, target=_blank), to the
    /// page that opened them, and when. A sign-in in a window of its own
    /// (Google's, from Claude's) answers the page that opened it by script when
    /// it is done; frozen, that page missed the answer and went back to its
    /// sign-in screen. So a page is not frozen while a window it opened is
    /// young: a sign-in doesn't take longer than that, and a tab opened from a
    /// link and left there lets the page rest after it.
    static let scriptOpened = NSMapTable<Tab, Tab>.weakToWeakObjects()
    private static var scriptOpenedAt: [ObjectIdentifier: Date] = [:]
    private static let popupGrace: TimeInterval = 300

    static func noteScriptWindow(_ child: Tab, opener: Tab) {
        scriptOpened.setObject(opener, forKey: child)
        scriptOpenedAt[ObjectIdentifier(child)] = Date()
        // What is gone from the table is gone from here.
        let alive = Set((scriptOpened.keyEnumerator().allObjects as? [Tab] ?? []).map(ObjectIdentifier.init))
        scriptOpenedAt = scriptOpenedAt.filter { alive.contains($0.key) }
    }

    static func hasScriptWindow(_ tab: Tab) -> Bool {
        for case let child as Tab in scriptOpened.keyEnumerator().allObjects where scriptOpened.object(forKey: child) === tab {
            if Date().timeIntervalSince(scriptOpenedAt[ObjectIdentifier(child)] ?? .distantPast) < popupGrace { return true }
        }
        return false
    }

    // MARK: - watching the clock and the memory

    /// Which tab a script opened which from, by id, for an update to pass on (Handover).
    static func popups() -> [[String: String]] {
        (scriptOpened.keyEnumerator().allObjects as? [Tab] ?? []).compactMap { child in
            scriptOpened.object(forKey: child).map { ["child": child.id.uuidString, "opener": $0.id.uuidString] }
        }
    }

    static func take(popups: [[String: String]]) {
        let tabs = Dictionary(Windows.all.flatMap { $0.shell.allTabs }.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { a, _ in a })
        for pair in popups {
            if let child = tabs[pair["child"] ?? ""], let opener = tabs[pair["opener"] ?? ""] { noteScriptWindow(child, opener: opener) }
        }
    }

    private static var timer: Timer?
    private static var pressure: (any DispatchSourceMemoryPressure)?

    /// Started once, at launch.
    static func start() {
        let every: TimeInterval = min(300, (unloadAfter ?? 1200) / 4, (Archive.after ?? 1200) / 4)
        timer = Timer.kept(withTimeInterval: every, repeats: true) { _ in
            MainActor.assumeIsolated {
                archiveIdle()
                if let after = unloadAfter { unloadIdle(olderThan: after) }
                // Tabs left running because they were playing: frozen once they stop.
                for window in Windows.all {
                    for tab in window.shell.allTabs where tab !== window.shell.selected && !tab.isOnScreen {
                        freezeIfIdle(tab)
                    }
                }
            }
        }
        timer?.tolerance = every / 4
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { Trail.noteCounted("mac.memory_critical"); unloadIdle(olderThan: 60) }
        }
        source.resume()
        Hooks.keep(source)
        pressure = source
        // Nothing plays by itself when the Mac wakes: WebKit stops every page's media as the Mac goes to sleep and plays
        // again on waking whatever it stopped, so a video left playing in a tab out of sight sounded at the lock screen
        // as the lid opened (yab, SleepHush.swift). Paused here first, it waits where it was for its play button; paused
        // again on waking, for a pause that only reached the page after WebKit's own wake. A locked screen or a display
        // asleep with the Mac awake goes on playing, as music should.
        let center = NSWorkspace.shared.notificationCenter
        for (name, waking) in [(NSWorkspace.willSleepNotification, false), (NSWorkspace.didWakeNotification, true)] {
            center.watch(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { hush(waking: waking) }
            }
        }
    }

    /// Every page that is making sound, paused (see start).
    private static var hushed: [ObjectIdentifier] = []
    static func hush(waking: Bool) {
        let tabs = Windows.all.flatMap { $0.shell.allTabs }
        if !waking { hushed = tabs.filter { $0.isPlayingAudio }.map(ObjectIdentifier.init) }
        for tab in tabs where hushed.contains(ObjectIdentifier(tab)) && !tab.isFrozen {
            tab.webView?.pauseAllMediaPlayback(completionHandler: nil)
        }
        if waking { hushed = [] }
        Debug.log("sleep", waking ? "awake: media paused again" : "going to sleep: \(hushed.count) playing tab(s) paused")
    }

    /// Tabs unseen for longer than Archive.after go to the archive; pinned
    /// ones, private ones and ones holding something typed never do.
    static func archiveIdle() {
        guard let after = Archive.after else { return }
        let now = Date()
        for window in Windows.all {
            for tab in window.shell.tabs where tab !== window.shell.selected && !tab.pinned && !tab.isPrivate && tab.profile.isMain
                && !tab.hasTypedInput && !keepsAwake(tab.url) && !tab.isWorkedIn && now.timeIntervalSince(tab.lastSeen) > after {
                window.archive(tab)
            }
        }
    }

    /// Every tab in every window off screen for longer than `age`, oldest first.
    static func unloadIdle(olderThan age: TimeInterval) {
        let now = Date()
        let tabs = Windows.all.flatMap { window in
            window.shell.allTabs.filter { $0 !== window.shell.selected }
        }
        .filter { $0.webView != nil && now.timeIntervalSince($0.lastSeen) > age }
        .sorted { $0.lastSeen < $1.lastSeen }
        for tab in tabs { unloadIfSafe(tab) }
    }

    /// Unloads a tab unless it holds something that can't be brought back.
    static func unloadIfSafe(_ tab: Tab) {
        guard let web = tab.webView, !tab.hasTypedInput, !keepsAwake(tab.url), !tab.isWorkedIn else { return }
        // A frozen page plays nothing and uses no camera (those are never
        // frozen), and asking it would throw.
        if tab.isFrozen { return tab.unload() }
        guard web.cameraCaptureState == .none, web.microphoneCaptureState == .none else { return }
        // A page that doesn't answer in a second is frozen, so not playing.
        var answered = false
        let finish: (Bool) -> Void = { playing in
            guard !answered else { return }
            answered = true
            guard !playing else { return }
            // Asked now: an agent may have typed in it since it left the screen.
            tab.askTyped { typed in
                if !typed, tab.webView === web, !tab.isOnScreen { tab.unload() }
            }
        }
        web.requestMediaPlaybackState { state in
            MainActor.assumeIsolated { finish(state == .playing) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { finish(false) }
    }

    /// Freezes a tab that is off screen, unless it is kept awake, has media
    /// (playing or paused), or uses the camera or microphone. A page that
    /// doesn't say whether it is playing is left running rather than risk
    /// stopping it mid-song. A paused video is left too: frozen and woken,
    /// YouTube's couldn't play again (its video had nothing loaded any more)
    /// until the page was reloaded.
    static func freezeIfIdle(_ tab: Tab) {
        // Never mid-load: the page would still report its loads, frozen.
        guard Freeze.enabled, let web = tab.webView, !tab.isFrozen, !tab.isOnScreen, !web.isLoading, !keepsAwake(tab.url), !PiP.holds(tab), !tab.isWorkedIn, !hasScriptWindow(tab),
              web.cameraCaptureState == .none, web.microphoneCaptureState == .none
        else { return }
        // Not yet: asked again when the time is up (it counts from when the tab left the screen).
        let wait = freezeAfter - Date().timeIntervalSince(tab.lastSeen)
        if wait > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait + 0.5) { [weak tab] in
                if let tab { freezeIfIdle(tab) }
            }
            return
        }
        var answered = false
        web.requestMediaPlaybackState { state in
            MainActor.assumeIsolated {
                guard !answered else { return }
                answered = true
                guard state == .none else { return }
                // What is typed is asked first: a frozen page can't say it when it is to be unloaded.
                tab.askTyped { _ in
                    if tab.webView === web, !tab.isFrozen, !tab.isOnScreen, !web.isLoading, !tab.isWorkedIn { Freeze.freeze(tab) }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { answered = true }
    }

    // MARK: - leaving the screen

    /// Put in every page at its start, in a script world of the browser's own
    /// that the page can neither see nor change: remembers the fields the
    /// person (not the page's own script) has typed into, forgotten again
    /// when the form is sent.
    static let typingWatch = WKUserScript(source: """
    (() => {
      const touched = new Set();
      let told = window === top;
      // The field itself, also one inside a web component (from outside, the event is the component's).
      const note = e => {
        if (!e.isTrusted || !e.target) return;
        touched.add(e.composedPath()[0] || e.target);
        // A frame says once that something was typed in it: it is asked too, then (Tab.askTyped).
        if (!told) { told = true; try { webkit.messageHandlers.\(typedHandler).postMessage(1); } catch (err) {} }
      };
      addEventListener('input', note, true);
      addEventListener('change', note, true);
      addEventListener('submit', () => touched.clear(), true);
      globalThis.typedAndNotSent = () => {
        for (const el of touched) {
          if (!el.isConnected) continue;
          if (el.isContentEditable) { if (el.innerText.trim() !== '') return true; continue; }
          if (el.type === 'checkbox' || el.type === 'radio') { if (el.checked !== el.defaultChecked) return true; continue; }
          if (el.tagName === 'SELECT') { if ([...el.options].some(o => o.selected !== o.defaultSelected)) return true; continue; }
          if ('value' in el) { if (el.value !== el.defaultValue && String(el.value ?? '').trim() !== '') return true; continue; }
          // A component that keeps what is in it to itself: something was typed there, and what became of it can't be seen.
          if (el.localName && el.localName.includes('-')) return true;
        }
        return false;
      };
    })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)

    static let typedHandler = "backlightTyped"

    final class TypedFrames: NSObject, WKScriptMessageHandler {
        static let shared = TypedFrames()

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let tab = message.webView?.navigationDelegate as? Tab, !message.frameInfo.isMainFrame else { return }
            tab.typedFrames.append(message.frameInfo)
        }
    }

    /// Where the page is scrolled to, and whether it holds anything typed and not sent.
}

/// WebKit's own page suspension. WKWebView has it only as private methods,
/// `_suspendPage:` and `_resumePage:`, each answering with whether it worked;
/// they are used only when this WebKit has them. If a page doesn't come back
/// from it, it is loaded again rather than left blank.
///
/// A suspended web view throws on nearly everything done to it — load,
/// reload, stop, go back, zoom, run script, take a picture, ask about media
/// (measured, macOS 27: "The WKWebView is suspended") — and an uncaught
/// exception ends the app. So a frozen tab is woken before anything here
/// touches it, extensions are not given its web view, and WebKit's own
/// extension code, which runs scripts in any tab it holds (Bitwarden's
/// sign-out ran one in every tab and brought Backlight down), goes through a
/// guard that wakes the page first (`guardScripts`, verified against the
/// exact call that crashed).
enum Freeze {
    private static let suspend = NSSelectorFromString("_suspendPage:")
    private static let resume = NSSelectorFromString("_resumePage:")

    static let available = WKWebView.instancesRespond(to: suspend) && WKWebView.instancesRespond(to: resume)

    /// On unless turned off in Settings › Tabs.
    static var enabled: Bool { available && (UserDefaults.standard.object(forKey: "sleep.freeze") as? Bool ?? true) }

    /// Wraps the methods that reach into a page and throw on a frozen one,
    /// so the page is woken first instead. They are the ones WebKit's
    /// extension code calls on a tab (scripting.executeScript runs through
    /// the private `_evaluateJavaScript:…withUserGesture:` and
    /// `_callAsyncJavaScript:…withUserGesture:`, tabs.captureVisibleTab
    /// through `takeSnapshotWithConfiguration:`), which can land after the
    /// tab was frozen: WebKit asks for the tab's frames first and runs the
    /// script when they arrive. The public and private variants of the
    /// script methods are wrapped as well. Installed once at launch; a
    /// method this WebKit lacks is skipped. A tab woken this way is frozen
    /// again by Sleep's next round.
    static func guardScripts() {
        typealias Two = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void
        typealias Four = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?, AnyObject?) -> Void
        typealias Five = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?, AnyObject?, AnyObject?) -> Void
        typealias FourFlag = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, AnyObject?, AnyObject?, Bool, AnyObject?) -> Void

        func method(_ name: String) -> (Method, Selector)? {
            let selector = NSSelectorFromString(name)
            return class_getInstanceMethod(WKWebView.self, selector).map { ($0, selector) }
        }
        func fail(_ completion: AnyObject?) {
            guard let completion else { return }
            typealias Completion = @convention(block) (AnyObject?, NSError?) -> Void
            let error = NSError(domain: "Backlight", code: 2, userInfo: [NSLocalizedDescriptionKey: "The page was unloaded while suspended."])
            unsafeBitCast(completion, to: Completion.self)(nil, error)
        }
        for name in ["evaluateJavaScript:completionHandler:", "_evaluateJavaScriptWithoutUserGesture:completionHandler:",
                     "takeSnapshotWithConfiguration:completionHandler:"] {
            guard let (found, selector) = method(name) else { continue }
            let original = unsafeBitCast(method_getImplementation(found), to: Two.self)
            let wrapper: @convention(block) (AnyObject, AnyObject?, AnyObject?) -> Void = { view, a, b in
                guard wake(view, for: name) else { return fail(b) }
                run(view, name, completion: b) { original(view, selector, a, b) }
            }
            Hooks.replace(found, with: wrapper)
        }
        for name in ["evaluateJavaScript:inFrame:inContentWorld:completionHandler:", "_evaluateJavaScript:inFrame:inContentWorld:completionHandler:"] {
            guard let (found, selector) = method(name) else { continue }
            let original = unsafeBitCast(method_getImplementation(found), to: Four.self)
            let wrapper: @convention(block) (AnyObject, AnyObject?, AnyObject?, AnyObject?, AnyObject?) -> Void = { view, a, b, c, d in
                guard wake(view, for: name) else { return fail(d) }
                run(view, name, completion: d) { original(view, selector, a, b, c, d) }
            }
            Hooks.replace(found, with: wrapper)
        }
        for name in ["callAsyncJavaScript:arguments:inFrame:inContentWorld:completionHandler:",
                     "_callAsyncJavaScript:arguments:inFrame:inContentWorld:completionHandler:",
                     "_evaluateJavaScript:withSourceURL:inFrame:inContentWorld:completionHandler:"] {
            guard let (found, selector) = method(name) else { continue }
            let original = unsafeBitCast(method_getImplementation(found), to: Five.self)
            let wrapper: @convention(block) (AnyObject, AnyObject?, AnyObject?, AnyObject?, AnyObject?, AnyObject?) -> Void = { view, a, b, c, d, e in
                guard wake(view, for: name) else { return fail(e) }
                run(view, name, completion: e) { original(view, selector, a, b, c, d, e) }
            }
            Hooks.replace(found, with: wrapper)
        }
        for name in ["_evaluateJavaScript:withSourceURL:inFrame:inContentWorld:withUserGesture:completionHandler:",
                     "_callAsyncJavaScript:arguments:inFrame:inContentWorld:withUserGesture:completionHandler:"] {
            guard let (found, selector) = method(name) else { continue }
            let original = unsafeBitCast(method_getImplementation(found), to: FourFlag.self)
            let wrapper: @convention(block) (AnyObject, AnyObject?, AnyObject?, AnyObject?, AnyObject?, Bool, AnyObject?) -> Void = { view, a, b, c, d, flag, e in
                guard wake(view, for: name) else { return fail(e) }
                run(view, name, completion: e) { original(view, selector, a, b, c, d, flag, e) }
            }
            Hooks.replace(found, with: wrapper)
        }
    }

    /// The method itself, the page woken first. Should WebKit throw all the same, because the page is suspended (a view
    /// woken but still held suspended, or one no tab owns any more: the crash on quitting reported with 1.0.0 had a
    /// script sent to such a view as the window closed), the page is resumed and the method tried once more; thrown
    /// again, it is answered with an error instead of the exception ending Backlight.
    nonisolated private static func run(_ view: AnyObject, _ name: String, completion: AnyObject?, _ call: () -> Void) {
        guard let thrown = BLCatch(call) else { return }
        let reason = thrown.reason ?? thrown.name.rawValue
        nonisolated(unsafe) let view = view
        let again: Bool = MainActor.assumeIsolated {
            Debug.log("sleep", "\(name) threw: \(reason)")
            Trail.note("exception.caught", ["call": name, "reason": Trail.scrub(reason)])
            guard reason.contains("suspended"), let web = view as? WKWebView, !dropped.contains(web), web.responds(to: resume) else { return false }
            let done: @convention(block) (Bool) -> Void = { _ in }
            web.perform(resume, with: done)
            for window in Windows.all { for tab in window.shell.allTabs where tab.webView === web { tab.isFrozen = false } }
            return true
        }
        if again, BLCatch(call) == nil { Trail.note("exception.recovered"); return }
        failed(completion)
    }

    nonisolated private static func failed(_ completion: AnyObject?) {
        guard let completion else { return }
        typealias Completion = @convention(block) (AnyObject?, NSError?) -> Void
        let error = NSError(domain: "Backlight", code: 2, userInfo: [NSLocalizedDescriptionKey: "The page was unloaded while suspended."])
        unsafeBitCast(completion, to: Completion.self)(nil, error)
    }

    /// Views let go while still suspended (Tab.lostWhileFrozen). They go on
    /// throwing, closed or not, so whoever still holds one must leave it be.
    @MainActor private static let dropped = NSHashTable<WKWebView>.weakObjects()

    @MainActor static func drop(_ web: WKWebView) { dropped.add(web) }

    /// Wakes whichever tab this frozen view belongs to, before anything that
    /// throws on a frozen one (the scripts above, a download started or gone
    /// on with). False when the view was dropped while suspended.
    static func wake(_ view: AnyObject, for reason: String) -> Bool {
        guard let web = view as? WKWebView else { return true }
        return MainActor.assumeIsolated {
            if dropped.contains(web) { Trail.note("script.dropped_view", ["call": reason]); return false }
            for window in Windows.all {
                for tab in window.shell.allTabs where tab.isFrozen && tab.webView === web {
                    Debug.log("sleep", "waking \(tab.name) for \(reason)")
                    thaw(tab)
                    if tab.webView !== web { return false }
                }
            }
            return true
        }
    }

    static func freeze(_ tab: Tab) {
        guard enabled, let web = tab.webView, !tab.isFrozen else { return }
        Debug.log("sleep", "freezing \(tab.name)")
        Trail.note("tab.freeze")
        tab.isFrozen = true
        let done: @convention(block) (Bool) -> Void = { [weak tab] worked in
            MainActor.assumeIsolated { if !worked { Trail.note("tab.freeze_refused"); tab?.isFrozen = false } }
        }
        web.perform(suspend, with: done)
    }

    /// Called as the tab comes back on screen, and before anything is done
    /// to a frozen tab's web view. The view can be used as soon as this
    /// returns (measured), if the tab still has one: a view whose process
    /// ended meanwhile is let go.
    static func thaw(_ tab: Tab) {
        guard tab.isFrozen, let web = tab.webView else { return }
        Debug.log("sleep", "waking \(tab.name)")
        Trail.note("tab.thaw")
        tab.isFrozen = false
        var answered = false
        // WebKit says no at once when the page has no process any more; the
        // view then stays suspended and reloading it throws (Tab.lostWhileFrozen).
        let done: @convention(block) (Bool) -> Void = { worked in
            MainActor.assumeIsolated {
                guard !answered else { return }
                answered = true
                if !worked { Trail.note("tab.thaw_refused") }
                if !worked, tab.webView === web { tab.lostWhileFrozen() }
                // A page that couldn't be reached, frozen before its next try: tried now (NetRetry).
                else if worked, tab.webView === web {
                    tab.applyMute()
                    if !tab.isFrozen, web.customUserAgent != tab.userAgent { web.customUserAgent = tab.userAgent }
                    if tab.duskStale { Dusk.shared.reapply(tab) }
                    if tab.retrying != nil { NetRetry.again(tab) }
                }
            }
        }
        web.perform(resume, with: done)
        // No answer yet: the process is there but slow, and the view is no
        // longer suspended, so it can be loaded again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard !answered else { return }
            // Loading it again would lose what was typed: left to come back by itself, or be reloaded by hand.
            guard !tab.hasTypedInput else { return Trail.note("tab.thaw_slow_typed") }
            answered = true
            if tab.webView === web, web.url != nil { web.reload() }
        }
    }
}

/// Sites whose tabs never sleep, kept in the defaults.
@Observable
final class Awake {
    static let shared = Awake()
    private(set) var sites: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "sleep.awake") ?? [])

    func contains(_ url: URL?) -> Bool {
        guard let host = url?.host() else { return false }
        return sites.contains(Awake.site(host))
    }

    func set(_ url: URL?, _ on: Bool) {
        guard let host = url?.host() else { return }
        if on { sites.insert(Awake.site(host)) } else { sites.remove(Awake.site(host)) }
        UserDefaults.standard.set(sites.sorted(), forKey: "sleep.awake")
    }

    func remove(site: String) {
        sites.remove(site)
        UserDefaults.standard.set(sites.sorted(), forKey: "sleep.awake")
    }

    private static func site(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

extension Tab {
    /// In its window and not hidden.
    var isOnScreen: Bool { webView?.window != nil && webView?.isHidden == false }

    /// The agent works in it (see Agent.swift):
    /// its page stays in the window behind the one shown, and is neither
    /// frozen, unloaded nor archived meanwhile.
    var isWorkedIn: Bool {
        AgentAccess.shared.holds(self)
    }

    /// The tab is going off screen: note what it was holding, where it was
    /// scrolled to and what it looked like, while the page can still answer.
    /// `done` runs once the picture is taken (or couldn't be), because WebKit
    /// can only take it while the page is still in the window.
    func leavingScreen(done: @escaping () -> Void) {
        lastSeen = Date()
        guard let web = webView else { return done() }
        web.evaluateJavaScript(Keepsake.collect, in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, case .success(let value) = result, let state = value as? [String: Any] else { return }
                self.noteKeepsake(state)
            }
        }
        keepSessionStorage(of: web)
        // Kept as a small JPEG: a full-size bitmap per tab would cost more
        // than unloading saves.
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        config.snapshotWidth = NSNumber(value: min(Double(web.bounds.width), 1440))
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            done()
        }
        snapshotToken &+= 1
        let token = snapshotToken
        web.takeSnapshot(with: config) { [weak self] image, _ in
            MainActor.assumeIsolated { finish() }
            guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            Task.detached(priority: .utility) {
                let data = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.6])
                await MainActor.run { if let self, self.snapshotToken == token { self.snapshot = data } }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { finish() }
    }

    /// Whether the page holds something typed and not sent, asked of the page and of the frames in it that said something
    /// was typed; kept in `hasTypedInput`. What was known already when it can't be asked (frozen) or doesn't answer.
    func askTyped(_ done: @escaping (Bool) -> Void) {
        guard let web = webView, !isFrozen else { return done(hasTypedInput) }
        let frames: [WKFrameInfo?] = [nil] + typedFrames
        var left = frames.count, silent = typedFrames.count, typed = false, over = false
        for frame in frames {
            web.evaluateJavaScript("typeof typedAndNotSent === 'function' && typedAndNotSent()", in: frame, in: .defaultClient) { [weak self] result in
                MainActor.assumeIsolated {
                    guard !over else { return }
                    if case .success(let value) = result, value as? Bool == true { typed = true }
                    if frame != nil { silent -= 1 }
                    left -= 1
                    guard left == 0 || typed else { return }
                    over = true
                    self?.hasTypedInput = typed
                    done(typed)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard !over else { return }
            over = true
            // A frame that said something was typed in it and is too busy to say whether it still is: taken to be.
            done(self?.hasTypedInput ?? false || silent > 0)
        }
    }

    func askTyped() async -> Bool {
        await withCheckedContinuation { continuation in askTyped { continuation.resume(returning: $0) } }
    }
}
