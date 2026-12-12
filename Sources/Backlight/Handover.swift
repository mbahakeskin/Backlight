import AppKit
import WebKit

// An update without a restart. The new version's core is loaded into the running program beside this one, and this
// one passes it everything that is up: the windows themselves, the pages (their web views go on running: nothing is
// loaded again), the downloads, the extensions. Then it stops: its observers, timers, monitors and replaced methods
// undone (Hooks), its listeners closed, nothing of it written to disk again. Its code stays in memory, unused, until
// Backlight next quits (Swift can't be taken out of a process).
//
// What passes between the two is read by another build's code, so it is only values as they can be written down,
// AppKit's and WebKit's objects, and the shell's (Sources/Kit), never one of a core's own types. Info.plist says
// which form of it a core takes (`BacklightHandover`); a new version that says another is put in by restarting.
/// The app's Info.plist as it was when this core was loaded. `Bundle.main` keeps the one the program started with,
/// and an update that goes in without a restart puts another in its place.
nonisolated enum Running {
    nonisolated(unsafe) static let info: [String: Any] = NSDictionary(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        ?? Bundle.main.infoDictionary ?? [:]
    static var version: String { info["CFBundleShortVersionString"] as? String ?? "0" }
    static var build: String { info["CFBundleVersion"] as? String ?? "" }
}

enum Handover {
    static let format = 1

    /// What the core before passed on, while it is being taken up.
    static private(set) var carried: NSDictionary?

    private typealias Start = @convention(c) (NSMutableDictionary?) -> Void

    /// Why the app can't be passed on just now, or nil: something is under way that only this core can finish. Most
    /// of what is up is passed on as it is (BrowserWindow.carried); what is left here lasts moments, but for Backlight's
    /// own questions, which stop the program on the line that asks them.
    static var busy: String? {
        if NSApp.modalWindow != nil { return "a dialog is up" }
        if RunLoop.current.currentMode == .eventTracking { return "a menu or a drag is under way" }
        if PageFullScreen.moving { return "full screen is changing" }
        // In Backlight only: a press elsewhere is let go elsewhere, and nothing here would hear of it.
        if NSApp.isActive, NSEvent.pressedMouseButtons != 0 { return "the mouse is down" }
        if let key = NSApp.keyWindow, key.isVisible, !passable(key) { return "another of Backlight's windows is in use" }
        for window in Windows.all { if let why = window.busy { return why } }
        // Asked last: the others' calls are held while an agent's end is all that is waited for (Updater).
        if AgentAccess.shared.working { return agentAtWork }
        return nil
    }

    static let agentAtWork = "an agent is at work"

    /// A window that may have the keyboard at a handover: Backlight's, a page's full screen, a popover (put up again),
    /// a page's question, the Web Inspector.
    private static func passable(_ window: NSWindow) -> Bool {
        if window is BLWindow || window is BLAnchorWindow { return true }
        if window.identifier == Dialogs.pageSheet { return true }
        let name = window.className
        return name == "WebCoreFullScreenWindow" || name.contains("Popover") || name.contains("Inspector")
    }

    /// Passes the app to the core at `library`. False, with everything left as it was, if it can't be loaded or
    /// something is under way; true, and this core is done, otherwise.
    static func hand(to library: URL) -> Bool {
        if let why = busy {
            Debug.log("update", "handover waits: \(why)")
            return false
        }
        let began = CACurrentMediaTime()
        guard let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL), let symbol = dlsym(handle, "backlight_core_start") else {
            Debug.log("update", "the new core can't be loaded: \(dlerror().map { String(cString: $0) } ?? "no way in")")
            return false
        }
        let start = unsafeBitCast(symbol, to: Start.self)
        Trail.note("update.handing")
        let loaded = CACurrentMediaTime()
        // Nothing of the screen is drawn between the one letting go and the next taking up.
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let carried = leave()
        carried["began"] = began
        carried["loaded"] = loaded
        start(carried)
        CATransaction.commit()
        NSAnimationContext.endGrouping()
        return true
    }

    private static func leave() -> NSMutableDictionary {
        // Written down first: should anything go wrong from here, the next launch has it all.
        Session.save()
        Session.waitForWriting()
        for profile in Profiles.shared.list { profile.history.flushAll() }
        let carried = NSMutableDictionary()
        carried["format"] = format
        carried["privateStore"] = Web.privateStore
        carried["agent"] = AgentAccess.shared.carried()
        carried["translating"] = Translate.retire()
        carried["fullScreen"] = PageFullScreen.carried()
        InspectorWatch.liftAll()
        carried["agentNumbers"] = AgentTools.carriedNumbers()
        carried["extensions"] = Extensions.shared.carried()
        carried["downloads"] = Downloads.shared.carried()
        carried["closed"] = Closed.tabs.map { ["url": $0.url.absoluteString, "title": $0.title] }
        carried["popups"] = Sleep.popups()
        let front = Windows.front
        carried["front"] = front?.window
        // Back to front, the order they are taken up in.
        carried["windows"] = Windows.all.map { window -> NSMutableDictionary in
            let state = window.carried()
            state["was"] = window
            return state
        }
        Retired.now = true
        for window in Windows.all { window.release() }
        AgentBackstage.retire()
        Calls.retire()
        SessionCookies.retire()
        HotKey.retire()
        Debug.Receiver.shared.stop()
        // This core's own windows (panels, covers): off the screen.
        let module = String(reflecting: Handover.self).prefix { $0 != "." }
        for window in NSApp.windows where NSStringFromClass(type(of: window)).contains(module) { window.orderOut(nil) }
        Hooks.retire()
        BacklightGround.forget()
        Favicons.forget()
        Windows.all = []
        NSApp.delegate = nil
        return carried
    }

    /// The other side: this core, just loaded, taking up what the one before passed it.
    static func take(_ carried: NSMutableDictionary) {
        Handover.carried = carried
        defer { Handover.carried = nil }
        let delegate = AppDelegate()
        Main.delegate = delegate
        NSApp.delegate = delegate
        Appearance.apply()
        Web.privateStore = carried["privateStore"] as? WKWebsiteDataStore
        Trail.resume()
        Debug.start()
        LocationAccess.start()
        WebNotifications.start()
        Freeze.guardScripts()
        Sleep.start()
        Garbage.start()
        Trim.start()
        MemoryCeiling.start()
        Watchdog.start()
        HotKey.apply()
        DiskUse.start()
        AgentTools.takeNumbers(carried["agentNumbers"] as? NSDictionary ?? [:])
        AgentAccess.shared.takeOver(carried["agent"] as? NSDictionary ?? [:])
        Permissions.shared.takeAnswers()
        if AgentAccess.enabled { Task { await AgentConnect.syncSkills() } }
        NSApp.mainMenu = Menus.build()
        Extensions.shared.takeOver()
        SessionCookies.takeOver()
        Session.takenOver()
        Downloads.shared.take(carried["downloads"] as? [NSDictionary] ?? [])
        Closed.tabs = (carried["closed"] as? [[String: String]] ?? []).compactMap { item in
            URL(string: item["url"] ?? "").map { ($0, item["title"] ?? "") }
        }
        delegate.takenOver()
        if let full = carried["fullScreen"] as? NSDictionary { PageFullScreen.take(full) }
        for state in carried["windows"] as? [NSDictionary] ?? [] {
            let window = BrowserWindow(adopting: state)
            Windows.all.append(window)
            if let old = state["was"] as? any WKWebExtensionWindow { Extensions.shared.controller.didCloseWindow(old) }
        }
        Sleep.take(popups: carried["popups"] as? [[String: String]] ?? [])
        if let front = (carried["front"] as? NSWindow)?.windowController as? BrowserWindow {
            Windows.becameKey(front)
            Extensions.shared.controller.didFocusWindow(front)
        }
        Translate.resume(carried["translating"] as? [String] ?? [])
        Session.touch()
        Updater.shared.start()
        Updater.shared.announceIfUpdated()
        let now = CACurrentMediaTime()
        let loading = ((carried["loaded"] as? Double ?? now) - (carried["began"] as? Double ?? now)) * 1000
        let passing = (now - (carried["loaded"] as? Double ?? now)) * 1000
        Debug.log("update", "taken over: \(Windows.all.count) window(s), \(Windows.all.flatMap { $0.shell.allTabs }.count) tab(s); loading \(Int(loading)) ms, passing on \(Int(passing)) ms")
        Trail.noteCounted("update.taken", ["ms": Int(passing)])
    }
}
