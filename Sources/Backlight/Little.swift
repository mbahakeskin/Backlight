import AppKit

// A small window for a link from another app (Settings › Tabs, off unless turned on): the page alone, to read and
// close, or to keep with Open in Backlight, which moves it, loaded as it is, into the browser's window. The browser's
// window stays where it was meanwhile (Arc's Little Arc; Search's Little.swift).
@MainActor
enum Little {
    static let key = "links.little"
    static var on: Bool { UserDefaults.standard.bool(forKey: key) }

    static func open(_ url: URL) {
        let window = Windows.open(empty: true)
        window.isLittle = true
        window.shell.sidebarPinned = false
        if let frame = NSScreen.main?.visibleFrame {
            let size = NSSize(width: min(960, frame.width * 0.6), height: min(780, frame.height * 0.8))
            window.window?.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height), display: true)
        }
        window.open(url, from: nil, select: true)
        window.bringToFront()
        // In front even when macOS keeps the app from becoming the active one (a link opened in the background).
        window.window?.orderFrontRegardless()
        NSApp.activate()
        window.say("A link from another app", actions: [
            Toast.Action(title: "Open in Backlight", symbol: "arrow.up.forward.app", help: "Move it to your browser window", label: "Move the page to the browser window") { [weak window] in
                guard let window else { return }
                keep(window)
            }
        ], lasting: true)
    }

    /// The small window's page into the browser's window, and the small one gone.
    static func keep(_ little: BrowserWindow) {
        guard let tab = little.shell.selected else { return }
        let main = Windows.all.first { !$0.isLittle && $0 !== little } ?? Windows.open(empty: true)
        little.detach(tab)
        if tab.profile !== main.shell.profile { main.switchProfile(to: tab.profile) }
        main.insert(tab, after: main.shell.selected, select: true)
        little.window?.close()
        main.bringToFront()
    }
}
