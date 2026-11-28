import AppKit
import SwiftUI

// Backlight menu › Keyboard Shortcuts…: every key the menus answer to,
// read off the menus as they are (so the list can't be out of date), and the
// few things the pointer does with a key held, which no menu has.
enum ShortcutsWindow {
    /// A panel over the front window, as Settings is (a new window if there is none); a click beside it closes it.
    @MainActor static func show() {
        let window = Windows.front ?? Windows.open(empty: true)
        if window.shell.panel != .shortcuts { window.showPanel(.shortcuts) }
    }
}

struct ShortcutSection: Identifiable {
    struct Row: Identifiable {
        let id = UUID()
        let title: String
        let keys: String
    }
    let id = UUID()
    let title: String
    let rows: [Row]
}

enum Shortcuts {
    /// Each menu's items that have a key, and what the pointer does with one held.
    @MainActor static func sections() -> [ShortcutSection] {
        var sections: [ShortcutSection] = []
        for top in NSApp.mainMenu?.items ?? [] {
            guard let menu = top.submenu, !top.isHidden else { continue }
            var rows: [ShortcutSection.Row] = []
            collect(menu, into: &rows)
            if !rows.isEmpty { sections.append(ShortcutSection(title: menu.title, rows: rows)) }
        }
        sections.append(ShortcutSection(title: "With the pointer", rows: [
            .init(title: "Open a link in a tab behind this one", keys: "⌘ click"),
            .init(title: "Open a link in a new tab and go to it", keys: "⇧⌘ click"),
            .init(title: "Peek at a link over this page", keys: "⇧ click"),
            .init(title: "Preview a link", keys: "hold ⌘ over it"),
            .init(title: "Close Find, Peek, the Reader or the address field", keys: "⎋"),
        ]))
        return sections
    }

    /// The sections with only the rows whose name or keys hold `query`; all of them for none. Read off the menus each
    /// time, so the list follows them (Develop and Debug come and go).
    @MainActor static func sections(matching query: String) -> [ShortcutSection] {
        let words = query.trimmingCharacters(in: .whitespaces).lowercased()
        let all = sections()
        guard !words.isEmpty else { return all }
        return all.compactMap { section in
            let rows = section.rows.filter { $0.title.lowercased().contains(words) || $0.keys.lowercased().contains(words) }
            return rows.isEmpty ? nil : ShortcutSection(title: section.title, rows: rows)
        }
    }

    /// The keys every Mac app has (copy, paste, undo, quit, hide, minimize, Settings…): left out, so the list is the
    /// browser's own. Full screen is in, under its two keys (glyphs).
    private static let everyApp: Set<String> = [
        "undo:", "redo:", "cut:", "copy:", "paste:", "pasteAsPlainText:", "pasteAndMatchStyle:", "selectAll:", "delete:",
        "terminate:", "hide:", "hideOtherApplications:", "unhideAllApplications:", "performMiniaturize:", "performZoom:",
        "orderFrontCharacterPalette:", "startDictation:", "showHelp:", "orderFrontStandardAboutPanel:",
        "showSettings:",
    ]

    @MainActor private static func collect(_ menu: NSMenu, into rows: inout [ShortcutSection.Row]) {
        for item in menu.items where !item.isSeparatorItem && !item.isHidden {
            // Services are other apps' (Sticky Notes, Terminal, Keka…), with keys of their own: not the browser's.
            if let sub = item.submenu { if sub !== NSApp.servicesMenu { collect(sub, into: &rows) }; continue }
            if let action = item.action, everyApp.contains(NSStringFromSelector(action)) { continue }
            let keys = glyphs(item)
            guard !keys.isEmpty else { continue }
            // "Zoom In (120%)": the zoom it is at is not part of its name.
            let title = item.title.replacingOccurrences(of: #" \(\d+%\)$"#, with: "", options: .regularExpression)
            // Its name changes with the state ("Enter Full Screen", "Exit Full Screen"); the Globe key does it too.
            if item.action == #selector(NSWindow.toggleFullScreen(_:)) { rows.append(.init(title: "Full Screen", keys: "fn F  or  \(keys)")); continue }
            rows.append(.init(title: title, keys: keys))
        }
    }

    /// ⌃⌥⇧⌘ and the key, as the menu bar draws them.
    static func glyphs(_ item: NSMenuItem) -> String {
        let key = item.keyEquivalent
        guard !key.isEmpty else { return "" }
        var text = ""
        let mods = item.keyEquivalentModifierMask
        if mods.contains(.control) { text += "⌃" }
        if mods.contains(.option) { text += "⌥" }
        // An uppercase key is one with Shift (Services' "Search With Google" is ⇧⌘L, shown as ⌘L before).
        if mods.contains(.shift) || key != key.lowercased() { text += "⇧" }
        if mods.contains(.command) { text += "⌘" }
        let named: [String: String] = ["\t": "⇥", "\r": "↩", " ": "Space", "\u{1b}": "⎋", "\u{7f}": "⌫",
                                       String(UnicodeScalar(NSUpArrowFunctionKey)!): "↑", String(UnicodeScalar(NSDownArrowFunctionKey)!): "↓",
                                       String(UnicodeScalar(NSLeftArrowFunctionKey)!): "←", String(UnicodeScalar(NSRightArrowFunctionKey)!): "→"]
        return text + (named[key] ?? key.uppercased())
    }
}

