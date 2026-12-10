import AppKit
import SwiftUI
import WebKit

// Small things from Search's 1.0.23–1.0.28 that suit Backlight: Bookmark All Tabs…, Clear Site Data and Reload…,
// Keep Window on Top, and the camera and microphone marked on a tab that has them.

extension Bookmarks {
    /// A bookmark of `url` in `folder`, at its end.
    func add(_ url: URL, title: String, in folder: UUID?) {
        appendImported(Mark(url: url, title: title.isEmpty ? Address.pretty(url) : title, folder: folder))
    }
}

extension BrowserWindow {
    /// Bookmarks › Bookmark All Tabs…: the window's web pages (pinned and not, in their order, never a private one)
    /// into a new folder at the top, named as the person says.
    @objc func bookmarkAllTabs(_ sender: Any?) {
        let pages = shell.tabs.filter { tab in
            guard !tab.isPrivate, let scheme = tab.url?.scheme?.lowercased() else { return false }
            return ["http", "https", "file"].contains(scheme)
        }
        guard let window, !pages.isEmpty else { return say("No pages to bookmark") }
        let alert = NSAlert()
        alert.messageText = "Bookmark \(pages.count == 1 ? "1 page" : "\(pages.count) pages") in a new folder"
        alert.informativeText = "The folder goes at the top of your bookmarks."
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        name.stringValue = "Tabs, " + Date().formatted(date: .abbreviated, time: .shortened)
        alert.accessoryView = name
        alert.addButton(withTitle: "Bookmark")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn else { return }
            let title = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let bookmarks = Bookmarks.shared
            let folder = bookmarks.makeFolder(title.isEmpty ? "Tabs" : title)
            for tab in pages {
                if let url = tab.url { bookmarks.add(url, title: tab.title, in: folder.id) }
            }
            bookmarks.saveImported()
            self?.say("Bookmarked \(pages.count == 1 ? "1 page" : "\(pages.count) pages") in “\(folder.name)”")
        }
    }

    /// View › Clear Site Data and Reload…: what the site in front keeps on this Mac (cookies, storage, caches) gone,
    /// after a yes, and the page loaded again; as the site card's Remove…, from the menu so it can have a key.
    @objc func clearSiteDataAndReload(_ sender: Any?) {
        guard let window, let tab = shell.selected, let web = tab.webView, let site = tab.url?.host(), !site.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "Clear what \(site) keeps on this Mac?"
        alert.informativeText = "Its cookies, stored data and caches go, so you will be signed out of it. The page is loaded again."
        alert.addButton(withTitle: "Clear and Reload")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { answer in
            guard answer == .alertFirstButtonReturn else { return }
            let store = web.configuration.websiteDataStore
            store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
                let mine = records.filter { SiteInfoView.matches($0.displayName, site) }
                store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: mine) {
                    MainActor.assumeIsolated { [weak tab] in
                        guard let tab, tab.webView === web else { return }
                        Freeze.thaw(tab)
                        if tab.webView === web, !tab.isFrozen { _ = web.reloadFromOrigin() }
                    }
                }
            }
        }
    }

    /// Window › Keep Window on Top: this window above other apps' windows (macOS's floating level) until chosen
    /// again. Full screen has a level of its own and is left as it is.
    @objc func toggleKeepOnTop(_ sender: Any?) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        window.level = window.level == .floating ? .normal : .floating
        Trail.note("window.on_top", ["on": window.level == .floating])
    }
}

/// The camera and the microphone a page has, before its title: green and orange while live, as macOS's own dots, a
/// stroke through while paused. A click pauses it or brings it back (the page keeps it, its picture or sound stopped
/// meanwhile), as a call's own buttons do (after Search's capture marks).
struct CaptureMark: View {
    let tab: Tab
    let size: CGFloat

    var body: some View {
        HStack(spacing: 1) {
            if tab.camera != .none {
                button(live: tab.camera == .active, on: "video.fill", off: "video.slash.fill", colour: .green, what: "Camera") { web, live in
                    web.setCameraCaptureState(live ? .muted : .active, completionHandler: nil)
                }
            }
            if tab.microphone != .none {
                button(live: tab.microphone == .active, on: "mic.fill", off: "mic.slash.fill", colour: .orange, what: "Microphone") { web, live in
                    web.setMicrophoneCaptureState(live ? .muted : .active, completionHandler: nil)
                }
            }
        }
    }

    private func button(live: Bool, on: String, off: String, colour: Color, what: String,
                        change: @escaping (WKWebView, Bool) -> Void) -> some View {
        Button {
            Debug.log("call", "\(what) \(live ? "paused" : "back on") from its mark")
            if let web = tab.webView, !tab.isFrozen { change(web, live) }
        } label: {
            Image(systemName: live ? on : off)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(live ? colour : Color.secondary)
                .frame(width: size + 7, height: size + 7)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(live ? "Pause the \(what.lowercased())" : "Turn the \(what.lowercased()) back on")
        .accessibilityLabel(live ? "\(what) on, pause it" : "\(what) paused, turn it back on")
    }
}
