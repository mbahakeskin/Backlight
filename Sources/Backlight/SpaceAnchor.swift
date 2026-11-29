import AppKit
import SwiftUI

// A desktop of its own for Backlight's full screen beside the notch.
//
// macOS's own full screen gives a window a desktop of its own (Mission Control
// and Stage Manager show it as one), but puts the window below the notch: the
// window server keeps it at the screen's height less the notch's row whatever
// frame the window is given (measured on a 1710×1112 screen: y 38, height 1074,
// with NSPrefersDisplaySafeAreaCompatibilityMode false and with the frame forced
// to the whole screen alike). Backlight's own full screen used the whole
// screen, the row beside the notch included, but stayed on the desktop it was
// on. A desktop can't be made and a window put on it by any call an app may
// make (CGSAddWindowsToSpaces leaves the window on none, measured).
//
// What does work: a window that goes into macOS's full screen makes the
// desktop, and another window ordered in on that desktop as an auxiliary one
// is not held below the notch (measured: y 0, the screen's whole height). So
// this anchor, a plain black window, goes into full screen for its desktop, and
// the browser's window joins it there in Backlight's own full screen.
final class SpaceAnchor: NSObject, NSWindowDelegate {
    /// The anchor's window: plain, but a request for full screen made to it by the person (⌃⌘F or the menu while it is
    /// the key window, which macOS makes it on its desktop at times) is the browser's to take. Taken by the anchor
    /// itself, it left full screen alone, and if that was on the way in, the browser's window was left half way.
    final class Window: NSWindow {
        var asked: (() -> Void)?
        /// Over the whole screen, the menu bar's row too, until macOS takes it into full screen (where it is kept below
        /// the notch whatever it asks): what stands in it for the browser's window there while macOS makes the desktop
        /// (half a second) covered the window's top row too; kept below that row, the row went black (recorded).
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override func toggleFullScreen(_ sender: Any?) {
            if sender != nil, let asked { asked() } else { super.toggleFullScreen(sender) }
        }
    }

    private let window: Window
    /// Its window, for what stands over its content for a moment (BrowserWindow.handOver).
    var nsWindow: NSWindow { window }
    /// A request for full screen the person made to the anchor, handed on (see Window).
    var onAsked: (() -> Void)? {
        get { window.asked }
        set { window.asked = newValue }
    }
    private var entered: (() -> Void)?
    private var exited: (() -> Void)?
    /// It left full screen without being asked (from Mission Control, say).
    var onLeftByItself: (() -> Void)?
    private var leaving = false

    init(over frame: NSRect) {
        window = Window(contentRect: frame, styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.setFrame(frame, display: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Backlight"
        window.backgroundColor = .black
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.fullScreenPrimary, .ignoresCycle]
        window.animationBehavior = .none
        window.delegate = self
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.contentsGravity = .resize
    }

    /// Where it is on the screen: in full screen, the screen less the row beside the notch (above).
    var frame: NSRect { window.frame }

    /// Into full screen; `then` once its desktop is the one shown.
    func enter(then: @escaping () -> Void) {
        entered = then
        Debug.log("edges", "anchor: going into full screen")
        window.orderFront(nil)
        guard nativeEnter else { window.toggleFullScreen(nil); return }
        // macOS's own way in once the screen has drawn it: asked at once, macOS began from a picture of it at the
        // screen's bottom left corner, small (reported at the start; seen again in a recording here).
        MainActor.assumeIsolated {
            wait = FrameWait(window, frames: 3) { [weak self] in
                self?.wait = nil
                self?.window.toggleFullScreen(nil)
            }
        }
    }
    @MainActor private var wait: FrameWait?

    /// Out of full screen; `then` once its desktop is gone and the one it came from is shown.
    func leave(then: @escaping () -> Void) {
        exited = then
        leaving = true
        Debug.log("edges", "anchor: leaving full screen\(window.styleMask.contains(.fullScreen) ? "" : " (it is not in it)")")
        if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) } else { windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification)) }
    }

    /// On its desktop the menu bar and the Dock are hidden outright, as in Backlight's own full screen: macOS's
    /// default there hides them only while its own full-screen window is in front, and the browser's window is
    /// (the menu bar stayed over the row beside the notch, reported). The browser brings the menu bar down when
    /// the pointer pushes at the top, as it does elsewhere (BrowserWindow.setOptions).
    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposed: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        [.fullScreen, .hideDock, .hideMenuBar]
    }

    // Its own way in and out: it already stands over the whole screen (the browser's window grew there first, or will
    // shrink from there), so there is nothing to animate, and macOS changes desktops at once rather than sliding them.
    func customWindowsToEnterFullScreen(for window: NSWindow) -> [NSWindow]? { nativeEnter ? nil : [window] }

    /// Into full screen macOS's own way: it grows a picture of the anchor from where it stands to the whole screen while
    /// the desktops slide, as for any app's window. The anchor stands where the browser's window is, showing it.
    var nativeEnter = false
    func customWindowsToExitFullScreen(for window: NSWindow) -> [NSWindow]? { nativeExit ? nil : [window] }

    /// Out of full screen macOS's own way: the desktop the browser's window goes back to slides in behind it while it
    /// shrinks (macOS animates a picture of it, as it does its own full-screen windows), the anchor clear (clear()). With
    /// its own way (nothing to animate), macOS took half a second before changing desktops at once, and the page stood
    /// still in full screen all that while (reported: a pointless wait).
    var nativeExit = false

    // MARK: - The browser's window, live

    /// Shown in the anchor, live (a second host of its window's render context), where it stands on the screen, while
    /// the window is out of sight (mirrorShown): while macOS makes the desktop and goes there, macOS shows only the
    /// anchor; and coming back to the desktop from another, macOS shows the anchor three or four frames before the
    /// browser's window, which then fades in over it (the screen went black, reported; the anchor made red in a test,
    /// 2 returns in 6 showed it red).
    private var host: CALayer?
    private weak var mirrored: NSWindow?

    func mirror(_ source: NSWindow) {
        mirrored = source
        guard let id = Self.contextId(of: source), let kind = NSClassFromString("CALayerHost") as? CALayer.Type,
              let layer = window.contentView?.layer else { return }
        let host = self.host ?? kind.init()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.setValue(id, forKey: "contextId")
        host.anchorPoint = .zero
        if host.superlayer == nil, mirrorShown { layer.addSublayer(host) }
        CATransaction.commit()
        self.host = host
        placeMirror()
    }

    /// Where the mirrored window stands, in the anchor's coordinates (the anchor is kept below the notch's row in full
    /// screen, the window is not).
    private func placeMirror() {
        guard let host, let source = mirrored else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host.bounds = CGRect(origin: .zero, size: source.frame.size)
        host.position = CGPoint(x: source.frame.minX - window.frame.minX, y: source.frame.minY - window.frame.minY)
        CATransaction.commit()
    }

    func windowDidResize(_ notification: Notification) { placeMirror() }

    /// Hidden while the browser's window is in sight over it: the window's glass (the sidebar's, the top bar's) is
    /// drawn once for both hosts of its content, and the anchor, kept below the notch's row, has nothing there, so in
    /// the row the glass came out black on the screen (reported; a screen recording showed it, a screenshot not; gone
    /// with the mirror left out).
    var mirrorShown = true {
        didSet {
            guard mirrorShown != oldValue else { return }
            // Taken out, not hidden: hidden, it still took the glass's drawing, and the glass came out clear, no blur
            // at all (recorded).
            guard let host, let layer = window.contentView?.layer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if mirrorShown { layer.addSublayer(host) } else { host.removeFromSuperlayer() }
            CATransaction.commit()
            if mirrorShown { placeMirror() }
        }
    }

    /// Nothing in it, clear: for macOS's own way out, which animates a picture of it along with the browser's window.
    func clear() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        host?.removeFromSuperlayer()
        CATransaction.commit()
        host = nil
        mirrored = nil
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
    }

    /// A window's render context (its root layer's), which a CALayerHost can show elsewhere.
    static func contextId(of window: NSWindow) -> NSNumber? {
        guard var layer = window.contentView?.layer else { return nil }
        while let up = layer.superlayer { layer = up }
        return (layer.value(forKey: "context") as? NSObject)?.value(forKey: "contextId") as? NSNumber
    }
    func window(_ window: NSWindow, startCustomAnimationToEnterFullScreenWithDuration duration: TimeInterval) {}
    func window(_ window: NSWindow, startCustomAnimationToExitFullScreenWithDuration duration: TimeInterval) {}

    func windowDidEnterFullScreen(_ notification: Notification) {
        Debug.log("edges", "anchor: in full screen")
        let then = entered
        entered = nil
        then?()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        Debug.log("edges", "anchor: macOS didn't take it into full screen")
        let then = entered
        entered = nil
        then?()
    }

    /// Leaving without being asked is what the person sees as Backlight's full screen vanishing (reported several
    /// times, while going between desktops): what was going on is written down, the stack included, to find out who
    /// started it (a key, the Dock, Mission Control, the window server, or this app).
    func windowWillExitFullScreen(_ notification: Notification) {
        guard !leaving else { return }
        let event = NSApp.currentEvent.map { "\($0.type.rawValue)\($0.type == .keyDown || $0.type == .keyUp ? " key \($0.keyCode)" : "")" } ?? "none"
        let frames = Thread.callStackSymbols.dropFirst().prefix(28).map { line -> String in
            // "3   AppKit   0x… -[NSWindow toggleFullScreen:] + 64" → "AppKit -[NSWindow toggleFullScreen:]"
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count > 3 else { return line }
            return "\(parts[1]) " + parts[3...].joined(separator: " ").replacingOccurrences(of: #" \+ \d+$"#, with: "", options: .regularExpression)
        }
        Debug.log("edges", "anchor leaving full screen by itself: app active \(NSApp.isActive), key \(NSApp.keyWindow?.title ?? "none"), event \(event), anchor on the desktop shown \(window.isOnActiveSpace), visible \(window.occlusionState.contains(.visible))\n  " + frames.joined(separator: "\n  "))
    }

    /// macOS gave up taking it out (Mission Control opened on the way, say): it is closed all the same, which takes its
    /// desktop away, so that the browser's window is never left waiting for an end that doesn't come.
    func windowDidFailToExitFullScreen(_ window: NSWindow) {
        Debug.log("edges", "anchor: macOS didn't take it out of full screen; closed instead")
        windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification))
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        Debug.log("edges", "anchor: out of full screen\(leaving ? "" : " (not asked)")")
        // The browser's window shows in its place first, then this goes: no moment with neither.
        if leaving {
            let then = exited
            exited = nil
            then?()
        } else {
            onLeftByItself?()
        }
        if closesItself || !leaving { dismiss() }
    }

    /// Whether it closes as soon as it is out of full screen; otherwise once `dismiss` is called (when the browser's
    /// window has been drawn in its place).
    var closesItself = true

    func dismiss() {
        window.orderOut(nil)
        window.close()
    }

    /// To the front of its desktop (under the browser's window, which is ordered after it).
    func orderFront() { if isInFullScreen { window.orderFront(nil) } }

    /// Whether the desktop it made is there.
    var isInFullScreen: Bool { window.styleMask.contains(.fullScreen) }

    /// Whether the desktop it made is the one shown.
    var isOnShownDesktop: Bool { isInFullScreen && window.isOnActiveSpace }
}

// On the anchor's desktop macOS shows the menu bar whenever it auto-hides and the window in front is not the
// full-screen one, and the Dock comes out only with the menu bar auto-hiding (macOS hides the menu bar outright only
// with the Dock): so touching the Dock brought the menu bar down over the row beside the notch (reported). The
// window can't stand over the menu bar meanwhile, as it does at rest, since that is over the Dock too. So this
// window, clear but for the menu bar's row, stands over that row while the Dock is out, showing the browser window's
// own row as it is on the screen, frame by frame (BrowserWindow.mirrorRow). A picture of the page taken once, with a
// clock drawn over it again, was told apart: the page went on changing under it, and glass drawn a second time never
// came out the same (reported, four times).
@MainActor
final class RowCover {
    /// Where it is put, nowhere else.
    final class Strip: NSPanel {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
    private var panel: Strip?
    private let band = NSView()
    private(set) var isShown = false
    /// On every desktop, a full-screen one too, rather than following to the one shown.
    private let everywhere: Bool

    init(everywhere: Bool = false) { self.everywhere = everywhere }

    /// Over the top `row` points of `screen`.
    func show(on screen: NSScreen, row: CGFloat) {
        prepare(on: screen, row: row)
        panel?.alphaValue = 1
        isShown = true
    }

    /// In place and clear, ahead of being shown (from the start of full screen): ordered in at the moment it was
    /// wanted, the first time it came a frame late, and the menu bar flickered past (reported).
    func prepare(on screen: NSScreen, row: CGFloat) {
        // The top half of the screen, not the row alone: a window as short as the row, at this level, was put
        // 280 points down the screen by the window server whatever its frame (measured); one this tall stays.
        let half = NSRect(x: screen.frame.minX, y: screen.frame.midY, width: screen.frame.width, height: screen.frame.maxY - screen.frame.midY)
        let panel = self.panel ?? make(half)
        self.panel = panel
        if panel.frame != half { panel.setFrame(half, display: false) }
        let strip = NSRect(x: 0, y: half.height - row, width: half.width, height: row)
        if band.frame != strip { band.frame = strip }
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
    }

    /// The row as the browser's window has it now.
    func mirror(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Pixel for pixel: the picture's own density, from its width against the row's, never the layer's default of
        // 1 (softer than the window's row, reported) nor a screen's guess (a picture made at another display's
        // density came out larger, reported); drawn as it is, never resampled.
        if band.bounds.width > 0 { band.layer?.contentsScale = CGFloat(image.width) / band.bounds.width }
        band.layer?.contents = image
        CATransaction.commit()
    }

    /// Clear again, still in place.
    func hide() {
        guard isShown else { return }
        isShown = false
        panel?.alphaValue = 0
        band.layer?.contents = nil
    }

    /// Out (the pointer away from the Dock, or full screen over).
    func remove() {
        hide()
        panel?.orderOut(nil)
    }

    private func make(_ frame: NSRect) -> Strip {
        let panel = Strip(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isExcludedFromWindowsMenu = true
        panel.animationBehavior = .none
        // Kept out of Mission Control: in place but clear from the start of full screen (prepare), it showed there
        // as a small grey window beside the browser's (reported).
        panel.collectionBehavior = everywhere ? [.fullScreenAuxiliary, .canJoinAllSpaces, .transient, .ignoresCycle]
            : [.fullScreenAuxiliary, .moveToActiveSpace, .transient, .ignoresCycle]
        panel.contentView = NSView()
        band.wantsLayer = true
        band.layer?.backgroundColor = NSColor.black.cgColor
        band.layer?.contentsGravity = .topLeft
        band.layer?.magnificationFilter = .nearest
        band.layer?.minificationFilter = .nearest
        panel.contentView?.addSubview(band)
        return panel
    }
}
