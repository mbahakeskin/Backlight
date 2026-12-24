import AppKit
import WebKit

// What comes back at launch: every window where it was, with its tabs, their
// history and scroll position, which ones were pinned and which was in front.
//
// Kept in Application Support as session.json, written two seconds after
// anything changes and again on quitting, so a crash loses seconds at most.
// Private tabs are never written down. A restored tab costs nothing until it
// is shown: it comes back the way an unloaded one does (see Sleep.swift).
enum Session {
    nonisolated struct SavedTab: Codable, Sendable {
        var url: URL?
        var title: String
        var pinned: Bool
        /// WKWebView.interactionState: the tab's back-forward list.
        var state: Data?
        var scroll: [Double]?
        /// The boxes and frames that were scrolled (Keepsake.collect).
        var inner: String?
        /// The favicon as a small PNG, so the sidebar has it before the page loads.
        var icon: Data?
        /// When it was last on screen, for archiving.
        var seen: Date?
        /// The index, in the same window, of the tab it was opened from.
        var opener: Int?
        /// The group it is in (Groups.swift).
        var group: SavedGroup?
    }

    nonisolated struct SavedGroup: Codable, Sendable {
        var id: String
        var name: String
        var color: Int
        var collapsed: Bool
    }

    /// The tabs of a profile that wasn't shown (Profiles.swift).
    nonisolated struct SavedProfile: Codable, Sendable {
        var id: String
        var tabs: [SavedTab]
        var selected: Int?
    }

    nonisolated struct SavedWindow: Codable, Sendable {
        var frame: String
        var tabs: [SavedTab]
        var selected: Int?
        /// The profile `tabs` belong to; none in a session from before profiles (the main one).
        var profile: String?
        var others: [SavedProfile]?
    }

    nonisolated struct Saved: Codable, Sendable {
        var windows: [SavedWindow]
    }

    private static let file = Store.folder.appendingPathComponent("session.json")

    /// Where the session is encoded and written: one at a time, in order, and never on the main thread (it was
    /// 14 ms there per save with 56 tabs, measured 2026-11-28, two seconds after every page changed address).
    /// Only what the tabs hold is read on the main thread, as values; the JSON and the file are done here.
    private static let writer = DispatchQueue(label: "session.write", qos: .utility)

    // MARK: - writing

    private static var pending: DispatchWorkItem?

    /// Something changed: written down shortly, once things settle.
    static func touch() {
        guard restored else { return }
        pending?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { save() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    static func save() {
        pending?.cancel()
        pending = nil
        // Nothing to write before the last session is back (quitting while
        // the extensions load): it would be written over with nothing.
        guard restored, !Retired.now else { return }
        // Front to back as AppKit orders them; restored back to front, so the
        // front one ends up in front again.
        let ordered = NSApp.orderedWindows.compactMap { $0.windowController as? BrowserWindow }
        let rest = Windows.all.filter { window in !ordered.contains { $0 === window } }
        let saved = Saved(windows: (ordered + rest).compactMap(savedWindow)), file = file
        writer.async { write(saved, to: file) }
    }

    /// A window as it is written down: its tabs and the other profiles' parked in it; nil with none to keep
    /// (private ones are never written).
    private static func savedWindow(_ window: BrowserWindow) -> SavedWindow? {
        let tabs = window.shell.tabs.filter { !$0.isPrivate && $0.url != nil && !isPopout($0.url) }
        let others: [SavedProfile] = window.shell.parked.compactMap { id, parked in
            let kept = parked.tabs.filter { !$0.isPrivate && $0.url != nil && !isPopout($0.url) }
            guard !kept.isEmpty else { return nil }
            return SavedProfile(id: id.uuidString, tabs: kept.map { savedTab($0, among: kept) },
                                selected: parked.selected.flatMap { selected in kept.firstIndex { $0 === selected } })
        }
        guard !(tabs.isEmpty && others.isEmpty), let frame = window.restingFrame else { return nil }
        return SavedWindow(
            frame: NSStringFromRect(frame),
            tabs: tabs.map { savedTab($0, among: tabs) },
            selected: window.shell.selected.flatMap { selected in tabs.firstIndex { $0 === selected } },
            profile: window.shell.profile.id.uuidString,
            others: others.isEmpty ? nil : others
        )
    }

    private nonisolated static func write(_ saved: Saved, to file: URL) {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(saved)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            NSLog("Backlight: couldn't save the session: %@", error.localizedDescription)
        }
    }

    /// Waits for what has been handed to the writer (quitting).
    static func waitForWriting() { writer.sync {} }

    private static func savedTab(_ tab: Tab, among tabs: [Tab]) -> SavedTab {
        var saved = snapshot(of: tab)
        saved.opener = tab.opener.flatMap { opener in tabs.firstIndex { $0 === opener } }
        return saved
    }

    /// A tab as it can be written down and brought back.
    static func snapshot(of tab: Tab) -> SavedTab {
        SavedTab(
            url: tab.url,
            title: tab.title,
            pinned: tab.pinned,
            state: tab.historyState,
            scroll: tab.scrolled.map { [$0.x, $0.y] },
            inner: tab.innerScroll,
            icon: iconPNG(of: tab),
            seen: tab.lastSeen,
            group: tab.group.map { SavedGroup(id: $0.id.uuidString, name: $0.name, color: $0.color, collapsed: $0.collapsed) }
        )
    }

    /// The tab's icon as kept: made once for each icon the tab is given.
    private static func iconPNG(of tab: Tab) -> Data? {
        if let made = tab.iconPNG { return made }
        guard let icon = tab.icon else { return nil }
        tab.iconPNG = png(icon)
        return tab.iconPNG
    }

    /// An icon at 32 pixels, as PNG.
    private static func png(_ image: NSImage) -> Data? {
        let size = NSSize(width: 32, height: 32)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: - quitting

    /// Before quitting, the tabs on screen say where they are scrolled to
    /// (the others noted it as they left the screen); a page that doesn't
    /// answer within a second is saved without it.
    static func saveBeforeQuitting(then done: @escaping () -> Void) {
        let showing = Windows.all.compactMap { $0.shell.selected }.filter { !$0.isPrivate && $0.webView != nil }
        guard !showing.isEmpty else {
            save()
            History.shared.flushAll()
            waitForWriting()
            return done()
        }
        var left = showing.count
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            save()
            waitForWriting()
            done()
        }
        History.shared.flushAll()
        for tab in showing {
            if let web = tab.webView { tab.keepSessionStorage(of: web) }
            tab.webView?.evaluateJavaScript(Keepsake.collect, in: nil, in: .defaultClient) { result in
                MainActor.assumeIsolated {
                    if case .success(let value) = result, let state = value as? [String: Any] { tab.noteKeepsake(state) }
                    left -= 1
                    if left == 0 { finish() }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { finish() }
    }

    // MARK: - reading

    /// An extension's window that opened as a tab (Bitwarden's "view item" from
    /// its autofill menu: `?uilocation=popout`). It is for one moment: brought
    /// back at launch it only shows its lock screen, and Bitwarden's asks for
    /// Touch ID at once.
    static func isPopout(_ url: URL?) -> Bool {
        guard let url, url.scheme == Extensions.scheme,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return false }
        return items.contains { $0.name == "uilocation" && ["popout", "popup"].contains($0.value ?? "") }
    }

    /// The tabs without those, with the indexes that pointed into them
    /// (the tab in front, the tab each was opened from) put right.
    private static func withoutPopouts(_ tabs: [SavedTab], selected: Int?) -> (tabs: [SavedTab], selected: Int?) {
        let keep = tabs.indices.filter { !isPopout(tabs[$0].url) }
        guard keep.count != tabs.count else { return (tabs, selected) }
        var moved: [Int: Int] = [:]
        for (new, old) in keep.enumerated() { moved[old] = new }
        var kept = keep.map { tabs[$0] }
        for index in kept.indices { kept[index].opener = kept[index].opener.flatMap { moved[$0] } }
        return (kept, selected.flatMap { moved[$0] })
    }

    /// Set once the session has been read, so nothing overwrites it before then.
    private(set) static var restored = false

    /// Everything is up already, passed on by the core before (Handover): changes are written from now.
    static func takenOver() { restored = true }

    /// The windows written in a file, without popouts; nil when there are none.
    private static func load(_ file: URL) -> Saved? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: file) else { return nil }
        guard var saved = try? decoder.decode(Saved.self, from: data) else {
            // Written over in a moment by the session that begins now: the tabs it had are kept beside it.
            Store.keepUnreadable(file)
            return nil
        }
        guard !saved.windows.isEmpty else { return nil }
        // Written by a build that kept popouts too.
        saved.windows = saved.windows.compactMap { window in
            var window = window
            (window.tabs, window.selected) = withoutPopouts(window.tabs, selected: window.selected)
            window.others = window.others?.compactMap { other in
                var other = other
                (other.tabs, other.selected) = withoutPopouts(other.tabs, selected: other.selected)
                return other.tabs.isEmpty ? nil : other
            }
            return window.tabs.isEmpty && (window.others ?? []).isEmpty ? nil : window
        }
        return saved.windows.isEmpty ? nil : saved
    }

    /// Opens the windows saved last time; false when there were none.
    @discardableResult
    static func restore() -> Bool {
        defer { restored = true }
        guard let saved = load(file) else { return false }
        open(saved)
        return true
    }

    // MARK: - closed windows

    /// The windows closed with tabs in them, the last one last, so that one closed by mistake (⌘W with nothing
    /// shown, 2026-12-21) comes back with File › Reopen Closed Window, whether or not others were open.
    private static let closedFile = Store.folder.appendingPathComponent("session.closed.json")
    private static let closedKept = 10

    /// Set once the quit is certain: AppKit closes the windows on the way out, and those come back by themselves.
    static var quitting = false

    /// A window is about to go, its tabs still in it.
    static func keepClosed(_ window: BrowserWindow) {
        guard !Retired.now, !quitting, let closing = savedWindow(window) else { return }
        keepClosedWindows(Array(((load(closedFile)?.windows ?? []) + [closing]).suffix(closedKept)))
    }

    private static func keepClosedWindows(_ windows: [SavedWindow]) {
        if windows.isEmpty { try? FileManager.default.removeItem(at: closedFile) }
        else { write(Saved(windows: windows), to: closedFile) }
    }

    static func forgetClosedWindows() { keepClosedWindows([]) }

    /// Whether a window was closed with tabs in it that File › Reopen Closed Window can bring back.
    static var hasClosedWindow: Bool { FileManager.default.fileExists(atPath: closedFile.path) }

    /// The window closed last (its tabs and profiles as they were), opened again; the one before it is next.
    @discardableResult
    static func reopenClosedWindow() -> Bool {
        var closed = load(closedFile)?.windows ?? []
        guard let last = closed.popLast() else { return false }
        open(Saved(windows: [last]))
        keepClosedWindows(closed)
        touch()
        return true
    }

    private static func open(_ saved: Saved) {
        for savedWindow in saved.windows.reversed() {
            let window = Windows.open(empty: true)
            let frame = NSRectFromString(savedWindow.frame)
            if frame.width > 100, frame.height > 100 { window.window?.setFrame(frame, display: false) }
            window.shell.profile = Profiles.shared.profile(id: savedWindow.profile.flatMap(UUID.init(uuidString:))) ?? Profiles.main
            var groups: [String: TabGroup] = [:]
            for savedTab in savedWindow.tabs {
                let tab = Tab(restoring: savedTab, groups: &groups)
                window.insert(tab, after: nil, select: false)
            }
            let tabs = window.shell.tabs
            for (tab, savedTab) in zip(tabs, savedWindow.tabs) {
                if let index = savedTab.opener, tabs.indices.contains(index), tabs[index] !== tab { tab.opener = tabs[index] }
            }
            // The profiles that weren't shown: parked, as they were left.
            for other in savedWindow.others ?? [] {
                guard let profile = Profiles.shared.profile(id: UUID(uuidString: other.id)), profile !== window.shell.profile else { continue }
                var parkedGroups: [String: TabGroup] = [:]
                let parkedTabs = other.tabs.map { saved -> Tab in
                    let tab = Tab(restoring: saved, groups: &parkedGroups)
                    tab.host = window
                    tab.profile = profile
                    return tab
                }
                for (tab, saved) in zip(parkedTabs, other.tabs) {
                    if let index = saved.opener, parkedTabs.indices.contains(index), parkedTabs[index] !== tab { tab.opener = parkedTabs[index] }
                }
                window.shell.parked[profile.id] = ParkedTabs(tabs: parkedTabs, selected: other.selected.flatMap { parkedTabs.indices.contains($0) ? parkedTabs[$0] : nil })
            }
            let index = savedWindow.selected.flatMap { tabs.indices.contains($0) ? $0 : nil } ?? tabs.indices.last
            window.select(index.map { tabs[$0] })
        }
    }
}

extension Tab {
    /// A tab as it was saved: not loaded until it is shown.
    /// From the archive: not in a group.
    convenience init(restoring saved: Session.SavedTab) {
        var none: [String: TabGroup] = [:]
        var plain = saved
        plain.group = nil
        self.init(restoring: plain, groups: &none)
    }

    convenience init(restoring saved: Session.SavedTab, groups: inout [String: TabGroup]) {
        self.init(privately: false)
        if let saved = saved.group {
            let known = groups[saved.id] ?? TabGroup(id: UUID(uuidString: saved.id) ?? UUID(), name: saved.name, color: saved.color, collapsed: saved.collapsed)
            groups[saved.id] = known
            group = known
        }
        restore(url: saved.url, title: saved.title, state: saved.state)
        pinned = saved.pinned
        if let scroll = saved.scroll, scroll.count == 2 { scrolled = CGPoint(x: scroll[0], y: scroll[1]) }
        innerScroll = saved.inner
        // A blank one (saved before blank icons were told apart) is let go: the letter shows until the page's own comes.
        icon = saved.icon.flatMap(NSImage.init(data:)).flatMap { Favicons.isBlank($0) ? nil : $0 }
        // The PNG it came from is the one the session keeps: not made again.
        if icon != nil { iconPNG = saved.icon }
        if let seen = saved.seen { lastSeen = seen }
    }
}
