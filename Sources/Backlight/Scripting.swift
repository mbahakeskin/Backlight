import AppKit

// AppleScript, read-only, in Safari's words: a window's `tabs` and `current tab`, each tab's `URL` and `name`, and the
// window's `profile` (Backlight.sdef, put in the app by build.sh; after Search's Scripting.swift). Raycast's and
// Alfred's tab searches, time trackers and Shortcuts read browsers this way. Nothing here changes anything, runs
// anything in a page, or opens or closes a tab; only an app allowed in System Settings › Privacy & Security ›
// Automation gets this far; private tabs are never shown: left out of the list, and a window whose tab in front is
// private has no current tab or profile.

/// A tab as a script sees it.
@MainActor
@objc(ScriptTab)
final class ScriptTab: NSObject {
    private let tab: Tab
    private let index: Int
    private weak var window: NSWindow?

    init(_ tab: Tab, index: Int, in window: NSWindow) {
        self.tab = tab
        self.index = index
        self.window = window
    }

    /// The page's address, never a name or password written into it (user:password@).
    @objc var url: String {
        guard let page = tab.url else { return "" }
        guard var parts = URLComponents(url: page, resolvingAgainstBaseURL: false), parts.user != nil || parts.password != nil
        else { return page.absoluteString }
        parts.user = nil
        parts.password = nil
        return parts.url?.absoluteString ?? ""
    }

    @objc var name: String { tab.name }

    nonisolated override var objectSpecifier: NSScriptObjectSpecifier? {
        // Asked by Cocoa scripting on the main thread.
        nonisolated(unsafe) var made: NSScriptObjectSpecifier?
        MainActor.assumeIsolated {
            guard let window, let container = window.objectSpecifier, let description = container.keyClassDescription else { return }
            made = NSIndexSpecifier(containerClassDescription: description, containerSpecifier: container, key: "scriptTabs", index: index)
        }
        return made
    }
}

extension NSWindow {
    @MainActor @objc var scriptTabs: [ScriptTab] {
        Scripting.shown(in: self).enumerated().map { ScriptTab($0.element, index: $0.offset, in: self) }
    }

    @MainActor @objc var scriptCurrentTab: ScriptTab? {
        Scripting.front(of: self).map { ScriptTab($0.tab, index: $0.index, in: self) }
    }

    @MainActor @objc var scriptProfile: String? {
        Scripting.front(of: self).map { $0.window.shell.profile.name }
    }
}

@MainActor
enum Scripting {
    static func browser(for window: NSWindow) -> BrowserWindow? {
        Windows.all.first { $0.window === window }
    }

    static func shown(in window: NSWindow) -> [Tab] {
        browser(for: window)?.shell.tabs.filter { !$0.isPrivate } ?? []
    }

    static func front(of window: NSWindow) -> (window: BrowserWindow, tab: Tab, index: Int)? {
        guard let browser = browser(for: window), let tab = browser.shell.selected, !tab.isPrivate,
              let index = shown(in: window).firstIndex(where: { $0 === tab }) else { return nil }
        return (browser, tab, index)
    }
}
