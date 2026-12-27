import AppKit
@_exported import BacklightKit

/// The core's way in, called by the shell at launch with nothing, and by the core before this one with what it hands
/// over (Handover.swift).
@_cdecl("backlight_core_start")
public func backlightCoreStart(_ carried: NSMutableDictionary?) {
    MainActor.assumeIsolated {
        _ = Running.info
        if let carried { Handover.take(carried) } else { Main.main() }
    }
}

enum Main {
    /// NSApplication only holds its delegate weakly.
    static var delegate: AppDelegate?

    static func main() {
        // Asked what it is, from a shell: told, and nothing else started (it would be a second browser).
        if let first = CommandLine.arguments.dropFirst().first, ["--help", "-h", "--version", "-v"].contains(first) {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            if first == "--version" || first == "-v" { print("Backlight \(version)"); exit(0) }
            print(AgentBridge.usage(version))
            exit(0)
        }
        // Started by the agent, to talk to the browser that is running (AgentBridge).
        if CommandLine.arguments.contains("--mcp") { AgentBridge.run() }
        // The same tools from a shell (AgentBridge.runCall).
        if CommandLine.arguments.contains("--call") { AgentBridge.runCall(CommandLine.arguments) }
        // What the app had under its old name (Legacy.swift), before anything reads the new place.
        Legacy.bringAlong()
        // AppKit's guessing at password fields: each time one of Backlight's own fields takes the keyboard (the address
        // field, ⌘L), it walks the key-view chain, which inside a hosting view is SwiftUI's whole focus graph (170 samples
        // over 8 focuses with 300 tabs in Search, 0 without; after Search fe22040). Backlight keeps no passwords in its
        // own fields, and pages' fields are WebKit's, not AppKit's. Registered before AppKit first reads it.
        // Text replacement in pages follows the Mac's setting ("omw" → "On my way!"); smart quotes and dashes start off,
        // wrong in every code field. Registered, never written: a choice in Edit › Substitutions wins (WebKit writes it).
        UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicsEnabled": false,
                                                  "WebAutomaticTextReplacementEnabled": NSSpellChecker.isAutomaticTextReplacementEnabled,
                                                  "WebAutomaticQuoteSubstitutionEnabled": false,
                                                  "WebAutomaticDashSubstitutionEnabled": false])
        let app = NSApplication.shared
        let delegate = AppDelegate()
        Main.delegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Appearance.apply()
        // Writing to a helper that has already ended (a native messaging one
        // macOS killed at launch, say) would otherwise kill the whole app
        // with SIGPIPE, leaving no crash report; it is an error to handle
        // instead (see NativeConnection.send).
        signal(SIGPIPE, SIG_IGN)
        // The layout with no top bar is where a new install starts; someone who has used Backlight
        // keeps what they have (the setting is written once, so it is never taken from them later).
        if UserDefaults.standard.object(forKey: "layout.sidebarOnly") == nil {
            let used = ["session.json", "history.json", "bookmarks.json"].contains { FileManager.default.fileExists(atPath: Store.folder.appendingPathComponent($0).path) }
            UserDefaults.standard.set(!used, forKey: "layout.sidebarOnly")
        }
        Headless.start()
        CommandLink.ensure()
        Debug.start()
        Trail.start()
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
        Profiles.shared.removePendingStores()
        AgentAccess.migrateSettings()
        AgentAccess.shared.start()
        // The agents that have Backlight get its skill too, those that were added before it existed among them.
        if AgentAccess.enabled { Task { await AgentConnect.syncSkills() } }
        Updater.shared.start()
        NSApp.mainMenu = Menus.build()
        // Pages open once the extensions are in (see Extensions.start) and the session cookies are back
        // (SessionCookies), both under way at once.
        var left = 2
        let both = { [weak self] in
            left -= 1
            if left == 0 { self?.extensionsLoaded() }
        }
        SessionCookies.restore(then: both)
        Extensions.shared.start(loaded: both)
    }

    private var ready = false
    private var waiting: [URL] = []

    /// Launched already, by the core before this one (Handover).
    func takenOver() { ready = true }

    private func extensionsLoaded() {
        ready = true
        if !Session.restored { Session.restore() }
        if Windows.all.isEmpty, waiting.isEmpty { Windows.open() }
        if !waiting.isEmpty { open(waiting) }
        waiting = []
        Trail.noteCounted("launch.ready", ["extensions": Extensions.shared.contexts.count])
        if Headless.on { return Headless.hideWindows() }
        CrashReport.askIfCrashed()
        NSApp.activate()
        Updater.shared.announceIfUpdated()
    }

    /// Back from the App Store with uBlock Origin Lite, perhaps.
    func applicationDidBecomeActive(_ notification: Notification) {
        if ready { Updater.shared.lookIfDue() }
        guard ready, UserDefaults.standard.object(forKey: Extensions.blockerWanted) as? Bool == true,
              !Extensions.shared.hasBlocker else { return }
        Task { await Extensions.shared.addBlocker(asking: false) }
    }

    /// Backlight › Quit: at once from the menu, held from the keyboard (QuitHold).
    @objc func quit(_ sender: Any?) {
        if !QuitHold.takes(NSApp.currentEvent) { NSApp.terminate(sender) }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Downloads going: asked first, as Safari and Chrome do (they pause and go on at the next launch where the
        // site allows it, but a site that doesn't starts them again). Not for an update, a restart or a log out.
        let running = Downloads.shared.items.filter { $0.state == .running }.count
        if running > 0, !Updater.quittingToInstall, !Self.systemQuitting, !askedAboutDownloads {
            let alert = NSAlert()
            alert.messageText = running == 1 ? "A download is still going. Quit anyway?" : "\(running) downloads are still going. Quit anyway?"
            alert.informativeText = running == 1
                ? "It pauses and goes on when Backlight opens again, where the site lets it; otherwise it starts again."
                : "They pause and go on when Backlight opens again, where the site lets them; otherwise they start again."
            let cancel = alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit")
            cancel.keyEquivalent = "\r"
            NSApp.activate()
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
            askedAboutDownloads = true
        }
        Trail.noteCounted("quit.asked")
        // A restart or a log out is not held up, and nobody is there to answer for a browser an agent woke.
        guard !Self.systemQuitting, !Headless.on else { saveAndQuit(); return .terminateLater }
        // Answered before this returns, AppKit is told by what it returns: it takes no reply to a question not yet put off.
        var putOff = false, stays = false
        Leaving.quit { [weak self] leave in
            if leave { self?.saveAndQuit(); return }
            self?.askedAboutDownloads = false
            // The new version is waiting for this one to go: it goes in whenever that is.
            if Updater.quittingToInstall {
                Updater.quittingToInstall = false
                Windows.front?.say("The update goes in when you quit")
            }
            stays = true
            if putOff { NSApp.reply(toApplicationShouldTerminate: false) }
        }
        putOff = true
        return stays ? .terminateCancel : .terminateLater
    }

    private func saveAndQuit() {
        // What is downloading is paused first, so it can go on next time.
        Downloads.shared.pauseForQuit {
            Session.saveBeforeQuitting {
                SessionCookies.save {
                    Trail.note("quit.saved")
                    Debug.flush()
                    Session.quitting = true
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
        }
    }

    private var askedAboutDownloads = false

    /// macOS restarting, shutting down or logging out (the quit's reason in its Apple event).
    private static var systemQuitting: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              let reason = event.attributeDescriptor(forKeyword: kAEQuitReason)?.enumCodeValue else { return false }
        return [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart, kAEShutDown].contains(reason)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if Headless.on { Headless.reveal(); return true }
        if ready, !hasVisibleWindows { Windows.open() }
        return true
    }

    /// Links from other apps, and files dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        // A link that launched the app waits for the extensions.
        guard ready else { return waiting += urls }
        open(urls)
    }

    private func open(_ urls: [URL]) {
        Headless.reveal()
        if !Session.restored { Session.restore() }
        // A link from another app in a small window of its own (Settings › Tabs), the browser's window left where it is.
        if Little.on, urls.allSatisfy({ ["http", "https"].contains($0.scheme?.lowercased() ?? "") }) {
            urls.forEach(Little.open)
            return
        }
        // A window on the desktop shown first; else the front one, wherever it is, and the person is taken there.
        let here = NSApp.orderedWindows.lazy.compactMap { $0.windowController as? BrowserWindow }.first { $0.window?.isOnActiveSpace == true }
        let window = here ?? Windows.front ?? Windows.open(empty: true)
        for url in urls { window.open(url, select: true) }
        window.bringToFront()
    }

    // MARK: - menu actions that need no window

    @objc func newWindow(_ sender: Any?) { Windows.open() }
    @objc func newTab(_ sender: Any?) { Windows.open() }
    @objc func newPrivateTab(_ sender: Any?) { Windows.open(privately: true) }

    /// A panel over the front window, as Settings is: who made it and where it lives.
    @objc func showAbout(_ sender: Any?) {
        let window = Windows.front ?? Windows.open(empty: true)
        if window.shell.panel != .about { window.showPanel(.about) }
    }

    @objc func showSettings(_ sender: Any?) { SettingsWindow.show() }
    @objc func showShortcuts(_ sender: Any?) { ShortcutsWindow.show() }
    @objc func showImport(_ sender: Any?) { SettingsWindow.show("import") }
    @objc func checkForUpdates(_ sender: Any?) {
        if Updater.shared.found != nil { return Updater.shared.offerFound() }
        Task { await Updater.shared.check(manually: true) }
    }
    @objc func showDebugLog(_ sender: Any?) { DebugWindow.show() }

    @objc func reopenTab(_ sender: Any?) {
        guard let last = Closed.tabs.popLast() else { return NSSound.beep() }
        open(last.url)
    }

    /// File › Reopen Closed Window: the last window closed, with its tabs (Session.closedFile).
    @objc func reopenWindow(_ sender: Any?) {
        if !Session.reopenClosedWindow() { NSSound.beep() }
    }

    /// A bookmark or a recently closed tab from the menu bar.
    @objc func openMenuPage(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { open(url) }
    }

    private func open(_ url: URL) {
        let window = Windows.front ?? Windows.open(empty: true)
        window.open(url, select: true)
        window.window?.makeKeyAndOrderFront(nil)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(reopenTab(_:)) { return !Closed.tabs.isEmpty }
        if item.action == #selector(reopenWindow(_:)) { return Session.hasClosedWindow }
        if item.action == #selector(checkForUpdates(_:)) {
            item.title = Updater.shared.found.map { "Update to \($0.version)…" } ?? "Check for Updates…"
            return !Updater.shared.busy
        }
        return true
    }

}

/// Every open browser window, front to back as AppKit orders them.
enum Windows {
    static var all: [BrowserWindow] = []

    /// The browser window in front: the one that last became key, kept here as it does. Asked for on every page load,
    /// title and key in the new-tab field (Profiles.active, History.shared): `NSApp.orderedWindows` asks the window
    /// server for every window in order, and was 6.8% of the main thread's busy time in a browsing profile
    /// (2026-11-28). The window server is asked only when the one kept has gone.
    static var front: BrowserWindow? {
        if let kept = keyed, all.contains(where: { $0 === kept }) { return kept }
        keyed = NSApp.orderedWindows.lazy.compactMap { $0.windowController as? BrowserWindow }.first ?? all.last
        return keyed
    }
    private static weak var keyed: BrowserWindow?

    /// A browser window became key: it is the one in front now.
    static func becameKey(_ window: BrowserWindow) { keyed = window }

    /// A new window. Unless `empty`, it opens with the address field up,
    /// the way a new tab does.
    @discardableResult
    static func open(empty: Bool = false, privately: Bool = false) -> BrowserWindow {
        let window = BrowserWindow()
        all.append(window)
        Trail.note("window.open", ["windows": all.count, "private": privately])
        Extensions.shared.controller.didOpenWindow(window.stand)
        window.showWindow(nil)
        if !empty { window.ask(.newTab(privately: privately)) }
        return window
    }

    static func closed(_ window: BrowserWindow) {
        all.removeAll { $0 === window }
        Trail.note("window.closed", ["windows": all.count])
        if keyed === window { keyed = nil }
        Extensions.shared.controller.didCloseWindow(window.stand)
    }
}
