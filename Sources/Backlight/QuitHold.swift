import AppKit
import SwiftUI

// ⌘Q held quits; a quick press only says so. One key from ⌘W, and it takes every window. Quit in the menu, the Dock and
// a restart quit at once, as does ⌘Q with the switch in Settings › General off.
//
// It quits as the keys are let go, not the moment the time is up: still held, they would go on repeating into the app
// that comes in front, and ⌘Q would quit that one too. No clock runs but the one timer of the press.
@MainActor
enum QuitHold {
    static let key = "quit.hold"
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    private static let time = 0.8
    private static var held: UInt16?
    private static var ready = false
    private static var timer: Timer?
    private static var monitor: Any?
    private static var observer: (any NSObjectProtocol)?
    private static let panel = QuitPanel()

    /// ⌘Q or a click on the menu's Quit. Whether it was a press that this takes up.
    static func takes(_ event: NSEvent?) -> Bool {
        // Return on the menu's item is a key too, but no shortcut.
        guard on, let event, event.type == .keyDown, event.modifierFlags.contains(.command), ![36, 76, 49].contains(event.keyCode),
              Windows.all.contains(where: { $0.window?.isVisible == true || $0.window?.isMiniaturized == true }) else { return false }
        // A repeat: of the press under way, or of one that began in another app, which it has just quit.
        guard !event.isARepeat else { return true }
        // Pressed anew with the last one still counted as held: its letting go was missed.
        if held != nil { ready = false; letGo() }
        // A page has the key first, and may hand it back after it was let go.
        guard isDown(event.keyCode) else { panel.say("Hold ⌘Q to Quit"); panel.goSoon(); return true }
        held = event.keyCode
        ready = false
        panel.say("Hold ⌘Q to Quit")
        timer = Timer.kept(withTimeInterval: time, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let held else { return }
                guard isDown(held) else { return letGo() }
                ready = true
                panel.say("Let Go to Quit")
            }
        }
        monitor = NSEvent.watchLocal(matching: [.keyUp, .flagsChanged]) { event in
            MainActor.assumeIsolated {
                if event.type == .keyUp ? event.keyCode == held : !event.modifierFlags.contains(.command) { letGo() }
            }
            return event
        }
        observer = NotificationCenter.default.watch(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ready = false; letGo() }
        }
        return true
    }

    private static func letGo() {
        let quits = ready
        held = nil
        ready = false
        timer?.invalidate()
        timer = nil
        if let monitor { Hooks.unmonitor(monitor) }
        monitor = nil
        if let observer { NotificationCenter.default.unwatch(observer) }
        observer = nil
        if quits {
            panel.orderOut(nil)
            NSApp.terminate(nil)
        } else {
            panel.goSoon()
        }
    }

    private static func isDown(_ key: UInt16) -> Bool {
        CGEventSource.keyState(.combinedSessionState, key: key) && CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
    }
}

/// The word in the middle of the screen: a panel of its own, since a page in full screen is over the window's own.
private final class QuitPanel: NSPanel {
    private var round = 0

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        animationBehavior = .none
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
    }

    func say(_ text: String) {
        round += 1
        let host = NSHostingView(rootView: Text(text)
            .font(.system(size: 22, weight: .medium))
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .glassEffect(.regular, in: .capsule)
            .padding(8)
            .fixedSize())
        contentView = host
        let size = host.fittingSize
        let screen = (NSApp.keyWindow?.screen ?? Windows.front?.window?.screen ?? NSScreen.main)?.frame ?? .zero
        setFrame(CGRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height), display: true)
        alphaValue = 1
        orderFrontRegardless()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Read, then gone; unless something else is said meanwhile.
    func goSoon() {
        round += 1
        let this = round
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            guard let self, self.round == this else { return }
            self.orderOut(nil)
            self.contentView = nil
        }
    }
}
