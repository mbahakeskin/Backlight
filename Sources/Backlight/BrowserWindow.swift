import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// What the address field in the middle of the window is up for.
enum Ask: Equatable {
    case newTab(privately: Bool)
    /// The tab's own address, edited over the page (the sidebar-only layout).
    case address
}

/// One window's state, which its SwiftUI parts draw from.
@Observable
final class Shell {
    var tabs: [Tab] = []
    var selected: Tab?
    /// The profile whose tabs are in `tabs`; the others' are parked (Profiles.swift).
    var profile: Profile = Profiles.main
    @ObservationIgnored var parked: [UUID: ParkedTabs] = [:]
    /// Two tabs side by side (Split.swift); the one with the keyboard is `selected`.
    var split: SplitPair?
    /// Where a tab being dragged in the sidebar would land, for the bar or frame that shows it; kept here, one for
    /// the whole sidebar, so a row that never hears the drag end can't be left drawing one.
    var dropMark: DropMark?
    /// A tab being carried in the sidebar (SidebarDrag.swift).
    let drag = TabDragModel()
    /// Out because the pointer brought them out.
    var sidebarShown = false
    var topBarShown = false
    /// Out for good, and the page moved aside for them.
    var sidebarPinned = UserDefaults.standard.bool(forKey: "sidebar.pinned")
    var topBarPinned = UserDefaults.standard.bool(forKey: "topbar.pinned")
    var asking: Ask?
    var editingAddress = false
    /// What was typed in the field that is being opened again (Handover), taken by it once.
    @ObservationIgnored var carriedText: String?
    /// The keyword whose chip is in the address field.
    @ObservationIgnored var askChip: String?
    var fullScreen = false
    var toast: Toast?
    /// Which of the toast's buttons Tab brought the keyboard to.
    var toastFocus: Int?
    /// Where the toast's pill is in its host, flipped (ToastView).
    @ObservationIgnored var toastPill: CGRect = .zero
    var panel: Panel?
    /// The window an extension asked for as a popup, shown as a panel (Popout.swift).
    var popout: PopoutWindow?
    /// An extension's popup is open under its button in the top bar.
    var popupOpen = false
    /// The downloads under their button in the top bar are showing.
    var downloadsOpen = false
    /// The site's information under the lock in the address is showing.
    var siteInfoOpen = false
    /// Where each extension's button is in the top bar, for its popup.
    var extensionButtons: [String: CGRect] = [:]
    /// The field for finding in the page is out (Find.swift).
    var finding = false
    @ObservationIgnored let find = FindState()
    /// In Backlight's own full screen on a screen with a notch, the room on
    /// either side of it, where the top bar goes.
    var notch: Notch?

    /// No top bar: what it has is at the top of the sidebar (Settings ›
    /// General).
    var sidebarOnly = UserDefaults.standard.bool(forKey: "layout.sidebarOnly")

    /// A tab dragged over this one, or leaving it (only the one that holds the mark can clear it).
    func mark(_ id: UUID, _ zone: DropZone) {
        if zone == .none {
            if dropMark?.id == id { dropMark = nil }
        } else if dropMark != DropMark(id: id, zone: zone) {
            dropMark = DropMark(id: id, zone: zone)
        }
    }

    var sidebarOut: Bool { sidebarPinned || sidebarShown || (sidebarOnly && (popupOpen || downloadsOpen || siteInfoOpen)) }
    var topBarKept: Bool { topBarPinned && !sidebarOnly }
    var topBarOut: Bool { !sidebarOnly && (topBarPinned || topBarShown || editingAddress || popupOpen || downloadsOpen || siteInfoOpen) }
}

/// The top bar's two halves beside the notch: their widths, and their height
/// in the strip the menu bar would have.
struct Notch: Equatable {
    var leftWidth: CGFloat
    var rightWidth: CGFloat
    var height: CGFloat
}

/// A browser window: its tabs, the page on show, and the two panels that
/// come out from the left and top edges when the pointer goes there.
final class BrowserWindow: NSWindowController, NSWindowDelegate, NSMenuItemValidation, TabHost {
    let shell = Shell()

    let root = RootView()
    private let page = NSView()
    /// The view the pages are shown in, for what is drawn over its corner (StatusLine).
    var pageArea: NSView { page }
    let statusLine = StatusLine()
    /// The window's ground: the desktop, blurred, where no page is.
    private let glass = Ground()
    /// Counts the window's changes, for the glass to be cut under the page only once they stop (settleGround).
    private var groundTicket = 0
    /// The handle for moving the window by its edges.
    private let grab = GrabFrame()
    /// The view the tabs' pages are in, for Split.swift.
    var pageView: NSView { page }
    // Split view (Split.swift).
    var splitDivider: SplitDivider?
    var splitFocus: SplitFocusFrame?
    var splitMonitor: Any?
    /// A screenshot is being made: one at a time.
    private var shooting = false
    private var empty: NSHostingView<EmptyPage>!
    private var loading: LoadingHost!
    private var sidebar: NSHostingView<SidebarView>!
    private var topBar: NSHostingView<TopBarView>!
    /// The time, beside the notch, while full screen hides the menu bar.
    /// Shown unless turned off in Settings (asked for).
    static let clockKey = "fullscreen.clock"
    private var clockOn: Bool { UserDefaults.standard.object(forKey: Self.clockKey) as? Bool ?? true }
    private let clock = ClockHost(rootView: MenuBarClock())
    /// The clock's own window, over this one (ClockPanel).
    private let clockPanel = ClockPanel()
    private var omnibox: NSHostingView<OmniboxView>?
    private var panelHost: NSHostingView<PanelView>?
    private var toastView: ToastHost?
    private var downloadsAutoClose: Timer?
    /// The page shown in a frame of another size (Stage.swift).
    let stage = Stage()
    var stageHost: NSHostingView<StageView>?
    var stagedZoom: [ObjectIdentifier: CGFloat] = [:]
    /// What the Web Inspector docks to while the page is in a frame (see Stage.swift), and the ground the
    /// layout last gave the page, which is its size when the inspector is not there.
    var inspectorHolder: NSView?
    var inspectorDock: NSView?
    /// The inspector was set to dock at the side for the frame, from the bottom it was at (Stage.prepareInspector).
    var inspectorSideSet = false
    var lastGround = NSRect.zero
    /// The downloads list is out because a download began, not because it was asked for.
    var downloadsShownByApp = false
    private var findHost: NSHostingView<FindBarView>?
    private var agentFrame: AgentFrameHost?
    /// The agent's pointer over the page, there with the pill.
    private var agentCursor: AgentCursorView?
    lazy var finder = PageFinder(state: shell.find)
    /// A picture of an unloaded page, over it while it loads again.
    private var cover: NSImageView?
    private var popupWatch: (any NSObjectProtocol)?
    private var lights: Lights?
    private var monitors: [Any] = []

    private enum Edge { case side, top }
    private var revealing: [Edge: Timer] = [:]
    private var hiding: [Edge: Timer] = [:]

    init() {
        let window = ShellWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.minSize = NSSize(width: 480, height: 320)
        window.isReleasedWhenClosed = false
        // macOS draws a picture of the window, at its pixel size, to bring it back after a restart (16 MB at 1280 points,
        // ~60 MB at 5K, held by the allocator afterwards), which Backlight never uses: it brings its windows back itself
        // (Session.swift). After Search ea8e999.
        window.disableSnapshotRestoration()
        window.acceptsMouseMovedEvents = true
        // Where nothing is drawn the desktop shows through, blurred (see `glass`).
        window.isOpaque = false
        window.backgroundColor = .clear
        super.init(window: window)
        takeUp(window, placing: true)
    }

    private init(with window: ShellWindow) {
        super.init(window: window)
        takeUp(window, placing: false)
    }

    /// What this core does with a window, a new one or one the core before it had (Handover).
    private func takeUp(_ window: ShellWindow, placing: Bool) {
        window.delegate = self
        window.hooks = WindowHooks()
        window.onFullScreen = { [weak self] in self?.fullScreenRequested() ?? false }
        NotificationCenter.default.watch(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuOpen = true }
        }
        NotificationCenter.default.watch(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.menuOpen = false
                if self?.menuBarWatch != nil { self?.menuBarMoved() }
            }
        }
        build(in: window)
        if placing { place(window) }
        lights = Lights(window)
        layout(animated: false)
        watchPointer()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged(_:)),
                                                          name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appBecameActive(_:)),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appWillBecomeActive(_:)),
                                               name: NSApplication.willBecomeActiveNotification, object: nil)
    }

    /// Up over the menu bar's strip before macOS hides the menu bar for this app: raised only once the window had
    /// the keyboard, the hidden menu bar showed black for a moment on every return from another app (reported).
    @objc private func appWillBecomeActive(_ notification: Notification) {
        guard anchor != nil, edgeToEdge, !edgesAuto, let window, NSApp.keyWindow == nil || NSApp.keyWindow === window else { return }
        coverTimer?.invalidate()
        coverTimer = nil
        window.level = .statusBar
    }

    /// Back in front after a helper's dialog on the anchor's desktop: macOS made no window key (measured), so this one
    /// is, and it stands over the menu bar's strip again.
    @objc private func appBecameActive(_ notification: Notification) {
        guard anchor != nil, edgeToEdge, let window, window.isOnActiveSpace, !Spaces.missionControl else { return }
        if NSApp.keyWindow == nil { window.makeKey() }
        settleLevel()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func place(_ window: NSWindow) {
        if let front = Windows.front?.window, front.isVisible {
            window.setFrame(front.frame, display: false)
            window.setFrameTopLeftPoint(window.cascadeTopLeft(from: NSPoint(x: front.frame.minX, y: front.frame.maxY)))
        } else if !window.setFrameUsingName("Backlight") {
            window.center()
        }
        window.setFrameAutosaveName(Windows.all.isEmpty ? "Backlight" : "")
    }

    private func build(in window: NSWindow) {
        window.contentView = root
        root.onLayout = { [weak self] in self?.layout(animated: false) }
        root.onExit = { [weak self] in self?.pointerLeft() }

        glass.autoresizingMask = [.width, .height]
        glass.frame = root.bounds
        root.addSubview(glass)
        page.wantsLayer = true
        page.layer?.masksToBounds = true
        root.addSubview(page)
        loading = LoadingHost(rootView: LoadingLine(shell: shell))
        loading.sizingOptions = []
        loading.safeAreaRegions = []

        empty = hosting(EmptyPage(shell: shell, window: self))
        empty.frame = page.bounds
        empty.autoresizingMask = [.width, .height]
        page.addSubview(empty)

        sidebar = hosting(SidebarView(shell: shell, window: self), solid: true)
        topBar = hosting(TopBarView(shell: shell, window: self), solid: true)
        root.addSubview(sidebar)
        root.addSubview(topBar)
        root.addSubview(loading)
        clock.sizingOptions = []
        clock.safeAreaRegions = []
        grab.frame = root.bounds
        grab.autoresizingMask = [.width, .height]
        root.addSubview(grab)
        clock.alphaValue = 0
        clock.autoresizingMask = [.width, .height]
        clockPanel.contentView = clock
    }

    /// `solid`: the panel is the one that takes a click on any part of it, a part that draws nothing included
    /// (see SolidHost). Without it, such a click went through to the page behind.
    private func hosting<V: View>(_ view: V, solid: Bool = false) -> NSHostingView<V> {
        let host = solid ? SolidHost(rootView: view) : NSHostingView(rootView: view)
        host.sizingOptions = []
        host.safeAreaRegions = []
        return host
    }

    // MARK: - layout

    /// Where everything goes for the current state. The panels float over the
    /// page unless pinned, in which case the page makes room for them.
    func layout(animated: Bool) {
        let bounds = root.bounds
        let inset = Metrics.inset
        let top = menuBarAllowance
        let notch = notchRoom
        if shell.notch != notch { shell.notch = notch }
        let barY: CGFloat
        let barFrame: NSRect
        if notch != nil {
            // The whole strip beside the notch, its halves drawn inside;
            // below the menu bar while that is down.
            barY = bounds.maxY - top - (menuBarDown ? top : 0)
            barFrame = NSRect(x: 0, y: shell.topBarOut ? barY : bounds.maxY + inset, width: bounds.width, height: top)
        } else {
            barY = bounds.maxY - top - inset - Metrics.bar
            barFrame = NSRect(
                x: inset, y: shell.topBarOut ? barY : bounds.maxY + inset,
                width: bounds.width - inset * 2, height: Metrics.bar
            )
        }
        // In Backlight's own full screen the strip beside the notch is free
        // until the menu bar comes down, so the sidebar alone goes up to the
        // top; under the top bar when that is out.
        let sideTop = shell.topBarOut ? barY - inset : bounds.maxY - (edgeToEdge ? (menuBarDown ? top : 0) : top) - inset
        let sideFrame = NSRect(
            x: shell.sidebarOut ? inset : -Metrics.sidebar - inset,
            y: inset, width: Metrics.sidebar, height: max(0, sideTop - inset)
        )

        var pageFrame = bounds
        let framed = shell.sidebarPinned || shell.topBarKept
        if framed {
            pageFrame = bounds.insetBy(dx: inset, dy: inset)
            if shell.sidebarPinned {
                pageFrame.origin.x = sideFrame.maxX + inset
                pageFrame.size.width = bounds.maxX - inset - pageFrame.minX
            }
            if shell.topBarKept {
                pageFrame.size.height = barY - inset - pageFrame.minY
            }
        }
        // At another size the page stands in a frame on a ground of its own.
        var ground = pageFrame
        lastGround = ground
        // The Web Inspector docked to the ground takes some of it: the frame stands in what is left.
        if let dock = inspectorDock, let holder = inspectorHolder, stage.size != nil {
            if dock.frame != ground { dock.frame = ground }
            if abs(holder.frame.width - dock.bounds.width) >= 2 || abs(holder.frame.height - dock.bounds.height) >= 2 {
                ground = NSRect(x: ground.minX + holder.frame.minX, y: ground.minY + holder.frame.minY,
                                width: holder.frame.width, height: holder.frame.height)
            }
        }
        if let size = stage.size {
            let fit = Stage.fit(size, in: ground.size)
            pageFrame = NSRect(x: ground.minX + fit.rect.minX, y: ground.maxY - fit.rect.maxY,
                               width: fit.rect.width, height: fit.rect.height)
            if stage.scale != fit.scale { stage.scale = fit.scale }
            if stage.device != fit.rect { stage.device = fit.rect }
        }
        let radius: CGFloat = stage.size != nil ? Stage.radius : (framed ? 10 : 0)

        let strip = menuBarAllowance
        let lineWidth: CGFloat = 160
        // Five points lower than it was (asked for: it stood too near the top).
        loading.frame = NSRect(x: (bounds.width - lineWidth) / 2, y: bounds.maxY - top - 9.5, width: lineWidth, height: 3)
        // The window's own gray behind a page that hasn't drawn yet (see Tab).
        root.effectiveAppearance.performAsCurrentDrawingAppearance {
            // No tab: the ground shows (the empty page); else the window's gray behind a page that hasn't drawn.
            self.page.layer?.backgroundColor = self.shell.selected == nil ? NSColor.clear.cgColor : NSColor.windowBackgroundColor.cgColor
        }
        // The field for finding, at the page's top right: under the top bar
        // while that is out, under the strip beside the notch in full screen.
        let findSize = NSSize(width: min(380, pageFrame.width - 24), height: 40)
        let findCeiling = min(pageFrame.maxY, shell.topBarOut ? barY : bounds.maxY - top)
        let findFrame = NSRect(x: pageFrame.maxX - findSize.width - 12, y: findCeiling - findSize.height - 12,
                               width: findSize.width, height: findSize.height)
        let clockWidth: CGFloat = 64
        clockRect = NSRect(x: bounds.maxX - clockWidth - 10, y: bounds.maxY - strip, width: clockWidth, height: strip)
        placeClock()
        // The window is taken by its top where nothing else comes out of it (with the top bar, that is held instead),
        // and not in full screen.
        grab.allowed = !edgeToEdge && !shell.fullScreen && shell.sidebarOnly ? [.top] : []
        let change = {
            // Not while the window goes between its frames and desktops: shown at once as it began to grow, it came in
            // through the crossfade of the page's two layouts, and coming out it stood in a strip of no height at the
            // screen's top, half in sight, until the window had shrunk (reported as the clock flickering in and out).
            // Faded in once full screen has settled (showClock).
            self.clock.alphaValue = self.clockOn && self.edgeToEdge && !self.shell.topBarOut && !self.inTransit && self.clockSettled ? 1 : 0
            self.topBar.frame = barFrame
            self.topBar.alphaValue = self.shell.topBarOut ? 1 : 0
            self.sidebar.frame = sideFrame
            self.sidebar.alphaValue = self.shell.sidebarOut ? 1 : 0
            self.stageHost?.frame = ground
            self.page.frame = pageFrame
            self.peekView?.frame = pageFrame
            self.scrollShot?.view.frame = pageFrame
            self.agentFrame?.frame = pageFrame
            self.agentCursor?.frame = pageFrame
            self.findHost?.frame = findFrame
        }
        page.layer?.cornerRadius = radius
        agentFrame?.show(shell.selected)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Motion.reveal
                context.allowsImplicitAnimation = true
                change()
            }
        } else {
            change()
        }
        applySplit()
        applyStageZoom()
        omnibox?.frame = bounds
        panelHost?.frame = bounds
        toastView?.frame = NSRect(x: 0, y: bounds.maxY - 120, width: bounds.width, height: 60)
        lights?.show(shell.sidebarOnly ? shell.sidebarOut : shell.topBarOut, animated: animated)
        settleGround()
    }

    // MARK: - the glass under the page

    /// The window's glass, blurred everywhere but under the page. The blur is the window server's: each time anything
    /// over it is drawn again, what is behind the window is read and blurred afresh, and laid whole under the window
    /// that was the page's whole area for every frame a page scrolled or played, under a page that hides all of it
    /// (measured with a page animating: the GPU at 74.9% with the glass whole, 67.6% with none). So once the window
    /// has stood still for a moment, the glass leaves out what the page covers, well inside the page's round corners;
    /// whenever anything moves (the window resized, the sidebar sliding, full screen) it is whole again at once. It
    /// looks the same: only an opaque page ever covers the part left out (after Search's GlassPanes).
    private func settleGround() {
        groundTicket += 1
        if glass.layer?.mask != nil { glass.layer?.mask = nil }
        if glass.isHidden { glass.isHidden = false }
        let ticket = groundTicket
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.3, Motion.reveal + 0.15)) { [weak self] in
            guard let self, ticket == self.groundTicket else { return }
            self.cutGround()
        }
    }

    private func cutGround() {
        // A page that draws a ground of its own, standing still, over the glass; else the glass stays whole.
        guard shell.selected != nil, !inTransit, page.superview === root, page.alphaValue > 0.99, !page.isHidden,
              window?.inLiveResize == false else { return }
        let bounds = glass.bounds
        let covered = page.frame
        // The page over all of the window: nothing of the glass shows at all.
        if covered.contains(bounds) { glass.isHidden = true; return }
        let inset = max(16, (page.layer?.cornerRadius ?? 0) + 6)
        let hole = covered.insetBy(dx: inset, dy: inset).intersection(bounds)
        guard hole.width > 32, hole.height > 32 else { return }
        let path = CGMutablePath()
        path.addRect(bounds)
        path.addRect(hole)
        let mask = CAShapeLayer()
        mask.frame = bounds
        mask.path = path
        mask.fillRule = .evenOdd
        glass.wantsLayer = true
        glass.layer?.mask = mask
    }

    /// In full screen the menu bar comes down over the top of the window
    /// (on a Mac with a notch, the strip beside it); the bar goes below it.
    private var menuBarAllowance: CGFloat {
        guard shell.fullScreen, let screen = window?.screen else { return 0 }
        if edgeToEdge { return screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : (NSApp.mainMenu?.menuBarHeight ?? 24) }
        // macOS's own full screen: below the notch already; without one the
        // menu bar comes down over the window.
        return screen.safeAreaInsets.top > 0 ? 0 : (NSApp.mainMenu?.menuBarHeight ?? 24)
    }

    private var edgeToEdge: Bool { (window as? ShellWindow)?.edgeToEdge == true }

    /// Where the clock stands in the window's root view; its window is put there on the screen.
    private var clockRect = NSRect.zero
    private func placeClock() {
        guard let window, clockRect.width > 0 else { return }
        let onScreen = window.convertToScreen(root.convert(clockRect, to: nil))
        if clockPanel.frame != onScreen { clockPanel.setFrame(onScreen, display: false) }
    }

    /// Full screen has settled on its own desktop: the clock may show.
    private var clockSettled = false
    private func showClock() {
        clockSettled = true
        // Its window is there only in full screen: left on in a window, empty and the size of nothing, it was the
        // first window macOS's accessibility listed, before the browser's (measured).
        if let window, clockPanel.parent == nil {
            window.addChildWindow(clockPanel, ordered: .above)
            clockPanel.level = ClockPanel.over
        }
        guard clockOn, edgeToEdge, !shell.topBarOut, !inTransit else { return }
        placeClock()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            clock.animator().alphaValue = 1
        }
    }

    /// The room beside the notch in Backlight's own full screen, from what
    /// the screen says of the areas left and right of it; the halves keep
    /// 8 points from it and the bar's inset from the screen's edges.
    private var notchRoom: Notch? {
        guard edgeToEdge, let screen = window?.screen, screen.safeAreaInsets.top > 0,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea
        else { return nil }
        let gap: CGFloat = 8
        return Notch(leftWidth: max(0, left.width - Metrics.inset - 4 - gap),
                     rightWidth: max(0, right.width - Metrics.inset - 4 - gap),
                     height: max(28, screen.safeAreaInsets.top - 4))
    }

    /// How far down from the top the pointer brings the bar out: in full
    /// screen only the very top, where the menu bar comes down too, so the
    /// page beside the notch stays the page's.
    private var topReach: CGFloat { edgeToEdge ? Metrics.edge : Metrics.edge + menuBarAllowance }

    // MARK: - the pointer at the edges

    private func watchPointer() {
        // Wherever a move goes, the pointer is looked for over this window
        // (pointerMoved): to this window; to another of Backlight's, a
        // popover or one of WebKit's; or to another app, with Backlight
        // behind it or an invisible window of that app over this one. Heard
        // only when it came to this window, the sidebar now and then waited
        // for a click.
        let pointer = NSEvent.watchLocal(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return event
        }
        let elsewhere = NSEvent.watchGlobal(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        // Esc puts the address fields away: a text field hands Esc to
        // completion before SwiftUI's onExitCommand sees it. ⌃Tab walks the
        // tabs: the page would otherwise take it before the menu does.
        let keys = NSEvent.watchLocal(matching: .keyDown) { [weak self] event in
            let tab = event.keyCode == 48 && event.modifierFlags.contains(.control)
            let plainTab = event.keyCode == 48 && event.modifierFlags.isDisjoint(with: [.control, .command, .option])
            guard event.keyCode == 53 || tab || plainTab else { return event }
            let back = event.modifierFlags.contains(.shift)
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, event.window === self.window else { return false }
                if tab {
                    // The tabs as pictures, the last used first (TabSwitcher.swift).
                    if back { self.switcherPrevious(nil) } else { self.switcherNext(nil) }
                    return true
                }
                // While a pill with buttons shows, Tab goes to it first; on
                // the pill its own keys take over (ToastHost).
                if plainTab {
                    guard let toast = self.shell.toast, !toast.actions.isEmpty, !toast.inPassing, self.shell.toastFocus == nil,
                          self.omnibox == nil, self.panelHost == nil, !self.shell.editingAddress, !self.typingInFind
                    else { return false }
                    return self.focusToast(back: back)
                }
                return self.escape()
            }
            return handled ? nil : event
        }
        // A click anywhere but the top bar ends the address being edited.
        // SwiftUI doesn't always hear that its field lost focus to the page
        // (an AppKit view), and the bar then stayed out for good.
        let clicks = NSEvent.watchLocal(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window === self.window, event.type == .leftMouseDown { self.lastPress = event.locationInWindow }
                // For the debug log: what a click reached, so that a click that did something else can be traced.
                if Debug.enabled, let self, event.window === self.window, event.type == .leftMouseDown {
                    let point = self.root.convert(event.locationInWindow, from: nil)
                    let hit = self.root.hitTest(self.root.convert(point, to: self.root.superview))
                    func name(_ view: NSView?) -> String { view.map { String(describing: type(of: $0)).prefix(48).description } ?? "nil" }
                    let inside = [("sidebar", self.sidebar), ("topBar", self.topBar), ("page", self.page)].filter { $0.1.frame.contains(point) && $0.1.alphaValue > 0.01 }.map(\.0)
                    // The views of the window under the point, the top one first, so that a click taken by something that
                    // should not take it can be named.
                    let stack = self.root.subviews.reversed().filter { $0.frame.contains(point) }.map { "\(name($0))\($0.isHidden || $0.alphaValue < 0.01 ? " (hidden)" : "")" }
                    Debug.log("click", "at (\(Int(point.x)), \(Int(point.y))) reached \(name(hit)); over \(inside.joined(separator: ", ")); panel \(self.panelHost != nil), stage \(self.stage.size != nil), full screen \(self.shell.fullScreen); stack \(stack.joined(separator: " > "))")
                }
                guard let self, event.window === self.window, self.shell.editingAddress else { return }
                let point = self.root.convert(event.locationInWindow, from: nil)
                guard !self.topBar.frame.contains(point) else { return }
                self.shell.editingAddress = false
                self.layout(animated: true)
            }
            return event
        }
        // For the debug log: a press that did not come to this app at all while a scrolling screenshot is being made (at the
        // very top of the screen, say).
        let away = NSEvent.watchGlobal(matching: [.leftMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard Debug.enabled, let self, self.scrollShot != nil, let screen = self.window?.screen else { return }
                let at = NSEvent.mouseLocation
                Debug.log("click", "went to another app: \(Int(at.x)) across, \(Int(screen.frame.maxY - at.y)) down from the top")
            }
        }
        monitors = [pointer, elsewhere, keys, clicks, away].compactMap { $0 }
    }

    /// Which of the panels over the page (the sidebar, the top bar) is where the event fell, if one is.
    func panelOver(_ event: NSEvent) -> String? {
        let point = root.convert(event.locationInWindow, from: nil)
        if sidebar.alphaValue > 0.01, sidebar.frame.contains(point) { return "sidebar" }
        if topBar.alphaValue > 0.01, topBar.frame.contains(point) { return "top bar" }
        if let host = panelHost, host.frame.contains(point) { return "panel" }
        if let host = omnibox, host.frame.contains(point) { return "address field" }
        if let host = findHost, host.frame.contains(point) { return "find bar" }
        return nil
    }

    /// Esc: the field over the page, else the address being edited.
    private func escape() -> Bool {
        if let shot = scrollShot {
            shot.cancel()
            return true
        }
        if peekView != nil {
            closePeek()
            return true
        }
        if panelHost != nil {
            closePanel()
            return true
        }
        if omnibox != nil {
            dismissOmnibox()
            return true
        }
        // From the field, and from the page too: Return or ⌘G in the field leaves the keyboard on the page (WebKit
        // selects the match), and Esc then did nothing.
        if shell.finding, typingInFind || keyboardOnPage {
            closeFind()
            return true
        }
        if shell.editingAddress {
            shell.editingAddress = false
            if let web = shell.selected?.webView { window?.makeFirstResponder(web) }
            layout(animated: true)
            return true
        }
        // The article is Backlight's own page, so Esc is Backlight's there.
        if let tab = shell.selected, tab.isReading {
            closeReader(of: tab)
            return true
        }
        return false
    }

    /// The keyboard is on the page shown (or the reader over it), not in some field of Backlight's.
    private var keyboardOnPage: Bool {
        guard let web = shownWeb, let responder = window?.firstResponder as? NSView else { return false }
        return responder === web || responder.isDescendant(of: web)
    }

    private var typingInFind: Bool {
        guard let findHost, let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: findHost)
    }

    /// The pointer moved somewhere on the screen: if it is over this window,
    /// and this is the frontmost of Backlight's browser windows there, the
    /// edges hear of it. Its own edges count as over it.
    private func pointerMoved() {
        guard let window, window.isVisible, !window.isMiniaturized, window.isOnActiveSpace else { return }
        let location = NSEvent.mouseLocation
        let over = { (frame: NSRect) in
            location.x >= frame.minX && location.x <= frame.maxX && location.y >= frame.minY && location.y <= frame.maxY
        }
        guard over(window.frame) else {
            pastLeftEdge(location)
            lastInside = nil
            return
        }
        // Which of Backlight's windows is in front there matters only when another one is over the same spot: asking the
        // window server for the order (`orderedWindows`, ~37 µs, measured) on every move of the pointer, as it was, cost
        // the main thread that much 60 to 120 times a second for the common case of a single window.
        let others = Windows.all.contains { $0 !== self && $0.window?.isVisible == true && $0.window?.isMiniaturized == false && over($0.window?.frame ?? .zero) }
        if others {
            guard NSApp.orderedWindows.first(where: { $0.windowController is BrowserWindow && $0.isVisible && over($0.frame) }) === window
            else { lastInside = nil; return }
        }
        lastInside = location
        followPointerWithEdges()
        pointer(at: root.convert(window.convertPoint(fromScreen: location), from: nil))
    }

    /// Where the pointer last was over this window, while it was the front one there.
    private var lastInside: NSPoint?
    /// How far left of the window the pointer may go with the sidebar staying out.
    private static let pastLeft: CGFloat = 160

    /// In a window (not full screen) the left edge is a line in the middle of the screen, easily gone past: the
    /// pointer leaving through it brings the sidebar out, as reaching it does, and the sidebar stays out while the
    /// pointer is a little way past it (Arc and Zen do the same).
    private func pastLeftEdge(_ location: NSPoint) {
        guard !shell.sidebarPinned, scrollShot == nil, let window else { return }
        guard isPastLeft(location) else {
            if shell.sidebarShown { linger(.side) }
            return
        }
        if let last = lastInside, last.x - window.frame.minX <= 60, NSApp.isActive, window.isKeyWindow {
            disarm(.side)
            set(.side, shown: true)
        }
        if shell.sidebarShown { stay(.side) }
    }

    private func isPastLeft(_ location: NSPoint) -> Bool {
        guard let window, !shell.fullScreen, !edgeToEdge else { return false }
        let frame = window.frame
        return location.x < frame.minX && location.x >= frame.minX - BrowserWindow.pastLeft
            && location.y >= frame.minY && location.y <= frame.maxY
    }

    private func pointer(at point: NSPoint) {
        let bounds = root.bounds
        reach(point)
        grab.follow(grab.convert(point, from: root))
        // While a scrolling screenshot is taken the bars stay away (they would come over the part chosen).
        if scrollShot != nil { return }
        if !shell.sidebarPinned {
            if point.x <= Metrics.edge, !shell.sidebarShown { arm(.side) } else { disarm(.side) }
            if shell.sidebarShown {
                if point.x > sidebar.frame.maxX + Metrics.slack { linger(.side) } else { stay(.side) }
            }
        }
        if !shell.topBarKept, !shell.sidebarOnly {
            if bounds.maxY - point.y <= topReach, !shell.topBarShown { arm(.top) } else { disarm(.top) }
            if shell.topBarShown {
                if point.y < topBar.frame.minY - Metrics.slack { linger(.top) } else { stay(.top) }
            }
        }
    }

    /// The menu bar is down over the strip beside the notch: the top bar
    /// makes way, below it.
    private var menuBarDown = false
    private var menuBarWatch: Timer?
    /// A menu of the menu bar is open (NSMenu tracking): the bar stays while the pointer is down in the menu.
    private var menuOpen = false
    /// The menu bar has been down since the top bar came out: once it has
    /// gone back up, the top bar, back beside the notch, stays a little
    /// longer after the pointer leaves it, to be reached again.
    private var menuBarWasDown = false

    /// In Backlight's own full screen: once the pointer is against the top
    /// edge, the menu bar is watched until it has gone again.
    private func reach(_ point: NSPoint) {
        guard edgeToEdge, NSApp.isActive, root.bounds.maxY - point.y <= 1 else { return }
        watchMenuBar()
    }

    private func watchMenuBar() {
        guard menuBarWatch == nil else { return }
        menuBarWatch = Timer.kept(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.menuBarMoved() }
        }
    }

    /// Full screen begun, ended, or the window back in front: nothing is
    /// down, nothing watched.
    private func resetMenuBar() {
        menuBarWatch?.invalidate()
        menuBarWatch = nil
        edgesAuto = false
        coverTimer?.invalidate()
        coverTimer = nil
        dockHeld = false
        edgeSince = nil
        heldUntil = .distantPast
        heldTimer?.invalidate()
        heldTimer = nil
        dockEdge = UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") ?? "bottom"
        menuBarDown = false
        menuBarWasDown = false
        hideRowCover()
        settleLevel()
    }

    /// Checked while the pointer is at the top or the menu bar down: macOS
    /// says nothing when it comes down or goes up. `menuBarVisible()` turns
    /// false as soon as the pointer leaves it, though it stays down a while
    /// longer (measured), so its window is looked at instead: the Window
    /// Server's, at the main menu's level, more than half of it on the screen.
    /// Once it is up and the pointer is well away, nothing is watched.
    private func menuBarMoved() {
        guard let screen = window?.screen else { return }
        let level = Int(CGWindowLevelForKey(.mainMenuWindow))
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        // Quartz measures down from the top of the first screen.
        let screenTop = (NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY) - screen.frame.maxY
        // On the anchor's desktop the menu bar's window stays at the top, shown or not (measured: y 0, alpha 1 both
        // ways), so it says nothing: there the bar counts as down while the pointer is in its row, or a menu of it is open.
        let row = screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : (NSApp.mainMenu?.menuBarHeight ?? 24)
        let down = anchor != nil ? (menuOpen || (edgesAuto && NSEvent.mouseLocation.y >= screen.frame.maxY - row - 6)) : windows.contains { info in
            guard info[kCGWindowOwnerName as String] as? String == "Window Server",
                  info[kCGWindowLayer as String] as? Int == level,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"], let height = bounds["Height"], height > 0,
                  x >= screen.frame.minX - 1, x < screen.frame.maxX, y < screenTop + height
            else { return false }
            return y > screenTop - height / 2
        }
        if down != menuBarDown {
            menuBarDown = down
            if down { menuBarWasDown = true }
            Debug.log("edges", "menu bar \(down ? "down" : "up")")
            layout(animated: true)
            if !down { followPointerWithEdges() }
        }
        if !down, NSEvent.mouseLocation.y < screen.frame.maxY - menuBarAllowance - 40 {
            menuBarWatch?.invalidate()
            menuBarWatch = nil
            followPointerWithEdges()
        }
    }

    private func pointerLeft() {
        grab.follow(nil)
        if shell.sidebarShown { linger(.side) }
        // In full screen the pointer leaves for the menu bar above the bar;
        // the bar stays for it to come back down.
        if shell.topBarShown, !overMenuBar { linger(.top) }
    }

    private var overMenuBar: Bool {
        guard shell.fullScreen, let screen = window?.screen else { return false }
        return NSEvent.mouseLocation.y >= screen.frame.maxY - menuBarAllowance - Metrics.edge
    }

    /// The pointer reached an edge: the panel comes out if it rests there.
    private func arm(_ edge: Edge) {
        guard revealing[edge] == nil else { return }
        revealing[edge] = Timer.kept(withTimeInterval: Motion.dwell, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.revealing[edge] = nil
                guard self.atEdge(edge) else { return }
                self.set(edge, shown: true)
            }
        }
    }

    private func disarm(_ edge: Edge) {
        revealing.removeValue(forKey: edge)?.invalidate()
    }

    /// The pointer wandered off a panel: it goes unless it comes back.
    private func linger(_ edge: Edge) {
        guard hiding[edge] == nil else { return }
        let wait = edge == .top && menuBarWasDown ? Motion.afterMenuBar : Motion.linger
        hiding[edge] = Timer.kept(withTimeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.hiding[edge] = nil
                guard !self.kept(edge) else { return }
                self.set(edge, shown: false)
            }
        }
    }

    private func stay(_ edge: Edge) {
        hiding.removeValue(forKey: edge)?.invalidate()
    }

    private func atEdge(_ edge: Edge) -> Bool {
        guard let window else { return false }
        let point = root.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        switch edge {
        case .side: return point.x <= Metrics.edge && root.bounds.contains(point)
        case .top: return root.bounds.maxY - point.y <= max(topReach, menuBarAllowance) && point.x >= 0 && point.x <= root.bounds.maxX
        }
    }

    /// Whether a panel has reason to stay although the pointer left it.
    private func kept(_ edge: Edge) -> Bool {
        guard let window else { return false }
        let point = root.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let inside = root.bounds.contains(point)
        switch edge {
        case .side: return (inside && point.x <= sidebar.frame.maxX + Metrics.slack) || isPastLeft(NSEvent.mouseLocation)
        case .top: return shell.editingAddress || (inside && point.y >= topBar.frame.minY - Metrics.slack)
        }
    }

    private func set(_ edge: Edge, shown: Bool) {
        switch edge {
        case .side:
            guard shell.sidebarShown != shown else { return }
            shell.sidebarShown = shown
        case .top:
            guard shell.topBarShown != shown else { return }
            shell.topBarShown = shown
            if !shown { menuBarWasDown = false }
        }
        layout(animated: true)
    }

    // MARK: - tabs

    func insert(_ tab: Tab, after opener: Tab?, select: Bool) {
        insert(tab, after: opener, select: select, atTop: false)
    }

    /// Whether the tab is one of those looked at in this window.
    func shows(_ tab: Tab) -> Bool {
        tab === shell.selected || shell.split?.contains(tab) == true || tab === shell.popout?.tab
    }

    /// At the end of a profile's tabs, whether it is the one shown or not.
    func insert(_ tab: Tab, in profile: Profile) {
        guard profile !== shell.profile else { return insert(tab, after: nil, select: false) }
        tab.host = self
        tab.profile = profile
        let parked = shell.parked[profile.id] ?? ParkedTabs(tabs: [], selected: nil)
        parked.tabs.append(tab)
        shell.parked[profile.id] = parked
        Session.touch()
    }

    func insert(_ tab: Tab, after opener: Tab?, select: Bool, atTop: Bool) {
        tab.host = self
        // Opened from a page of a profile that isn't shown (an agent works there): it is that profile's, with its cookies,
        // and stays with its tabs. Among those shown it said it was of the profile shown, and was signed in to nothing.
        if let opener, !shell.tabs.contains(opener), let home = shell.parked.values.first(where: { $0.tabs.contains(opener) }) {
            tab.profile = opener.profile
            tab.opener = opener
            if let group = opener.group, tab.group == nil, !tab.isPrivate { tab.group = group }
            var index = (home.tabs.firstIndex { $0 === opener } ?? home.tabs.count - 1) + 1
            while index < home.tabs.count, home.tabs[index].opener === opener { index += 1 }
            home.tabs.insert(tab, at: index)
            return Session.touch()
        }
        tab.profile = shell.profile
        tab.opener = opener
        if let opener, let at = shell.tabs.firstIndex(of: opener) {
            // After the opener and whatever it already opened, in order.
            var index = at + 1
            while index < shell.tabs.count, shell.tabs[index].opener === opener { index += 1 }
            shell.tabs.insert(tab, at: index)
        } else if atTop {
            // First of the tabs in the list; the pinned ones are tiles above it.
            shell.tabs.insert(tab, at: shell.tabs.firstIndex { !$0.pinned } ?? shell.tabs.count)
        } else {
            shell.tabs.append(tab)
        }
        if let group = opener?.group, tab.group == nil, !tab.isPrivate { tab.group = group }
        Extensions.shared.opened(tab)
        if select { self.select(tab) }
        Session.touch()
    }

    func open(_ url: URL, from tab: Tab?, select: Bool) {
        let new = Tab(privately: tab?.isPrivate ?? false, opening: url)
        insert(new, after: tab, select: select)
        // Opened behind: it loads in its turn (LoadTurns).
        if select { new.load(url) } else { LoadTurns.ask(new) { [weak new] in new?.load(url) } }
    }

    /// A link opened in a private tab, beside the one it came from.
    func openPrivately(_ url: URL) {
        let new = Tab(privately: true, opening: url)
        insert(new, after: shell.selected, select: true)
        new.load(url)
    }

    /// Opens a link from outside (another app, the Dock, the menu bar). The
    /// field a new window opens with goes: the link is what was wanted, and
    /// the field stayed over its page.
    func open(_ url: URL, select: Bool) {
        if select, omnibox != nil { dismissOmnibox() }
        open(url, from: nil, select: select)
    }

    /// The window and the tab in front, the app too.
    func show(_ tab: Tab) {
        // Asked from Picture in Picture's own window, which belongs to
        // another process: macOS lets that request for activation go
        // unanswered, and the window stayed on its desktop. Opening the app
        // through Launch Services brings it forward, desktop and all, as
        // clicking it in the Dock would.
        NSApp.activate()
        let open = NSWorkspace.OpenConfiguration()
        open.activates = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: open)
        window?.makeKeyAndOrderFront(nil)
        if !shell.tabs.contains(tab) { switchProfile(to: tab.profile) }
        if tab !== shell.selected { select(tab) }
    }

    /// A tab not shown whose video came back from Picture in Picture: its
    /// page leaves the window as any other tab's does.
    func leftPictureInPicture(_ tab: Tab) {
        guard tab !== shell.selected, let web = tab.webView, web.superview === page, !tab.isWorkedIn else { return }
        if Sleep.keepsAwake(tab.url) { web.isHidden = true } else { web.removeFromSuperview() }
    }

    // MARK: - the agent (Agent.swift)

    /// A tab the agent works in while another is shown: its page woken, made if
    /// it had been let go, and hung backstage (AgentBackstage.swift), out of
    /// every screen, where it goes on running, can be pictured, clicked and
    /// hovered, and counts as focused, the person's window untouched.
    func keepRunning(_ tab: Tab) {
        guard shell.allTabs.contains(tab) else { return }
        Freeze.thaw(tab)
        let web = tab.makeWebView()
        PiP.keepAwake(web, true, for: "agent")
        // Shown: the one selected, and the other half of a split, which went blank when it was hung backstage.
        guard tab !== shell.selected, shell.split?.contains(tab) != true else { return }
        // A page kept in the window for its sound or its call (Sleep.keepsAwake) is moved backstage too while
        // the agent works in it: it plays on there; letRest puts it back.
        AgentBackstage.hang(web, sized: page.bounds.size)
    }

    /// The agent has let the tab go: its page leaves the window as any other's does.
    func letRest(_ tab: Tab) {
        guard let web = tab.webView else { return }
        PiP.keepAwake(web, false, for: "agent")
        // Hung backstage: back where any page not shown is.
        if tab !== shell.selected, AgentBackstage.holds(web) {
            AgentBackstage.release(web)
            if Sleep.keepsAwake(tab.url) || PiP.holds(tab) || tab.onCall {
                web.frame = page.bounds
                web.autoresizingMask = [.width, .height]
                page.addSubview(web, positioned: .below, relativeTo: nil)
            }
        }
        guard tab !== shell.selected, web.superview === page, !PiP.holds(tab) else {
            if tab !== shell.selected, web.superview == nil, !PiP.holds(tab) { Sleep.freezeIfIdle(tab) }
            return
        }
        if Sleep.keepsAwake(tab.url) {
            web.isHidden = true
        } else {
            web.removeFromSuperview()
            Sleep.freezeIfIdle(tab)
        }
    }

    /// The pill at the bottom of the page and the agent's pointer over it, there while the tab shown is one the
    /// agent works in.
    func agentChanged() {
        // Shown while the agent is at work in the tab shown, and for a moment once it has finished.
        let presence = shell.selected.flatMap { AgentAccess.shared.presence[$0.id] }
        agentFrame?.show(shell.selected)
        if presence != nil, agentFrame == nil {
            let cursor = AgentCursorView(frame: page.frame)
            root.addSubview(cursor, positioned: .above, relativeTo: page)
            agentCursor = cursor
            let host = AgentFrameHost(tab: shell.selected)
            host.frame = page.frame
            root.addSubview(host, positioned: .above, relativeTo: cursor)
            agentFrame = host
        } else if presence == nil, let host = agentFrame {
            host.removeFromSuperview()
            agentFrame = nil
            agentCursor?.removeFromSuperview()
            agentCursor = nil
        }
        agentCursor?.setFinished(presence == .finished)
    }

    /// What the agent did in a page, drawn over it when it is the page shown here.
    func agentGestures(_ gestures: [AgentGesture], in web: WKWebView) {
        guard let agentCursor, !web.isHidden, web.isDescendant(of: page) else { return }
        agentCursor.play(gestures, from: web)
    }

    /// What `select` notes about a tab coming to the front.
    func recordSeen(_ tab: Tab) {
        noteRecent(tab)
        tab.lastSeen = Date()
    }

    /// The tab put last in the order the tabs were looked at in (a hundred are kept).
    private func noteRecent(_ tab: Tab) {
        recent.removeAll { $0 == tab.id }
        recent.append(tab.id)
        if recent.count > 100 { recent.removeFirst(recent.count - 100) }
    }

    func select(_ tab: Tab?) {
        guard let window else { return }
        if let tab { LoadTurns.now(tab) }
        defer { handOff() }
        // Going to another tab puts a peek away (keeping one has let go of it first).
        closePeek()
        // Split view: the other half is the same page shown; any other tab ends it.
        if let split = shell.split {
            if let tab, split.contains(tab) { return focusSplit(on: tab) }
            endSplit()
        }
        let previous = shell.selected
        defer { if previous !== tab { Extensions.shared.activated(tab, previous: previous) } }
        if let current = shell.selected, current !== tab {
            // The page under a reader is hidden; it is shown for its picture to be taken.
            if current.isReading { current.webView?.isHidden = false }
            // A video playing in it goes into Picture in Picture (PiP.swift); not in a tab being closed: on its way
            // there the video went on playing for a couple of seconds after the tab was gone (reported, Instagram).
            if current !== closing { PiP.follow(current) }
            // Out of the window, WebKit freezes the page (see Sleep.swift); a
            // site kept awake, or one whose video is in Picture in Picture,
            // stays in it, hidden, and is only throttled. The page leaves once
            // its picture is taken, under the new one.
            let web = current.webView
            current.leavingScreen { [weak self, weak current] in
                guard let self, let current, let web, current !== self.shell.selected, current.webView === web else { return }
                // The agent works in it: backstage, where it goes on, focused (AgentBackstage.swift); and once
                // it is there, it is the agent's to keep, whatever its tab does.
                if current.isWorkedIn, !PiP.holds(current) {
                    AgentBackstage.hang(web, sized: self.page.bounds.size)
                    return
                }
                if AgentBackstage.holds(web) { return }
                if PiP.holds(current) || current.isWorkedIn || current.onCall {
                    // Its video is in Picture in Picture, or the agent works in
                    // it: behind the one shown, not hidden, so the page goes
                    // on (see PiP.keepAwake).
                    self.page.addSubview(web, positioned: .below, relativeTo: nil)
                } else if Sleep.keepsAwake(current.url) {
                    web.isHidden = true
                } else {
                    web.removeFromSuperview()
                    Sleep.freezeIfIdle(current)
                }
            }
        }
        shell.selected = tab
        // Each tab has its own frame, or none.
        syncStage()
        settleGround()
        if let tab { noteRecent(tab) }
        agentChanged()
        cover?.removeFromSuperview()
        cover = nil
        // A reader belongs to its tab's page: the one shown puts its own back below.
        for view in page.subviews where view is ReaderView { view.removeFromSuperview() }
        guard let tab else {
            empty.isHidden = false
            window.title = "Backlight"
            return
        }
        PiP.bringBack(tab)
        empty.isHidden = true
        // Woken first: a frozen page whose process ended is let go here, and
        // a new view made for it below.
        Freeze.thaw(tab)
        let wasUnloaded = tab.isUnloaded
        let web = tab.makeWebView()
        web.isHidden = false
        if web.fullscreenState != .notInFullscreen, web.superview !== page {
        } else if web.superview !== page {
            web.frame = page.bounds
            web.autoresizingMask = [.width, .height]
            page.addSubview(web)
        } else {
            page.addSubview(web, positioned: .above, relativeTo: nil)
        }
        // An unloaded page loads again under a picture of how it was left.
        if wasUnloaded, let data = tab.snapshot, let picture = NSImage(data: data) {
            let view = NSImageView(image: picture)
            view.imageScaling = .scaleAxesIndependently
            view.frame = page.bounds
            view.autoresizingMask = [.width, .height]
            page.addSubview(view, positioned: .above, relativeTo: web)
            cover = view
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak view] in
                if let view, self?.cover === view { self?.uncover() }
            }
        }
        applyStageZoom()
        tab.lastSeen = Date()
        Session.touch()
        window.title = tab.name
        tab.refreshAudio()
        let reading = tab.readerState.view
        if let reading {
            reading.frame = page.bounds
            page.addSubview(reading, positioned: .above, relativeTo: nil)
            reading.apply()
            web.isHidden = true
        } else {
            tab.probeReader()
        }
        if omnibox == nil { window.makeFirstResponder(reading?.web ?? web) }
        // What is being looked for is looked for in the page now shown.
        if shell.finding, previous !== tab {
            finder.clear(previous?.readerState.view?.web ?? previous?.webView)
            finder.search(shell.find.text, in: reading?.web ?? web)
        }
    }

    /// The page under the picture has drawn itself.
    func painted(_ tab: Tab) {
        if tab === shell.selected, cover != nil { uncover() }
    }

    private func uncover() {
        guard let view = cover else { return }
        cover = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Motion.reveal
            view.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { view.removeFromSuperview() }
        }
    }

    func setPinned(_ tab: Tab, _ pinned: Bool) {
        guard tab.pinned != pinned, let index = shell.tabs.firstIndex(of: tab) else { return }
        shell.tabs.remove(at: index)
        tab.pinned = pinned
        if pinned { tab.group = nil }
        // Pinned tabs come first; a tab pinned goes to the end of them, one
        // unpinned to the start of the rest.
        let boundary = shell.tabs.firstIndex { !$0.pinned } ?? shell.tabs.count
        shell.tabs.insert(tab, at: boundary)
        Session.touch()
    }

    /// Unload now, from the sidebar's menu; asked first when something typed would go with it, as the unloading by itself
    /// never takes that.
    func unload(_ tab: Tab) {
        guard tab !== shell.selected else { return }
        tab.askTyped { [weak self, weak tab] typed in
            guard let self, let tab, tab !== self.shell.selected else { return }
            guard typed else { return tab.unload() }
            self.say("\(tab.name) holds something typed and not sent", actions: [
                Toast.Action(title: "Unload Anyway", symbol: "moon.zzz", help: "What was typed there is lost", label: "Unload the tab anyway") { [weak self, weak tab] in
                    if let tab, tab !== self?.shell.selected { tab.unload() }
                }
            ])
        }
    }

    /// The tabs in the order they were last shown, the latest last.
    private var recent: [UUID] = []

    /// Where to go when the tab shown leaves: the one that was shown before
    /// it, not the one beside it; the one beside it only if none was.
    private func tabAfterLeaving(_ tab: Tab, at index: Int) -> Tab? {
        recent.removeAll { $0 == tab.id }
        for id in recent.reversed() {
            if let back = shell.tabs.first(where: { $0.id == id }) { return back }
        }
        return shell.tabs.indices.contains(index) ? shell.tabs[index] : shell.tabs.last
    }

    /// The tab being closed while the next one is chosen.
    private weak var closing: Tab?

    func close(_ tab: Tab) {
        // The popup of an extension asked to close itself (window.close()).
        if tab === shell.popout?.tab { return closePopout() }
        // A tab of a profile that isn't shown (the agent's reach): gone from where it is parked.
        if !shell.tabs.contains(tab), let parked = shell.parked.values.first(where: { $0.tabs.contains(tab) }) {
            parked.tabs.removeAll { $0 === tab }
            if parked.selected === tab { parked.selected = parked.tabs.last }
            Extensions.shared.closed(tab)
            tab.discard()
            Session.touch()
            return
        }
        guard let index = shell.tabs.firstIndex(of: tab) else { return }
        // Before anything takes the page out of the window (Tab.silence).
        tab.silence()
        if shell.split?.contains(tab) == true { endSplit() }
        PiP.forget(tab)
        Extensions.shared.closed(tab)
        Closed.add(tab)
        shell.tabs.remove(at: index)
        if shell.selected === tab {
            closing = tab
            defer { closing = nil }
            select(tabAfterLeaving(tab, at: index))
        } else {
            recent.removeAll { $0 == tab.id }
        }
        tab.discard()
        Session.touch()
    }

    /// Puts a tab away in the archive, from where it comes back as it was.
    func archive(_ tab: Tab) {
        guard !tab.isPrivate, tab.profile.isMain, let index = shell.tabs.firstIndex(of: tab) else { return }
        Archive.shared.add(tab)
        shell.tabs.remove(at: index)
        if shell.selected === tab {
            closing = tab
            defer { closing = nil }
            select(tabAfterLeaving(tab, at: index))
        } else {
            recent.removeAll { $0 == tab.id }
        }
        tab.discard()
        Session.touch()
    }

    func restoreArchived(_ id: UUID) {
        closePanel()
        guard let saved = Archive.shared.take(id) else { return }
        insert(Tab(restoring: saved), after: nil, select: true)
    }

    /// Takes a tab out of this window without closing it, to go to another.
    func detach(_ tab: Tab) {
        guard let index = shell.tabs.firstIndex(of: tab) else { return }
        shell.tabs.remove(at: index)
        if shell.selected === tab {
            tab.webView?.removeFromSuperview()
            shell.selected = nil
            select(tabAfterLeaving(tab, at: index))
        }
        tab.webView?.removeFromSuperview()
        Session.touch()
    }

    /// A tab from the new-tab field's list, in whichever window it is.
    func switchTo(_ tab: Tab) {
        dismissOmnibox()
        guard let owner = Windows.all.first(where: { $0.shell.tabs.contains(tab) }) else { return }
        owner.select(tab)
        owner.window?.makeKeyAndOrderFront(nil)
    }

    /// The window's title is the page's, for the Window menu and Mission Control.
    func retitled(_ tab: Tab) {
        if tab === shell.selected { window?.title = tab.name; handOff() }
    }

    /// A pinned tile dropped on another: it goes before that one.
    func movePinned(_ id: UUID, before target: Tab) {
        guard let moving = shell.tabs.first(where: { $0.id == id }), moving !== target, moving.pinned else { return }
        shell.tabs.removeAll { $0 === moving }
        let index = shell.tabs.firstIndex(of: target) ?? 0
        shell.tabs.insert(moving, at: index)
        Session.touch()
    }

    /// A drag within the pinned tabs or within the rest; `pinned` says which,
    /// and the offsets are within that group.
    func move(from source: IndexSet, to destination: Int, pinned: Bool) {
        var group = shell.tabs.filter { $0.pinned == pinned }
        group.move(fromOffsets: source, toOffset: destination)
        let other = shell.tabs.filter { $0.pinned != pinned }
        shell.tabs = pinned ? group + other : other + group
        Session.touch()
    }

    // MARK: - the address field

    /// The field in the middle of the window, over the page. A tab is made
    /// only once something is typed and Return pressed.
    func ask(_ ask: Ask, atTop: Bool = false) {
        shell.asking = ask
        newTabAtTop = atTop
        if omnibox == nil {
            let host = hosting(OmniboxView(shell: shell, window: self), solid: true)
            // Beside the field, the field goes, whether SwiftUI's own tap did it or not: once, every tap in it had
            // stopped coming through (its suggestions too; the field itself, AppKit's, still took clicks), and the
            // field over the whole window could not be clicked away (reported). Looked at once SwiftUI has done.
            // Where it was pressed comes from the window's own watch of presses (watchPointer): the host does not
            // see a press SwiftUI takes.
            (host as? SolidHost<OmniboxView>)?.onClick = { [weak self, weak host] in
                DispatchQueue.main.async {
                    guard let self, let host, self.omnibox === host, let pressed = self.lastPress,
                          !self.omniboxCard.insetBy(dx: -4, dy: -4).contains(host.convert(pressed, from: nil)) else { return }
                    Debug.log("click", "beside the address field, not taken by SwiftUI: closed here")
                    self.dismissOmnibox()
                }
            }
            host.frame = root.bounds
            root.addSubview(host, positioned: .above, relativeTo: nil)
            omnibox = host
        }
        window?.makeKeyAndOrderFront(nil)
    }

    /// The tab being asked for goes above the others, not below them: asked
    /// for with the sidebar's New Tab row at the top of the list.
    private var newTabAtTop = false
    /// The tab being asked for goes right under this one (a tab's menu, New Tab Below).
    private weak var newTabBelow: Tab?

    /// The address field, for a tab that will sit right under this one (in its group, if it is in one).
    func askNewTab(below tab: Tab) {
        if tab.pinned { ask(.newTab(privately: false), atTop: true); return }
        ask(.newTab(privately: tab.isPrivate))
        newTabBelow = tab
    }
    /// The new tab the omnibox is about to make joins this group (see Groups.swift).
    var pendingGroup: TabGroup?
    /// A link's page peeked at over the one shown (Peek.swift), and the tab it was opened from.
    var peekView: PeekView?
    /// A scrolling screenshot being taken (ScrollShot.swift).
    var scrollShot: ScrollShot?
    weak var peekOpener: Tab?

    /// Where the address field's card is, in its host's coordinates (OmniboxView).
    var omniboxCard = CGRect.zero
    /// Where the last press in this window was, in its coordinates.
    private var lastPress: NSPoint?

    func dismissOmnibox() {
        omnibox?.removeFromSuperview()
        omnibox = nil
        shell.asking = nil
        newTabAtTop = false
        newTabBelow = nil
        pendingGroup = nil
        if let web = shell.selected?.webView { window?.makeFirstResponder(web) }
    }

    func commit(_ typed: String, keywords: Bool = true) {
        guard let url = Address.resolve(typed, keywords: keywords) else { return }
        if shell.asking == .address, let tab = shell.selected {
            dismissOmnibox()
            tab.load(url)
            return
        }
        let privately = if case .newTab(let p)? = shell.asking { p } else { false }
        let atTop = newTabAtTop
        let group = pendingGroup
        let below = newTabBelow
        dismissOmnibox()
        let tab = Tab(privately: privately)
        if let below, let at = shell.tabs.firstIndex(of: below) {
            // Right under it, not after what it opened: where it was asked for.
            tab.host = self
            tab.profile = shell.profile
            if !privately { tab.group = below.group }
            shell.tabs.insert(tab, at: at + 1)
            Extensions.shared.opened(tab)
            select(tab)
            Session.touch()
        } else {
            insert(tab, after: nil, select: true, atTop: atTop)
        }
        if let group, !privately { add(tab, to: group) }
        tab.load(url)
    }

    /// Return in the top bar's address field: this tab goes there.
    func go(_ typed: String) {
        shell.editingAddress = false
        layout(animated: true)
        guard let url = Address.resolve(typed, keywords: true) else { return }
        if let tab = shell.selected { tab.load(url) } else { open(url, from: nil, select: true) }
        if let web = shell.selected?.webView { window?.makeFirstResponder(web) }
    }

    // MARK: - extensions

    /// The extension popup last put up.
    private weak var extensionPopup: NSPopover?
    /// What extensions are given for this window (ExtensionStand).
    private var standing: (any WKWebExtensionWindow)?
    var stand: any WKWebExtensionWindow {
        if let standing { return standing }
        let made = WindowStand()
        made.target = self
        standing = made
        return made
    }

    /// The layout changed in Settings: the top bar, or everything in the
    /// sidebar.
    func setSidebarOnly(_ only: Bool) {
        shell.sidebarOnly = only
        shell.topBarShown = false
        shell.editingAddress = false
        layout(animated: true)
    }

    /// An extension's popup, under its button (beside it, in the sidebar);
    /// the bar it is in stays out while it is open.
    func present(_ popover: NSPopover, for context: WKWebExtensionContext) {
        // What it copies is private to the agent (ClipboardGuard), counted from now until it closes.
        ClipboardGuard.watch(popover)
        extensionPopup = popover
        if shell.sidebarOnly {
            window?.makeKeyAndOrderFront(nil)
            return presentFromMenu(popover)
        }
        shell.popupOpen = true
        layout(animated: true)
        window?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.reveal) { [weak self] in
            guard let self else { return }
            let side = self.shell.sidebarOnly
            let bar: NSView = side ? self.sidebar : self.topBar
            var rect = self.shell.extensionButtons[context.uniqueIdentifier]
                ?? NSRect(x: bar.bounds.maxX - 60, y: 6, width: 28, height: 28)
            if !bar.isFlipped { rect.origin.y = bar.bounds.height - rect.maxY }
            // In the sidebar, out past its edge, level with the button.
            if side { rect = NSRect(x: bar.bounds.maxX - 1, y: rect.minY, width: 1, height: rect.height) }
            popover.behavior = .transient
            popover.show(relativeTo: rect, of: bar, preferredEdge: side ? .maxX : bar.isFlipped ? .maxY : .minY)
            Debug.log("extension", "popup on screen: \(popover.isShown), size \(Int(popover.contentSize.width))×\(Int(popover.contentSize.height))")
            if let old = self.popupWatch { NotificationCenter.default.unwatch(old) }
            self.popupWatch = NotificationCenter.default.watch(forName: NSPopover.didCloseNotification, object: popover, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    Debug.log("extension", "popup closed")
                    if let watch = self.popupWatch { NotificationCenter.default.unwatch(watch) }
                    self.popupWatch = nil
                    self.shell.popupOpen = false
                    self.layout(animated: true)
                }
            }
        }
    }

    // MARK: - panels

    func showPanel(_ panel: Panel) {
        if omnibox != nil { dismissOmnibox() }
        if shell.panel == panel, panelHost != nil { return closePanel() }
        if shell.panel == .popout, panel != .popout { endPopout() }
        shell.panel = panel
        panelHost?.removeFromSuperview()
        let host = hosting(PanelView(shell: shell, window: self), solid: true)
        host.frame = root.bounds
        root.addSubview(host, positioned: .above, relativeTo: nil)
        panelHost = host
        window?.makeKeyAndOrderFront(nil)
    }

    /// In front and the desktop it is on shown. On another desktop, ordering it front left the person where they were
    /// with the app active and nothing to see (a link from another app seemed not to open, reported); there it is
    /// shown again through activation, which takes macOS to the desktop of the app's key window. In Backlight's own
    /// full screen that desktop is the anchor's, whose window is the one macOS goes to.
    func bringToFront() {
        guard let window else { return }
        window.makeKeyAndOrderFront(nil)
        guard !window.isOnActiveSpace else { return }
        anchor?.orderFront()
        window.makeKeyAndOrderFront(nil)
        NSApp.deactivate()
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }

    func closePanel() {
        if shell.panel == .popout { endPopout() }
        panelHost?.removeFromSuperview()
        panelHost = nil
        shell.panel = nil
        if let web = shell.selected?.webView { window?.makeFirstResponder(web) }
    }

    func openFromPanel(_ url: URL) {
        closePanel()
        open(url, from: nil, select: true)
    }

    @objc func clearHistory(_ sender: Any?) { confirmClearHistory() }

    func confirmClearHistory() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Clear all history?"
        alert.informativeText = "Every page in History is forgotten. Open tabs, bookmarks and website data stay."
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { answer in
            if answer == .alertFirstButtonReturn { History.shared.clear() }
        }
    }

    /// `lasting`: up until it is put away or answered (a page that isn't answering, an extension recording).
    func say(_ message: String, actions: [Toast.Action] = [], lasting: Bool = false, inPassing: Bool = false) {
        if toastView?.window?.firstResponder === toastView { giveBackKeyboard() }
        shell.toastFocus = nil
        toastHovering = false
        shell.toast = Toast(text: message, actions: actions, inPassing: inPassing)
        if toastView == nil {
            let host = ToastHost(rootView: ToastView(shell: shell, window: self))
            host.sizingOptions = []
            host.safeAreaRegions = []
            root.addSubview(host, positioned: .above, relativeTo: nil)
            toastView = host
            layout(animated: false)
        }
        if lasting {
            toastTimer.fireDate = .distantFuture
        } else if actions.isEmpty {
            toastTimer.fireDate = Date(timeIntervalSinceNow: 1.4)
        } else {
            // Room to reach for it.
            toastTimer.fireDate = Date(timeIntervalSinceNow: 4)
        }
    }

    /// The one timer that puts the toast away: each toast, and the pointer
    /// or keyboard leaving a pill, moves it on; while either is on the pill
    /// it waits. It is never left running with nothing to put away.
    private lazy var toastTimer: Timer = {
        // Putting the toast away sets it to the distant future again.
        let timer = Timer(timeInterval: 1e9, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissToast() }
        }
        timer.fireDate = .distantFuture
        RunLoop.main.add(Hooks.keep(timer), forMode: .common)
        return timer
    }()
    private var toastHovering = false

    func dismissToast() {
        if toastView?.window?.firstResponder === toastView { giveBackKeyboard() }
        shell.toastFocus = nil
        toastHovering = false
        shell.toast = nil
        toastTimer.fireDate = .distantFuture
    }

    /// The pointer came onto the pill or left it.
    func toastHovered(_ over: Bool) {
        guard shell.toast?.actions.isEmpty == false else { return }
        toastHovering = over
        holdToast()
    }

    /// Held while the pointer or the keyboard is on the pill, gone soon
    /// after both have left it.
    private func holdToast() {
        toastTimer.fireDate = toastHovering || shell.toastFocus != nil ? .distantFuture : Date(timeIntervalSinceNow: 1.5)
    }

    func runToastAction(_ index: Int) {
        guard let actions = shell.toast?.actions, actions.indices.contains(index) else { return }
        dismissToast()
        actions[index].run()
    }

    /// Tab from the page: to the pill's first button (Shift-Tab, its last).
    private func focusToast(back: Bool) -> Bool {
        guard let toastView, let count = shell.toast?.actions.count, count > 0,
              window?.makeFirstResponder(toastView) == true else { return false }
        shell.toastFocus = back ? count - 1 : 0
        holdToast()
        return true
    }

    /// Keys while the keyboard is on the pill (ToastHost): Tab and the arrows
    /// walk its buttons, Tab past either end goes back to the page, Return or
    /// Space presses one, Esc puts the pill away.
    func toastKey(_ event: NSEvent) -> Bool {
        guard let count = shell.toast?.actions.count, count > 0, let focus = shell.toastFocus else { return false }
        let back = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 48: // Tab
            let next = focus + (back ? -1 : 1)
            if next < 0 || next >= count {
                giveBackKeyboard()
                holdToast()
            } else {
                shell.toastFocus = next
            }
        case 123: shell.toastFocus = max(0, focus - 1)
        case 124: shell.toastFocus = min(count - 1, focus + 1)
        case 36, 76, 49: runToastAction(focus) // Return, Enter, Space
        case 53: dismissToast()
        default:
            // 1, 2, 3…: the button of that number.
            guard let digit = event.charactersIgnoringModifiers.flatMap(Int.init), digit >= 1, digit <= count else { return false }
            runToastAction(digit - 1)
        }
        return true
    }

    /// The keyboard leaves the pill for the page.
    private func giveBackKeyboard() {
        shell.toastFocus = nil
        window?.makeFirstResponder(shell.selected?.webView ?? root)
    }

    /// The keyboard left the pill some other way (a click elsewhere).
    func toastLostKeyboard() {
        guard shell.toastFocus != nil else { return }
        shell.toastFocus = nil
        holdToast()
    }

    /// Where the pill is, for what opens from it: the toast's host and the
    /// pill's rect in it.
    var toastAnchor: (view: NSView, rect: NSRect)? {
        guard let toastView, !shell.toastPill.isEmpty else { return nil }
        var rect = shell.toastPill
        if !toastView.isFlipped { rect.origin.y = toastView.bounds.height - rect.maxY }
        return (toastView, rect)
    }

    /// An extension's popup in the sidebar-only layout, chosen from the
    /// Extensions menu: at the top of the window, under where it was
    /// chosen (below the strip beside the notch in Backlight's own full
    /// screen).
    private func presentFromMenu(_ popover: NSPopover) {
        let bounds = root.bounds
        let chosen = ExtensionsMenu.chosenAt.map { $0.x - (window?.frame.minX ?? 0) } ?? bounds.maxX - 200
        let x = min(max(chosen, 24), bounds.maxX - 24)
        let top = edgeToEdge ? menuBarAllowance : 0
        let y = root.isFlipped ? top + 1 : bounds.maxY - top - 2
        popover.behavior = .transient
        popover.show(relativeTo: NSRect(x: x, y: y, width: 1, height: 1), of: root, preferredEdge: root.isFlipped ? .maxY : .minY)
        Debug.log("extension", "popup on screen under the Extensions menu: \(popover.isShown)")
    }

    // MARK: - finding in the page (Find.swift)

    @objc func findInPage(_ sender: Any?) {
        guard let web = shownWeb else { return }
        shell.finding = true
        if findHost == nil {
            let host = hosting(FindBarView(state: shell.find, window: self), solid: true)
            root.addSubview(host, positioned: .above, relativeTo: page)
            // The shield was put below the host as it came in at the top; the host was then moved to just above the
            // page, and the shield stayed at the top, over the field and its buttons: none of them could be clicked.
            (host as? SolidHost<FindBarView>)?.placeShield()
            findHost = host
            layout(animated: false)
        }
        window?.makeKeyAndOrderFront(nil)
        shell.find.focus += 1
        // What was looked for last is there to type over, its matches marked again.
        if !shell.find.text.isEmpty { finder.search(shell.find.text, in: web) }
        DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
    }

    @objc func findNext(_ sender: Any?) { findAgain(backwards: false) }
    @objc func findPrevious(_ sender: Any?) { findAgain(backwards: true) }

    private func findAgain(backwards: Bool) {
        guard let web = shownWeb else { return }
        guard shell.finding, !shell.find.text.isEmpty else { return findInPage(nil) }
        finder.search(shell.find.text, in: web, backwards: backwards)
    }

    /// The field's text changed.
    func findChanged() {
        guard shell.finding, let web = shownWeb else { return }
        finder.searchAsTyped(shell.find.text, in: web)
    }

    /// ⌘E: what is chosen on the page is what to look for.
    @objc func useSelectionForFind(_ sender: Any?) {
        shownWeb?.evaluateJavaScript("String(getSelection())") { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self, let text = (result as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
                self.shell.find.text = String(text.prefix(200))
                self.findInPage(nil)
            }
        }
    }

    func closeFind() {
        guard shell.finding else { return }
        shell.finding = false
        findHost?.removeFromSuperview()
        findHost = nil
        finder.clear(shownWeb)
        if let web = shownWeb { window?.makeFirstResponder(web) }
    }

    // MARK: - menu actions

    @objc func newTab(_ sender: Any?) { ask(.newTab(privately: false)) }
    @objc func newPrivateTab(_ sender: Any?) { ask(.newTab(privately: true)) }

    @objc func openLocation(_ sender: Any?) {
        guard shell.selected != nil else { return ask(.newTab(privately: false)) }
        if shell.sidebarOnly { return ask(.address) }
        shell.editingAddress = true
        layout(animated: true)
    }

    /// A small window for a link from another app (Little.swift).
    var isLittle = false

    /// Handoff: the page in front offered to the person's iPhone, iPad and other Macs, as Safari's is (it comes up in
    /// their app switcher or Dock and opens in their browser). macOS carries it; Backlight sends nothing anywhere. Never
    /// a private tab; only a page on the web. (Handoff needs an app signed by a developer, so it shows once Backlight is.)
    func handOff() {
        guard let window else { return }
        if let tab = shell.selected, !tab.isPrivate, let url = tab.url, ["http", "https"].contains(url.scheme ?? "") {
            let activity = window.userActivity ?? NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
            if activity.webpageURL != url { activity.webpageURL = url }
            activity.title = tab.name
            if window.userActivity !== activity { window.userActivity = activity }
            if window.isKeyWindow { activity.becomeCurrent() }
        } else if let activity = window.userActivity {
            activity.invalidate()
            window.userActivity = nil
        }
    }

    /// Tab › Add This Site's Search: the site's OpenSearch description read, and a keyword made for it (its first word,
    /// or the site's name), so typing it and Tab searches the site; never added by itself.
    @objc func addSiteSearch(_ sender: Any?) {
        guard let tab = shell.selected, let description = tab.offeredSearch, let site = tab.url?.host() else { return }
        Task {
            guard let (data, _) = try? await Net.session.data(from: description),
                  let found = OpenSearch.parse(data) else { return say("\(site) didn't say how to search it") }
            let bare = site.hasPrefix("www.") ? String(site.dropFirst(4)) : site
            let key = bare.split(separator: ".").first.map { String($0).lowercased() } ?? bare
            Keywords.add(Keyword(key: key, name: found.name.isEmpty ? bare : found.name, template: found.template))
            say("Type \(key) and Tab to search \(found.name.isEmpty ? bare : found.name)")
        }
    }

    /// View › Hide Something on This Page (Curtain.swift).
    @objc func hideSomething(_ sender: Any?) { if let tab = shell.selected { Curtain.pick(tab) } }
    @objc func unhideEverything(_ sender: Any?) { if let tab = shell.selected { Curtain.unhideAll(tab) } }
    @objc func editSiteStyle(_ sender: Any?) { if let tab = shell.selected { Curtain.editStyle(tab) } }

    @objc func closeTab(_ sender: Any?) {
        if peekView != nil { return closePeek() }
        if omnibox != nil { return dismissOmnibox() }
        if let tab = shell.selected { return closeAsking(tab) }
        // Nothing is shown here, but another profile of this window still has tabs (the Agent's were all closed
        // and the person's are parked): ⌘W pressed again must not take the window, and them, with it (2026-12-21,
        // 26 tabs gone). ⇧⌘W still closes the window.
        let parkedTabs = shell.parked.values.reduce(0) { $0 + $1.tabs.count }
        if parkedTabs > 0 {
            say("This profile has no tabs; the others hold \(parkedTabs). ⇧⌘W closes the window.")
        } else {
            window?.performClose(nil)
        }
    }

    /// The hand's way of closing a tab (⌘W, its cross, Close Tab): its page is asked first whether it may go, as a
    /// link away from it would ask (beforeunload). WebKit's `_tryClose` answers at once for a page with nothing to
    /// say; one that has a handler is asked, and says it may go with `webViewDidClose` (Tab.leaveAsked), or the
    /// person's Stay keeps it. A page that neither asks nor answers in a second and a half is closed.
    func closeAsking(_ tab: Tab) {
        let tryClose = NSSelectorFromString("_tryClose")
        guard let web = tab.webView, !tab.isFrozen, !tab.isUnloaded, web.responds(to: tryClose) else { return close(tab) }
        typealias Try = @convention(c) (AnyObject, Selector) -> Bool
        if unsafeBitCast(web.method(for: tryClose), to: Try.self)(web, tryClose) { return close(tab) }
        tab.leaveAsked = .waiting
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak tab] in
            guard let self, let tab, tab.leaveAsked == .waiting else { return }
            tab.leaveAsked = nil
            self.close(tab)
        }
    }

    /// ⇧⌘C: the address, without what only tracks (LinkCleaner) unless Settings › Privacy says not to.
    @objc func copyAddress(_ sender: Any?) { copy(shell.selected?.url, cleaned: LinkCleaner.enabled) }

    /// ⌥⇧⌘C: the address as it is.
    @objc func copyAddressAsIs(_ sender: Any?) { copy(shell.selected?.url, cleaned: false) }

    private func copy(_ address: URL?, cleaned: Bool) {
        guard let address else { return }
        let (url, removed) = cleaned ? LinkCleaner.clean(address) : (address, 0)
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects([url as NSURL])
        board.setString(url.absoluteString, forType: .string)
        say(removed > 0 ? "Link copied, \(removed) tracking parameter\(removed == 1 ? "" : "s") removed" : "Link copied",
            actions: Share.actions(url, title: shell.selected?.title, in: self))
    }

    /// Edit › Scrolling Screenshot…: a picture of as much of the page as is scrolled through (ScrollShot.swift).
    @objc func startScrollingScreenshot(_ sender: Any?) {
        guard scrollShot == nil, let web = shownWeb else { return }
        let session = ScrollShot(window: self, web: web)
        scrollShot = session
        session.view.frame = pageView.frame
        root.addSubview(session.view, positioned: .above, relativeTo: pageView)
        session.begin()
        // The bars that are out go, and none comes out at an edge until the screenshot is over; then the pointer
        // at an edge brings them out as before.
        disarm(.side)
        disarm(.top)
        if edgeToEdge { setEdgesAuto(false, covering: false, because: "scrolling screenshot") }
        if !shell.sidebarPinned { shell.sidebarShown = false }
        if !shell.topBarKept { shell.topBarShown = false }
        layout(animated: true)
    }

    /// Edit › Copy Page Screenshot: the whole page, top to bottom, as a picture on the clipboard (PageShot.swift).
    /// ⇧⌘S: which kind, asked on the pill, with the keyboard on it (1, 2, 3, the arrows and Return, Esc to cancel).
    @objc func screenshot(_ sender: Any?) {
        guard scrollShot == nil, !shooting, shownWeb != nil else { return }
        say("Screenshot", actions: [
            Toast.Action(title: "Visible", symbol: "rectangle.dashed", help: "Copy what is in view (1)", label: "Copy the visible part") { [weak self] in
                self?.copyVisibleScreenshot(nil)
            },
            Toast.Action(title: "Whole Page", symbol: "doc", help: "Copy the whole page, top to bottom (2)", label: "Copy the whole page") { [weak self] in
                self?.copyPageScreenshot(nil)
            },
            Toast.Action(title: "Select…", symbol: "arrow.up.and.down", help: "Drag over a part and scroll as far as you like (3)", label: "Choose a part, scrolling") { [weak self] in
                self?.startScrollingScreenshot(nil)
            },
        ])
        _ = focusToast(back: false)
    }

    /// What is in view, onto the clipboard.
    @objc func copyVisibleScreenshot(_ sender: Any?) {
        guard !shooting, let web = shownWeb else { return }
        shooting = true
        web.takeSnapshot(with: nil) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.shooting = false
                guard let image else { return self.say("The page couldn't be captured") }
                let board = NSPasteboard.general
                board.clearContents()
                board.writeObjects([image])
                let pixels = image.representations.first.map { "\($0.pixelsWide.formatted()) × \($0.pixelsHigh.formatted())" } ?? ""
                self.say(pixels.isEmpty ? "Screenshot copied" : "Screenshot copied (\(pixels))")
            }
        }
    }

    @objc func copyPageScreenshot(_ sender: Any?) {
        guard !shooting, let web = shownWeb else { return }
        shooting = true
        say("Capturing page…")
        Task {
            let taken = await PageShot.take(of: web)
            shooting = false
            guard let taken else { return say("The page couldn't be captured") }
            PageShot.copy(taken)
            let size = "\(taken.width.formatted()) × \(taken.height.formatted())"
            say(taken.reduced ? "Screenshot copied, at less than full size (\(size))" : "Screenshot copied (\(size))")
        }
    }

    /// Mute Tab: this tab's sound off, or on again.
    @objc func toggleMuteTab(_ sender: Any?) {
        guard let tab = shell.selected else { return }
        tab.toggleMute()
        say(tab.isMuted ? "Tab muted" : "Tab sounds again")
    }

    /// Mute This Site: every tab of the site, and the site's tabs to come.
    @objc func toggleMuteSite(_ sender: Any?) {
        guard let tab = shell.selected, let host = tab.url?.host() else { return }
        let on = !MutedSites.shared.contains(tab.url)
        MutedSites.shared.set(tab.url, on)
        // What the tab said for itself no longer stands against what the person has just said of its site.
        for other in shell.tabs where other.url?.host() == host { other.setMuted(nil) }
        say(on ? "\(host) muted" : "\(host) sounds again")
    }

    /// This site's tabs never sleep, or sleep again.
    @objc func toggleAwake(_ sender: Any?) {
        guard let url = shell.selected?.url else { return }
        let on = !Awake.shared.contains(url)
        Awake.shared.set(url, on)
        say(on ? "\(url.host() ?? "This site") stays awake" : "\(url.host() ?? "This site") can sleep")
    }

    /// ⇧⌘D: the site shown, darkened or left as it is, the other way from
    /// now. Kept for the site; in a private tab, for this page alone.
    @objc func toggleDusk(_ sender: Any?) {
        guard let tab = shell.selected, Dusk.shared.can(tab.url) else { return }
        let darken = !tab.dusked
        Dusk.shared.toggle(tab)
        say(darken ? "\(tab.url?.host() ?? "This site") darkened" : "\(tab.url?.host() ?? "This site") as its site made it")
    }

    /// ⌥⇧⌘D: every page as its site made it, until pressed again or
    /// Backlight quits. For showing someone a site the way they see it.
    @objc func pauseDusk(_ sender: Any?) {
        guard Dusk.shared.on, Dusk.available else { return }
        Dusk.shared.pause(!Dusk.shared.paused)
        say(Dusk.shared.paused ? "Pages as their sites made them, until ⌥⇧⌘D" : "Light pages darkened again")
    }

    @objc func reload(_ sender: Any?) {
        guard let tab = shell.selected, let web = tab.webView else { return }
        Unbreak.reloaded(tab, in: self)
        if web.isLoading { web.stopLoading() }
        // Nothing shown yet (its first address never came): that address again.
        else if web.url == nil, let url = tab.url { tab.load(url) }
        else { web.reload() }
    }

    /// ⇧⌘R: again, nothing taken from the cache.
    @objc func hardReload(_ sender: Any?) {
        guard let tab = shell.selected, let web = tab.webView else { return }
        if web.url == nil, let url = tab.url { tab.load(url) } else { web.reloadFromOrigin() }
    }

    @objc func goBack(_ sender: Any?) { shell.selected?.webView?.goBack() }
    @objc func goForward(_ sender: Any?) { shell.selected?.webView?.goForward() }

    @objc func closeSplit(_ sender: Any?) { endSplit() }

    /// The macOS eyedropper, over anything on the screen; the color's code
    /// goes to the clipboard.
    @objc func pickColor(_ sender: Any?) {
        Dropper.pick { [weak self] color in
            guard let code = color.hex else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            self?.say("Copied \(code)")
        }
    }

    @objc func translatePage(_ sender: Any?) {
        guard let tab = shell.selected else { return }
        Translate.toggle(tab, in: self)
    }

    @objc func actualSize(_ sender: Any?) { zoom(to: 1) }
    @objc func zoomIn(_ sender: Any?) { zoom(by: 0.1) }
    @objc func zoomOut(_ sender: Any?) { zoom(by: -0.1) }

    @objc func showHistory(_ sender: Any?) { showPanel(.history) }
    @objc func showBookmarks(_ sender: Any?) { showPanel(.bookmarks) }
    @objc func showDownloads(_ sender: Any?) { showPanel(.downloads) }

    /// A download began: its list comes out under the downloads button (TopBar.swift)
    /// for a few seconds, as in Safari, and is put away by itself unless the
    /// person opened or closed it in between, or the pointer is over it.
    func downloadStarted() {
        if !shell.downloadsOpen {
            shell.downloadsOpen = true
            downloadsShownByApp = true
            layout(animated: true)
        }
        if downloadsShownByApp { putDownloadsAway(after: 4) }
    }

    /// The last running download has ended: a list still out (the pointer kept it) goes a moment later.
    func downloadsEnded() {
        if downloadsShownByApp, shell.downloadsOpen { putDownloadsAway(after: 3) }
    }

    private func putDownloadsAway(after seconds: TimeInterval) {
        downloadsAutoClose?.invalidate()
        downloadsAutoClose = Timer.kept(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.downloadsShownByApp, self.shell.downloadsOpen else { return }
                // The pointer over the list (its popover's own window) keeps it out a little longer.
                let pointer = NSEvent.mouseLocation
                if NSApp.windows.contains(where: { $0.isVisible && $0 !== self && $0.className.contains("Popover") && $0.frame.contains(pointer) }) {
                    self.putDownloadsAway(after: 1.5)
                    return
                }
                self.downloadsShownByApp = false
                self.shell.downloadsOpen = false
                self.layout(animated: true)
            }
        }
    }
    @objc func showArchive(_ sender: Any?) { showPanel(.archive) }

    @objc func bookmarkPage(_ sender: Any?) {
        guard let tab = shell.selected, let url = tab.url else { return }
        say(Bookmarks.shared.toggle(url, title: tab.title) ? "Bookmarked" : "Bookmark removed")
    }

    @objc func togglePin(_ sender: Any?) {
        guard let tab = shell.selected else { return }
        setPinned(tab, !tab.pinned)
    }

    @objc func duplicateTab(_ sender: Any?) {
        guard let tab = shell.selected, let url = tab.url else { return }
        let copy = Tab(privately: tab.isPrivate)
        copy.restore(url: url, title: tab.title, state: tab.historyState)
        insert(copy, after: tab, select: true)
    }

    @objc func moveTabToNewWindow(_ sender: Any?) {
        guard let tab = shell.selected, shell.tabs.count > 1 else { return }
        detach(tab)
        let other = Windows.open(empty: true)
        // The tab's page keeps its profile's cookies, so the window it goes to shows that profile.
        other.shell.profile = tab.profile
        other.insert(tab, after: nil, select: true)
    }

    @objc func archiveTab(_ sender: Any?) {
        if let tab = shell.selected { archive(tab) }
    }

    @objc func stopLoading(_ sender: Any?) { shell.selected?.webView?.stopLoading() }

    @objc func printPage(_ sender: Any?) {
        guard let web = shell.selected?.webView, let window else { return }
        let operation = web.printOperation(with: NSPrintInfo.shared)
        operation.view?.frame = web.bounds
        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    @objc func openFile(_ sender: Any?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html, .pdf, .image, .plainText, .svg, .webArchive]
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let url = panel.url else { return }
            self?.open(url, from: nil, select: true)
        }
    }

    @objc func pictureInPicture(_ sender: Any?) {
        guard let tab = shell.selected else { return }
        PiP.toggle(tab)
    }

    /// ⌃Tab and ⌃⇧Tab: the tabs as pictures, the last used first (TabSwitcher.swift).
    @objc func switcherNext(_ sender: Any?) { switcher.step(1, tabs: recentTabs) }
    @objc func switcherPrevious(_ sender: Any?) { switcher.step(-1, tabs: recentTabs) }
    private lazy var switcher = TabSwitcher(window: self)
    /// The tabs of the profile shown, the one in front first and then the ones last left.
    private var recentTabs: [Tab] {
        shell.tabs.sorted { a, b in
            if a === shell.selected { return true }
            if b === shell.selected { return false }
            return a.lastSeen > b.lastSeen
        }
    }

    @objc func nextTab(_ sender: Any?) { step(1) }
    @objc func previousTab(_ sender: Any?) { step(-1) }

    private func step(_ by: Int) {
        guard !shell.tabs.isEmpty else { return }
        let index = shell.selected.flatMap { shell.tabs.firstIndex(of: $0) } ?? 0
        select(shell.tabs[(index + by + shell.tabs.count) % shell.tabs.count])
    }

    @objc func toggleSidebarPinned(_ sender: Any?) {
        shell.sidebarPinned.toggle()
        shell.sidebarShown = false
        UserDefaults.standard.set(shell.sidebarPinned, forKey: "sidebar.pinned")
        layout(animated: true)
    }

    @objc func toggleTopBarPinned(_ sender: Any?) {
        shell.topBarPinned.toggle()
        shell.topBarShown = false
        UserDefaults.standard.set(shell.topBarPinned, forKey: "topbar.pinned")
        layout(animated: true)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let tab = shell.selected
        switch item.action {
        case #selector(goBack(_:)): return tab?.canGoBack ?? false
        case #selector(addSiteSearch(_:)):
            // Named for the site when it offers its search; not there to press when it doesn't.
            if let site = tab?.url?.host(), tab?.offeredSearch != nil {
                item.title = "Add \(site.hasPrefix("www.") ? String(site.dropFirst(4)) : site) Search to the Address Field"
                return true
            }
            item.title = "Add This Site's Search"
            return false
        case #selector(goForward(_:)): return tab?.canGoForward ?? false
        case #selector(toggleKeepOnTop(_:)):
            item.state = window?.level == .floating ? .on : .off
            return window?.styleMask.contains(.fullScreen) == false
        case #selector(clearSiteDataAndReload(_:)): return tab?.webView != nil && !(tab?.url?.host() ?? "").isEmpty
        case #selector(findInPage(_:)), #selector(findNext(_:)), #selector(findPrevious(_:)), #selector(useSelectionForFind(_:)):
            return tab?.webView != nil
        case #selector(actualSize(_:)), #selector(zoomIn(_:)), #selector(zoomOut(_:)):
            // The page's zoom is said where it is changed: "Zoom In (120%)".
            let percent = Int(((tab?.webView.map { userZoom(of: $0) } ?? 1) * 100).rounded())
            let name = item.action == #selector(actualSize(_:)) ? "Actual Size" : item.action == #selector(zoomIn(_:)) ? "Zoom In" : "Zoom Out"
            item.title = percent == 100 ? name : "\(name) (\(percent)%)"
            return tab?.url != nil
        case #selector(copyAddress(_:)), #selector(copyAddressAsIs(_:)), #selector(reload(_:)),
             #selector(duplicateTab(_:)), #selector(printPage(_:)):
            return tab?.url != nil
        case #selector(closeSplit(_:)): return shell.split != nil
        case #selector(translatePage(_:)):
            item.title = tab?.isTranslated == true ? "Show Original Page" : "Translate Page"
            return tab?.url.map { ["http", "https"].contains($0.scheme ?? "") } ?? false
        case #selector(pictureInPicture(_:)):
            item.title = tab.map(PiP.isActive) == true ? "Exit Picture in Picture" : "Picture in Picture"
            return tab?.url != nil
        case #selector(bookmarkPage(_:)):
            item.title = Bookmarks.shared.contains(tab?.url) ? "Remove Bookmark" : "Bookmark This Page"
            return tab?.url != nil
        case #selector(togglePin(_:)):
            item.title = tab?.pinned == true ? "Unpin Tab" : "Pin Tab"
            return tab != nil
        case #selector(archiveTab(_:)): return tab?.url != nil && tab?.isPrivate == false
        case #selector(moveTabToNewWindow(_:)): return shell.tabs.count > 1
        case #selector(stopLoading(_:)): return tab?.isLoading == true
        case #selector(toggleMuteTab(_:)):
            item.title = tab?.isMuted == true ? "Unmute Tab" : "Mute Tab"
            return tab?.url != nil
        case #selector(toggleMuteSite(_:)):
            item.title = MutedSites.shared.contains(tab?.url) ? "Unmute This Site" : "Mute This Site"
            return tab?.isPrivate == false && tab?.url?.host() != nil
        case #selector(toggleReader(_:)):
            item.title = tab?.isReading == true ? "Hide Reader" : "Show Reader"
            // Any page may be tried; the ones that look like an article are the ones offered in the top bar.
            return tab?.isReading == true || (tab?.webView != nil && ["http", "https"].contains(tab?.url?.scheme ?? ""))
        case #selector(copyPageScreenshot(_:)): return tab?.webView != nil && tab?.url != nil && !shooting
        case #selector(startScrollingScreenshot(_:)): return tab?.webView != nil && tab?.url != nil && scrollShot == nil
        case #selector(toggleAwake(_:)):
            item.title = Awake.shared.contains(tab?.url) ? "Let This Site Sleep" : "Keep This Site Awake"
            return tab?.url?.host() != nil
        case #selector(toggleDusk(_:)):
            item.state = tab?.dusked == true ? .on : .off
            return Dusk.shared.can(tab?.url)
        case #selector(pauseDusk(_:)):
            item.state = Dusk.shared.paused ? .on : .off
            return Dusk.shared.on && Dusk.available
        case #selector(nextTab(_:)), #selector(previousTab(_:)): return shell.tabs.count > 1
        case #selector(toggleSidebarPinned(_:)):
            item.state = shell.sidebarPinned ? .on : .off
            return true
        case #selector(toggleTopBarPinned(_:)):
            item.state = shell.topBarKept ? .on : .off
            return !shell.sidebarOnly
        default: return validateDevelop(item) ?? true
        }
    }

    // MARK: - window

    /// Full screen. macOS's own gives the window a desktop of its own but
    /// keeps it below the notch, and puts it back there if it is made
    /// taller (measured). So on a screen with a notch, unless turned off in
    /// Settings › General, full screen is Backlight's own: the window
    /// covers the whole screen on the desktop it is on, the menu bar and
    /// the Dock hide until the pointer asks for them, and a clock stands in
    /// for the menu bar's meanwhile.
    static var coversNotch: Bool { UserDefaults.standard.object(forKey: "fullscreen.notch") as? Bool ?? true }

    /// Which full screen ⌃⌘F, the green light and the menu bring.
    private func fullScreenRequested() -> Bool {
        // On its way in or out (toggleEdgeToEdge): a second press waits for that.
        if inTransit { return true }
        if edgeToEdge { toggleEdgeToEdge(); return true }
        guard BrowserWindow.coversNotch, let screen = window?.screen, screen.safeAreaInsets.top > 0,
              window?.styleMask.contains(.fullScreen) == false else { return false }
        toggleEdgeToEdge()
        return true
    }

    private var windowedFrame: NSRect?

    /// The frame to remember: the window's own, not the screen's.
    var restingFrame: NSRect? { windowedFrame ?? window?.frame }

    /// The desktop of its own Backlight's full screen is on (SpaceAnchor.swift), and how the window joined
    /// desktops before it went there.
    private var anchor: SpaceAnchor?
    private var behaviorBeforeAnchor: NSWindow.CollectionBehavior?
    /// On its way onto the anchor's desktop: macOS moves it there a moment after it comes to the front, and once
    /// it is there (seen on screen, on the desktop shown) `moveToActiveSpace` comes off (windowDidChangeOcclusionState).
    private var joiningAnchor = false
    /// Anchors on their way out, kept until macOS says they are out (a window holds its delegate weakly).
    private var leavingAnchors: [SpaceAnchor] = []

    private func letGo(_ anchor: SpaceAnchor, then: @escaping () -> Void = {}) {
        leavingAnchors.append(anchor)
        anchor.leave { [weak self, weak anchor] in
            self?.leavingAnchors.removeAll { $0 === anchor }
            then()
        }
    }

    /// The menu bar and the Dock, as Backlight's full screen wants them. On the anchor's desktop, which is in
    /// macOS's own full screen, the options keep its full-screen part (macOS takes hidden and auto-hiding there,
    /// with it: measured, 1034 and 1029), and none at all is left to macOS as it leaves.
    private func setOptions(_ options: NSApplication.PresentationOptions) {
        // A page's own full screen has the menu bar and the Dock meanwhile: its window becoming key, and covering
        // this one, had these options taken off and put back again as it went in and came out, and the menu bar
        // flickered over the video for a second (recorded). They are put right once it is over (pageLeftFullScreen).
        if PageFullScreen.active {
            Debug.log("fullscreen", "menu bar left to the page's full screen (wanted \(options.rawValue))")
            return
        }
        guard let anchor else { NSApp.presentationOptions = options; return }
        guard anchor.isInFullScreen, !options.isEmpty else { return }
        NSApp.presentationOptions = options.union(.fullScreen)
    }

    /// Backlight's full screen in and out, the window itself moving: going in, it grows over the whole screen where it
    /// is, laid out at every size on the way (as when the person drags its corner), then moves to a desktop of its own
    /// (SpaceAnchor.swift) behind its own back, standing on every desktop meanwhile so it stays in front while macOS goes
    /// there; coming out, it shrinks back while macOS goes back to the desktop it came from behind it. A picture of the
    /// window grown and shrunk by macOS stood in for it before: a still video, a picture stretched from the window to the
    /// screen, a page re-laid out at the end, and a picture coming from the screen's corner (reported).
    func toggleEdgeToEdge() {
        guard let window = window as? ShellWindow, !inTransit else { return }
        if window.edgeToEdge { leaveEdges(window) } else { growToEdges(window) }
    }

    /// What waits for the window to stand on the anchor's desktop (windowDidChangeOcclusionState).
    private var onKept: (() -> Void)?
    private var frameWait: FrameWait?

    /// Between the window's two frames; a press of fn F then waits for it (fullScreenRequested).
    private var inTransit = false
    private var frameAnimation: FrameAnimation?

    private func growToEdges(_ window: ShellWindow) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        inTransit = true
        windowedFrame = window.frame
        behaviorBeforeAnchor = window.collectionBehavior
        // Over the menu bar from the start, growing over it: put up only once in full screen, the menu bar stood over
        // the page for half a second (reported).
        clockSettled = false
        window.edgeToEdge = true
        shell.fullScreen = true
        resetMenuBar()
        setOptions(BrowserWindow.hiddenOptions)
        window.isMovable = false
        window.level = .statusBar
        settleToggle()
        Debug.log("edges", "growing to the screen from \(NSStringFromRect(window.frame))")
        // Laid out at every size on the way, as when the window is dragged by its corner: drawn scaled instead (laid out
        // once at the end, or once at the start), the page looked stretched while it grew (reported, twice).
        frameAnimation = FrameAnimation(window, to: screen.frame) { [weak self, weak window] in
            guard let self, let window else { return }
            self.frameAnimation = nil
            // Its own desktop once the page has drawn itself at the screen's size.
            ScaledContent.whenSettled(Self.pages(in: window), watchdog: 1) { [weak self, weak window] in
                guard let self, let window else { return }
                self.moveToOwnDesktop(window, screen: screen)
            }
        }
    }

    /// Black behind the window while it grows into Backlight's full screen, on the desktop it grows on.
    private var edgeBackdrop: EdgeBackdrop?

    private func watch(_ anchor: SpaceAnchor) {
        // fn F or the menu while the anchor is the key window: the browser's request.
        anchor.onAsked = { [weak self] in self?.window?.toggleFullScreen(nil) }
        // Out of full screen by some other way (Mission Control): the window comes out with it.
        anchor.onLeftByItself = { [weak self, weak anchor] in
            guard let self, let anchor, self.anchor === anchor else { return }
            if self.edgeToEdge { self.toggleEdgeToEdge() } else { self.anchor = nil }
        }
    }

    private func moveToOwnDesktop(_ window: ShellWindow, screen: NSScreen) {
        let anchor = SpaceAnchor(over: screen.frame)
        self.anchor = anchor
        watch(anchor)
        // The window, live, in the anchor, while macOS makes its desktop and goes there (macOS shows only the anchor then:
        // the window, on every desktop or not, was left out of the switch; recorded), and from then on.
        anchor.mirror(window)
        // The row beside the notch, which the anchor leaves out once macOS takes it into full screen (it went black for
        // 0.3–0.4 s, recorded): the window's own row, held over it on every desktop until the window is back.
        let rowHeld = Self.holdRow(of: window, on: screen)
        // The window out of sight meanwhile, its content where it is; shown again once it stands on the new desktop.
        // Its pages go on drawing all the while: out of sight, WebKit took them for hidden and stopped, and the window
        // came back see-through over the anchor's black for three frames, dim, until they had drawn again (recorded).
        let pages = Self.pages(in: window)
        pages.forEach { PiP.keepAwake($0, true, for: "transit") }
        window.alphaValue = 0
        // No options of Backlight's as macOS takes the anchor into full screen: given the hidden ones then (set as the
        // window began to grow), macOS kept them as the anchor's desktop's own, and its menu bar there came down black
        // and empty, the Dock never (reported; found by building each step of the day's work: the first with the live
        // growing broke it). The window, at the status bar's level, covers the menu bar meanwhile.
        NSApp.presentationOptions = []
        anchor.enter { [weak self, weak window, weak anchor] in
            guard let self, let window, let anchor, self.anchor === anchor else { return }
            self.inTransit = false
            guard anchor.isInFullScreen else {
                // macOS wouldn't: Backlight's own full screen on this desktop, as before.
                self.anchor = nil
                rowHeld?.remove()
                pages.forEach { PiP.keepAwake($0, false, for: "transit") }
                window.alphaValue = 1
                self.letGo(anchor)
                window.collectionBehavior = self.behaviorBeforeAnchor ?? [.fullScreenPrimary]
                self.behaviorBeforeAnchor = nil
                self.settleLevel()
                self.showClock()
                Debug.log("edges", "full screen on this desktop: macOS didn't make one")
                return
            }
            // Onto the desktop shown, the anchor's, as it comes to the front; then kept there: with
            // `moveToActiveSpace` left on, the window followed to whatever desktop was shown when it next came
            // to the front (a permission dialog took macOS to the first desktop, and the window went with it).
            window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
            // No animation of its own while it stands there: coming back to its desktop from another, macOS showed it a
            // few frames late, faded in, and the row beside the notch (which the anchor doesn't cover) was black
            // meanwhile, every time; without, half the time (12 returns, recorded).
            window.animationBehavior = .none
            self.joiningAnchor = true
            self.setOptions(BrowserWindow.hiddenOptions)
            // The content back in the window once the window stands on the anchor's desktop (unseen): moved back as it
            // was ordered in, the page faded up from black over a quarter of a second (recorded).
            // The window, unseen but drawn there, shown once the screen has drawn it twice; the anchor's picture of it
            // (the video live in it) goes after. Its content stays where it is all along: moved to the anchor and back,
            // the video's box went dark for three frames each time (recorded).
            self.onKept = { [weak self, weak window] in
                guard let self, let window else { return }
                window.alphaValue = 1
                // What stands in for it goes a dozen frames later: the window server shows a window that has just come to
                // a desktop a few frames late, and taken away sooner the anchor's black showed through it (5 frames
                // later: a dim flash; 8: none; measured on 120 Hz). A count, not an event: none tells when the window
                // is on the screen; the cover and the window look the same, so waiting longer costs nothing seen.
                self.keepOnAnchorDesktop("shown")
                self.frameWait = FrameWait(window, frames: 12) { [weak self] in
                    self?.frameWait = nil
                    self?.anchor?.mirrorShown = false
                    self?.showClock()
                    rowHeld?.remove()
                    pages.forEach { PiP.keepAwake($0, false, for: "transit") }
                }
                Debug.log("edges", "window shown on its own desktop")
            }
            window.makeKeyAndOrderFront(nil)
            // Once the screen has drawn it there twice.
            self.frameWait = FrameWait(window, frames: 2) { [weak self] in
                self?.frameWait = nil
                let kept = self?.onKept
                self?.onKept = nil
                kept?()
            }
            self.settleLevel()
            // The strip over the menu bar's row in place, clear, for the Dock (RowCover.prepare); a picture taken
            // now too, so the first one taken then is not the first ever.
            let row = screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : (NSApp.mainMenu?.menuBarHeight ?? 24)
            self.rowCover.prepare(on: screen, row: (row + 2).rounded(.up))
            _ = self.rowImage(of: window, row: 1)
            Debug.log("edges", "on its own desktop: \(NSStringFromRect(window.frame)), on the desktop shown \(window.isOnActiveSpace)")
            self.rejoinAnchorIfApart("joined while another desktop was shown")
        }
    }

    /// The pages in a window.
    private static func pages(in window: NSWindow) -> [WKWebView] {
        var found: [WKWebView] = []
        func walk(_ view: NSView) {
            for sub in view.subviews { if let web = sub as? WKWebView { found.append(web) } else { walk(sub) } }
        }
        if let content = window.contentView { walk(content) }
        return found
    }

    /// The window's row beside the notch as it is now, over that row on every desktop (none without a notch).
    private static func holdRow(of window: NSWindow, on screen: NSScreen) -> RowCover? {
        let row = screen.safeAreaInsets.top
        guard row > 0, let create = BrowserWindow.createImage else { return nil }
        let frame = window.frame, top = NSScreen.screens.first?.frame.maxY ?? frame.maxY
        let height = (row + 2).rounded(.up)
        guard let image = create(CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: height), .optionIncludingWindow,
                                 CGWindowID(window.windowNumber), [.bestResolution, .boundsIgnoreFraming])?.takeRetainedValue() else { return nil }
        let held = RowCover(everywhere: true)
        held.show(on: screen, row: height)
        held.mirror(image)
        return held
    }

    private func leaveEdges(_ window: ShellWindow) {
        inTransit = true
        clockSettled = false
        clock.alphaValue = 0
        window.removeChildWindow(clockPanel)
        clockPanel.orderOut(nil)
        shell.fullScreen = false
        resetMenuBar()
        window.isMovable = true
        let frame = windowedFrame ?? window.frame.insetBy(dx: window.frame.width / 8, dy: window.frame.height / 8)
        windowedFrame = nil
        settleToggle()
        // Over once the window has shrunk and the anchor is out of full screen, whichever is later.
        var waiting = 2
        let over = { [weak self, weak window] in
            waiting -= 1
            guard waiting <= 0, let self, let window else { return }
            window.edgeToEdge = false
            window.animationBehavior = .default
            window.collectionBehavior = self.behaviorBeforeAnchor ?? [.fullScreenPrimary]
            self.behaviorBeforeAnchor = nil
            self.inTransit = false
            window.level = .normal
            self.settleLevel()
            self.layout(animated: false)
            Debug.log("edges", "left its own desktop: \(NSStringFromRect(window.frame))")
        }
        let anchor = self.anchor
        if anchor == nil { waiting = 1 }
        Debug.log("edges", "shrinking back to \(NSStringFromRect(frame))")
        if let anchor {
            // Out with macOS's own way, at once: the desktop it came from slides in behind the window as it shrinks
            // (macOS animates a picture of the window, which goes along as the anchor's auxiliary, to where it ends).
            // Before, macOS took half a second to change desktops and the window shrank after (reported).
            self.anchor = nil
            hideRowCover()
            rowCover.remove()
            anchor.clear()
            anchor.nativeExit = true
            window.collectionBehavior = [.fullScreenAuxiliary]
            letGo(anchor) { [weak self, weak window] in
                // The menu bar back: macOS puts back, as its full screen ends, the options from before it, which were
                // Backlight's own hidden ones (set while the window grew), and the menu bar stood black on the desktop
                // gone back to (reported). Set before, while the anchor was in full screen, macOS kept its own.
                if self?.edgeToEdge == false || self?.inTransit == true { self?.setOptions([]) }
                window?.makeKeyAndOrderFront(nil)
                over()
            }
        } else {
            setOptions([])
        }
        // With the anchor, the menu bar comes back only once macOS has changed desktops (letGo, above): asked for before,
        // macOS brought it down over the full-screen desktop, the clock half in sight at the top, and then slid
        // desktops (reported as the clock flickering coming out; recorded).
        // The page as it is in full screen, drawn smaller as the window shrinks, laid out once at the end: laid out at the
        // small size as it began, it changed at once at full size (its header gone, its video larger), shrank so, and
        // changed again at the end (seen in the person's recording, frames 36–56).
        // Laid out at every size on the way, as going in.
        frameAnimation = FrameAnimation(window, to: frame, duration: anchor == nil ? 0.32 : 0.5) { [weak self] in
            self?.frameAnimation = nil
            over()
        }
    }

    /// Over the whole screen, the row beside the notch too.
    private func enterEdges(_ window: ShellWindow, on screen: NSScreen?) {
        guard let screen else { return }
        window.edgeToEdge = true
        shell.fullScreen = true
        resetMenuBar()
        setOptions(BrowserWindow.hiddenOptions)
        window.isMovable = false
        window.setFrame(screen.frame, display: true, animate: anchor == nil)
        settleToggle()
    }

    private func settleToggle() {
        shell.topBarShown = false
        shell.sidebarShown = false
        lights?.refresh()
        layout(animated: false)
        Session.touch()
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        shell.fullScreen = true
        shell.topBarShown = false
        shell.sidebarShown = false
        layout(animated: false)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        shell.fullScreen = false
        layout(animated: false)
    }

    func windowDidMove(_ notification: Notification) { Session.touch() }
    func windowDidEndLiveResize(_ notification: Notification) { Session.touch() }

    func windowDidResignKey(_ notification: Notification) {
        hideRowCover()
        settleLevel()
        if edgeToEdge { Debug.log("edges", "not key: \(spaceState())") }
        guard !shell.editingAddress else { return }
        shell.sidebarShown = false
        shell.topBarShown = false
        layout(animated: true)
    }

    /// Out of sight (another desktop, minimized, covered): a video playing
    /// goes into Picture in Picture; back in sight, it comes back.
    ///
    /// Back in sight on another desktop only once macOS has finished moving
    /// there: a swipe toward this desktop shows the window from its first
    /// moment, and a swipe let go before halfway goes back. The video came
    /// back as the swipe began and stayed back when it didn't happen.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        // Kept only where the anchor is: the window seen on another desktop is not there yet (it was kept on the first
        // desktop once, with the anchor's own left black, when full screen was entered again right after leaving it).
        keepOnAnchorDesktop("in sight")
        followOcclusionWithEdges()
        followWithMirror()
        guard let window, let tab = shell.selected else { return }
        // Out of sight by Backlight's own doing, not the person's: the window waiting unseen while the anchor is animated
        // into full screen or out (toggleEdgeToEdge), or covered by its page's own full screen (PageFullScreen.swift).
        // The video went into Picture in Picture and back as full screen was entered (recorded).
        if !window.occlusionState.contains(.visible), window.alphaValue == 0 || PageFullScreen.active { return }
        if window.occlusionState.contains(.visible) {
            if window.isOnActiveSpace { bringBackOnceSeen(tab) }
        } else if !window.isOnActiveSpace {
            PiP.follow(tab, slide: Spaces.direction(from: window))
        } else if window.isMiniaturized {
            PiP.follow(tab)
        } else {
            // Covered on this desktop, or the move to another not yet
            // registered: looked at again every 50 ms for up to 300, and
            // gone with as soon as the desktop has changed, the animation
            // as early as it can be.
            watchForMove(tab, tries: 6)
        }
    }

    /// Kept on the anchor's desktop once it stands there: managed by the desktops though it stands above the ordinary
    /// level (restingLevel). Without, the app made active from another desktop brought the window there (measured:
    /// another app quit on its own full-screen desktop, macOS went to the first and made Backlight active, and the
    /// window went along); and coming back to its desktop, macOS put it in again, and the row beside the notch went black
    /// and faded back (reported; 7 runs in 7 without, 0 in 4 with, recorded). Done when it is first seen there, and
    /// once it is shown there in any case: seen too early (out of sight, see-through), it was left undone, a run in two.
    private func keepOnAnchorDesktop(_ why: String) {
        guard joiningAnchor, let anchor, anchor.isOnShownDesktop, let window, window.isOnActiveSpace else { return }
        guard why != "in sight" || window.occlusionState.contains(.visible) else { return }
        joiningAnchor = false
        window.collectionBehavior = [.fullScreenAuxiliary, .managed]
        Debug.log("edges", "kept on its own desktop (\(why))")
    }

    private func watchForMove(_ tab: Tab, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak tab] in
            guard let self, let window = self.window, let tab, tab === self.shell.selected,
                  !window.occlusionState.contains(.visible), window.alphaValue > 0, !PageFullScreen.active else { return }
            if !window.isOnActiveSpace { return PiP.follow(tab, slide: Spaces.direction(from: window)) }
            if tries > 1 { return self.watchForMove(tab, tries: tries - 1) }
            PiP.follow(tab)
        }
    }

    /// The anchor's live picture of the window (SpaceAnchor.mirrorShown) shown while the window is out of sight, ready
    /// for a return to its desktop, where macOS shows the anchor a few frames before the window; hidden a dozen frames
    /// after the window is back in sight there (the same count as on the way in: the window server shows a window that
    /// has just come to a desktop a few frames late).
    private var mirrorWait: FrameWait?
    private func followWithMirror() {
        // Left as it is on the way in or out (toggleEdgeToEdge has it then).
        guard let anchor, let window, !inTransit else { return }
        let inSight = edgeToEdge && window.alphaValue == 1 && window.isOnActiveSpace
            && window.occlusionState.contains(.visible)
        guard inSight else {
            mirrorWait = nil
            anchor.mirrorShown = true
            return
        }
        guard anchor.mirrorShown, mirrorWait == nil, frameWait == nil else { return }
        mirrorWait = FrameWait(window, frames: 12) { [weak self, weak anchor] in
            guard let self else { return }
            self.mirrorWait = nil
            guard let window = self.window, self.edgeToEdge, !self.inTransit, window.isOnActiveSpace,
                  window.occlusionState.contains(.visible) else { return }
            anchor?.mirrorShown = false
        }
    }

    /// A move to another desktop is over (see windowDidChangeOcclusionState).
    @objc private func spaceChanged(_ notification: Notification) {
        if edgeToEdge { Debug.log("edges", "desktop changed: \(spaceState())") }
        rejoinAnchorIfApart("its own desktop shown without it")
        syncEdgeOptions()
        followWithMirror()
        guard let window, let tab = shell.selected else { return }
        if window.isOnActiveSpace {
            if window.occlusionState.contains(.visible) { bringBackOnceSeen(tab) }
        } else if window.alphaValue > 0, !PageFullScreen.active {
            // Not while it waits unseen for the anchor's desktop (see windowDidChangeOcclusionState).
            PiP.follow(tab, slide: Spaces.direction(from: window))
        }
    }

    /// In full screen on a desktop of its own, the anchor's desktop shown without the window on it: the window is
    /// brought there. It happens when full screen is entered again a moment after it was left: macOS, still going
    /// back to the desktop the window came from, went there after the new desktop was made, and took the window
    /// along, so that the full-screen desktop was left black and Backlight sat on the first one (reported as
    /// Backlight vanishing while going between desktops; seen in the log 2026-11-28). Not while Mission Control is
    /// open, where every desktop is shown small.
    private func rejoinAnchorIfApart(_ why: String) {
        guard edgeToEdge, let anchor, anchor.isOnShownDesktop, let window, !window.isOnActiveSpace, !Spaces.missionControl else { return }
        Debug.log("edges", "\(why): brought it there")
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        joiningAnchor = true
        window.makeKeyAndOrderFront(nil)
        settleLevel()
    }

    /// Back from Picture in Picture, but not while Mission Control shows the
    /// window small: the video grew to fill the screen on its way into it,
    /// then shrank. Once Mission Control closes, if it is still in sight;
    /// three seconds at most, so a video is never left out.
    private func bringBackOnceSeen(_ tab: Tab, tries: Int = 30) {
        guard Spaces.missionControl, tries > 0 else { return PiP.bringBack(tab) }
        if tries == 30 { Debug.log("pip", "\(tab.name): back once Mission Control is closed") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak tab] in
            guard let self, let window = self.window, let tab, tab === self.shell.selected,
                  window.isOnActiveSpace, window.occlusionState.contains(.visible) else { return }
            self.bringBackOnceSeen(tab, tries: tries - 1)
        }
    }

    /// Whether this tab's page is out of sight: not the one shown, or its
    /// window not seen.
    func outOfSight(_ tab: Tab) -> Bool {
        tab !== shell.selected || !(window?.occlusionState.contains(.visible) ?? false) || !(window?.isOnActiveSpace ?? false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        Windows.becameKey(self)
        Extensions.shared.controller.didFocusWindow(stand)
        settleLevel()
        // The menu bar and the Dock hide for a window in Backlight's full
        // screen only. Only what it set is taken back: macOS's own full
        // screen sets these options itself, and clearing them there left the
        // menu bar a black strip with nothing in it (measured).
        if edgeToEdge {
            Debug.log("edges", "key: \(spaceState())")
            syncEdgeOptions()
        } else if NSApp.presentationOptions == BrowserWindow.autoHideOptions || NSApp.presentationOptions == BrowserWindow.hiddenOptions {
            setOptions([])
        }
    }

    // MARK: - the menu bar and the Dock in Backlight's own full screen

    /// The options hide the menu bar and the Dock of whatever desktop is
    /// shown while this app is the active one, and Mission Control and the
    /// swipes between desktops make its window key while another desktop is
    /// shown: the menu bar went black there, and a click on Backlight was
    /// the way out. So they are on only while the window is on the desktop
    /// shown, and taken off while it is not.
    private func syncEdgeOptions() {
        // Not while the window goes between its frames and desktops (its full screen is set up or put away then):
        // coming out, the desktop change put the hidden options back for a moment, and the Dock came out and went again
        // (reported; seen in the log, options 0, 10, 0).
        guard edgeToEdge, !inTransit, let window else { return }
        if window.isOnActiveSpace {
            resetMenuBar()
            setOptions(BrowserWindow.hiddenOptions)
        } else if NSApp.presentationOptions.contains(.hideMenuBar) || NSApp.presentationOptions.contains(.autoHideMenuBar) {
            resetMenuBar()
            setOptions([])
        }
    }

    /// A page's own full screen is over: the menu bar and the Dock as this window's full screen wants them.
    func pageLeftFullScreen() {
        guard edgeToEdge, let window, window.isKeyWindow || NSApp.keyWindow == nil else { return }
        syncEdgeOptions()
    }

    /// The window going out of sight (a swipe to another desktop has taken it
    /// off the screen) lets go of the menu bar and the Dock at once, so macOS
    /// brings the menu bar in while the swipe ends and not after it: the
    /// desktop change is told of only when the swipe is over, and the bar
    /// came a quarter of a second late (measured). Back in sight, the
    /// options are put again if the window is on the desktop shown.
    private func followOcclusionWithEdges() {
        guard edgeToEdge, let window else { return }
        let options = NSApp.presentationOptions
        if window.occlusionState.contains(.visible) {
            if window.isOnActiveSpace, NSApp.isActive, window.isKeyWindow, !options.contains(.hideMenuBar), !options.contains(.autoHideMenuBar) { syncEdgeOptions() }
        } else if options.contains(.hideMenuBar) || options.contains(.autoHideMenuBar) {
            Debug.log("edges", "out of sight: \(spaceState())")
            resetMenuBar()
            setOptions([])
        }
    }

    private func spaceState() -> String {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        return "onShownDesktop \(window?.isOnActiveSpace ?? false), appActive \(NSApp.isActive), occluded \(!(window?.occlusionState.contains(.visible) ?? false)), mission control \(Spaces.missionControl), front \(front), options \(NSApp.presentationOptions.rawValue)"
    }

    /// Both hidden outright: macOS hides the menu bar only with the Dock.
    /// With the auto-hiding kind, macOS keeps a click in the strip the menu
    /// bar would fill for the menu bar, and the page there never hears of it
    /// (measured, in a bare window too); hidden outright, the strip is the
    /// page's.
    private static let hiddenOptions: NSApplication.PresentationOptions = [.hideMenuBar, .hideDock]
    private static let autoHideOptions: NSApplication.PresentationOptions = [.autoHideMenuBar, .autoHideDock]

    /// The options are the hidden ones, and the auto-hiding ones only while
    /// the pointer is at the very edge where macOS brings the menu bar down
    /// (with a few points of play, so a shaking hand doesn't switch them back
    /// and forth), for a moment after it has pushed there long enough for
    /// macOS to be bringing the bar down, and while the bar is down; for the
    /// Dock, from the pointer touching its edge until it has left the zone
    /// the Dock fills. The switch is made as the pointer arrives: switching
    /// with it resting at the edge for a while was missed about half the time
    /// (see tasks/24). A pointer that only brushes the edge on its way to a
    /// click in the strip leaves the page its click.
    private var edgesAuto = false
    private var dockHeld = false
    private var dockEdge = "bottom"
    private var edgeSince: Date?
    private var heldUntil = Date.distantPast
    private var heldTimer: Timer?
    private static let dockZone: CGFloat = 120
    private static let pushTime: TimeInterval = 0.15
    private static let heldFor: TimeInterval = 0.6

    /// A switch of the options makes macOS show the menu bar for a moment: a
    /// sliver going to the auto-hiding kind, up to the whole bar going back
    /// (measured; the user sees it as one flick when the pointer touches the
    /// Dock's edge). Away from the top the bar is not wanted, so the window
    /// stands above the menu bar's level for the length of the switch and
    /// nothing of it shows. Not at the top: there the bar is the point.
    private var coverTimer: Timer?
    private static let coverFor: TimeInterval = 0.25

    private func coverMenuBar() {
        guard let window else { return }
        window.level = .statusBar
        coverTimer?.invalidate()
        coverTimer = Timer.kept(withTimeInterval: BrowserWindow.coverFor, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.coverTimer = nil
                self?.settleLevel()
            }
        }
    }

    /// Where the window stands when nothing is being covered for a moment. On the anchor's desktop (SpaceAnchor.swift)
    /// macOS leaves the hidden menu bar there as a black strip over the row beside the notch (reported), so the window
    /// stands above it while the bars are hidden and it has the keyboard; with the pointer bringing the menu bar or
    /// the Dock out, or anything else in front (another app, a dialog, Settings), it is at the ordinary level again,
    /// where macOS's desktops and Mission Control treat it as any window (kept up with another app in front, Mission
    /// Control showed it over itself, reported). The level changes whether its desktop is shown or not: changed only
    /// once it was, the whole page flashed black on every return (reported); the window being managed by the desktops
    /// (windowDidChangeOcclusionState) keeps a change made away from carrying it to the desktop shown.
    private var restingLevel: NSWindow.Level {
        // Over the menu bar while going between the window's frames and desktops (toggleEdgeToEdge).
        if inTransit { return .statusBar }
        guard anchor != nil, edgeToEdge, !edgesAuto, let window else { return .normal }
        // A page's own full screen has the keyboard meanwhile, in its own window over this one (PageFullScreen.swift):
        // lowered for it, the row beside the notch went black at once as the video began to grow (recorded).
        if PageFullScreen.active { return .statusBar }
        return window.isKeyWindow || (NSApp.isActive && NSApp.keyWindow == nil) ? .statusBar : .normal
    }

    /// Raised wherever its desktop is; lowered only while its desktop is shown. Left for another desktop, it stays up:
    /// lowered then, it came back at the ordinary level on a swipe to its desktop (macOS shows the desktop first and
    /// makes Backlight active only after), and the hidden menu bar showed black all through the swipe (reported).
    private func settleLevel() {
        guard coverTimer == nil, let window, window.level != restingLevel else { return }
        if restingLevel.rawValue < window.level.rawValue, !window.isOnActiveSpace { return }
        window.level = restingLevel
    }

    private func setEdgesAuto(_ auto: Bool, covering: Bool, because why: @autoclosure () -> String) {
        guard auto != edgesAuto else { return }
        edgesAuto = auto
        if covering { coverMenuBar() }
        setOptions(auto ? BrowserWindow.autoHideOptions : BrowserWindow.hiddenOptions)
        settleLevel()
        Debug.log("edges", "\(auto ? "auto-hiding" : "hidden"): \(why())")
    }

    private func followPointerWithEdges() {
        // Only while this window has the keyboard: with Settings (or another
        // window of the app) in front, hiding the menu bar again raised this
        // window over the Settings window for the moment the cover lasts, and
        // it came back after it (seen: "not key" in the log, then "hidden").
        guard edgeToEdge, NSApp.isActive, let window, window.isKeyWindow, let screen = window.screen else { return }
        // A scrolling screenshot runs to the top pixel: the menu bar and the Dock do not come out meanwhile.
        if scrollShot != nil {
            setEdgesAuto(false, covering: false, because: "scrolling screenshot")
            return
        }
        let frame = screen.frame
        let location = NSEvent.mouseLocation
        let fromTop = frame.maxY - location.y
        let fromDock: CGFloat
        switch dockEdge {
        case "left": fromDock = location.x - frame.minX
        case "right": fromDock = frame.maxX - location.x
        default: fromDock = location.y - frame.minY
        }
        if fromDock <= 1 {
            dockHeld = true
        } else if fromDock > BrowserWindow.dockZone {
            dockHeld = false
        }
        let now = Date()
        var atTop = false
        if fromTop <= 1 || (fromTop <= 4 && edgeSince != nil) {
            atTop = true
            if edgeSince == nil { edgeSince = now }
        } else if let since = edgeSince {
            edgeSince = nil
            if now.timeIntervalSince(since) >= BrowserWindow.pushTime { holdAuto(for: BrowserWindow.heldFor) }
        }
        var held = now < heldUntil
        var barDown = menuBarDown
        if anchor != nil {
            // On the anchor's desktop the menu bar is gone the moment the window stands over it again, so it goes as
            // soon as the pointer is below its row: not a moment later (it stayed for the hold, reported), nor on the
            // next look at it (menuBarMoved).
            let row = screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : (NSApp.mainMenu?.menuBarHeight ?? 24)
            if fromTop > row + 6 {
                held = false
                heldUntil = .distantPast
                barDown = menuOpen
            }
            let auto = atTop || held || dockHeld || barDown
            // Whole points: the row is 37.5 here, and a picture of 39.5 points came out 39 (78 pixels), leaving a
            // pixel row of the strip's black under it (reported, measured).
            let strip = (row + 2).rounded(.up)
            // The Dock out without the menu bar over the row beside the notch (RowCover, showing this window's row as
            // it is): the strip goes up, with the row in it, before the options change.
            if auto, dockHeld, !atTop, !barDown {
                if !rowCover.isShown, let first = rowImage(of: window, row: strip) { rowCover.mirror(first) }
                rowCover.show(on: screen, row: strip)
                mirrorRow(row: strip)
            } else {
                hideRowCover()
            }
            setEdgesAuto(auto, covering: false,
                         because: "\(Int(fromTop)) pt from the top\(atTop ? ", at the edge" : "")\(held ? ", held" : "")\(dockHeld ? ", Dock zone" : "")\(barDown ? ", menu bar down" : "")")
            return
        }
        setEdgesAuto(atTop || held || dockHeld || barDown, covering: fromTop > 60 && !barDown && !held,
                     because: "\(Int(fromTop)) pt from the top\(atTop ? ", at the edge" : "")\(held ? ", held" : "")\(dockHeld ? ", Dock zone" : "")\(barDown ? ", menu bar down" : "")")
    }

    /// The pointer pushed against the top: macOS may be part of the way
    /// through bringing the menu bar down, which hiding again would cut off.
    private func holdAuto(for seconds: TimeInterval) {
        heldUntil = Date().addingTimeInterval(seconds)
        heldTimer?.invalidate()
        heldTimer = Timer.kept(withTimeInterval: seconds + 0.02, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.followPointerWithEdges() }
        }
    }

    /// The strip over the menu bar's row while the Dock is out on the anchor's desktop, kept showing this window's row.
    private let rowCover = RowCover()
    private var rowMirror: Timer?

    typealias CreateImage = @convention(c) (CGRect, CGWindowListOption, CGWindowID, CGWindowImageOption) -> Unmanaged<CGImage>?
    /// CGWindowListCreateImage: out of the SDK's headers since macOS 15, still in CoreGraphics; for a window of the
    /// app's own it needs no screen recording permission (measured).
    static let createImage: CreateImage? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY),
              let found = dlsym(handle, "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(found, to: CreateImage.self)
    }()

    /// The window's top `row` points as they are on the screen: this window alone, the menu bar or anything else
    /// over it left out.
    private func rowImage(of window: NSWindow, row: CGFloat) -> CGImage? {
        guard let create = BrowserWindow.createImage else { return nil }
        let frame = window.frame
        let top = NSScreen.screens.first?.frame.maxY ?? frame.maxY
        let rect = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: row)
        return create(rect, .optionIncludingWindow, CGWindowID(window.windowNumber), [.bestResolution, .boundsIgnoreFraming])?.takeRetainedValue()
    }

    /// The row into the strip 30 times a second while it is up, so what the page does there goes on showing. It costs
    /// about 4% of a core here and 10% in the window server, for the seconds the Dock is out (measured at 60 a second).
    private func mirrorRow(row: CGFloat) {
        guard rowMirror == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window, self.rowCover.isShown,
                      let image = self.rowImage(of: window, row: row) else { return }
                self.rowCover.mirror(image)
            }
        }
        RunLoop.main.add(Hooks.keep(timer), forMode: .common)
        rowMirror = timer
    }

    private func hideRowCover() {
        rowMirror?.invalidate()
        rowMirror = nil
        rowCover.hide()
    }

    /// ⇧⌘W and the red button: its pages are asked first (Leaving).
    func windowShouldClose(_ sender: NSWindow) -> Bool { Headless.on || Leaving.mayClose(self) }

    func windowWillClose(_ notification: Notification) {
        // Before anything is taken down: its tabs, and where it stood outside full screen.
        Session.keepClosed(self)
        window?.removeChildWindow(clockPanel)
        clockPanel.orderOut(nil)
        hideRowCover()
        rowCover.remove()
        if edgeToEdge { setOptions([]) }
        if let anchor { self.anchor = nil; letGo(anchor) }
        toastTimer.invalidate()
        monitors.forEach(Hooks.unmonitor)
        monitors = []
        menuBarWatch?.invalidate()
        coverTimer?.invalidate()
        Trail.noteCounted("window.closing", ["here": shell.allTabs.count, "frozen_here": shell.allTabs.filter(\.isFrozen).count])
        for tab in shell.allTabs {
            Extensions.shared.closed(tab, windowClosing: true)
            tab.discard()
        }
        shell.tabs = []
        shell.parked = [:]
        Windows.closed(self)
        Session.touch()
        // The tabs going makes SwiftUI draw the bars once more, at the end of this turn, and they read this window. Closed
        // from a page's answer or a sheet's, nothing else held it that long, and the app went down with it (tried).
        Timer.once(after: 1) { withExtendedLifetime(self) {} }
    }

    // MARK: - an update passing the window on (Handover)

    /// The core taking over builds its own window round this one. Everything carried is values, AppKit's and WebKit's
    /// objects, and the shell's: nothing the next core would have to read as one of this core's types.
    convenience init(adopting d: NSDictionary) {
        self.init(with: d["window"] as! ShellWindow)
        adopt(d)
    }

    /// Why this window can't be passed on just now, or nil: what is open or under way here and would be lost.
    var busy: String? {
        if inTransit || frameAnimation != nil { return "full screen is changing" }
        if scrollShot != nil || shooting { return "a screenshot is being taken" }
        // Its page would be made anew, and what is typed in it lost.
        if extensionPopup?.isShown == true { return "an extension's popup is open" }
        // A page's question stays up across an update (its answer still reaches the page); Backlight's own sheets don't.
        if let sheet = window?.attachedSheet, sheet.identifier != Dialogs.pageSheet { return "a sheet is up" }
        return nil
    }

    func carried() -> NSMutableDictionary {
        let d = NSMutableDictionary()
        guard let window = window as? ShellWindow else { return d }
        d["window"] = window
        d["stand"] = stand
        d["anchor"] = anchor?.nsWindow
        d["windowedFrame"] = windowedFrame.map { NSValue(rect: $0) }
        d["behaviorBefore"] = behaviorBeforeAnchor.map { NSNumber(value: $0.rawValue) }
        func states(_ tabs: [Tab]) -> [NSMutableDictionary] {
            tabs.map { tab in
                let state = tab.carried()
                if let opener = tab.opener, let index = tabs.firstIndex(where: { $0 === opener }) { state["opener"] = index }
                if let web = tab.webView, let at = page.subviews.firstIndex(of: web) {
                    state["inPage"] = at
                    state["hidden"] = web.isHidden
                } else if let web = tab.webView, web.fullscreenState != .notInFullscreen,
                          let at = page.subviews.firstIndex(where: { $0.className == "WKFullScreenPlaceholderView" }) {
                    state["inPage"] = at
                    state["holder"] = page.subviews[at]
                }
                return state
            }
        }
        d["profile"] = shell.profile.id.uuidString
        d["tabs"] = states(shell.tabs)
        d["selected"] = shell.selected.flatMap { selected in shell.tabs.firstIndex { $0 === selected } }
        d["parked"] = shell.parked.map { id, parked -> NSDictionary in
            let saved = NSMutableDictionary()
            saved["profile"] = id.uuidString
            saved["tabs"] = states(parked.tabs)
            saved["selected"] = parked.selected.flatMap { selected in parked.tabs.firstIndex { $0 === selected } }
            return saved
        }
        if let split = shell.split, let first = shell.tabs.firstIndex(where: { $0 === split.first }),
           let second = shell.tabs.firstIndex(where: { $0 === split.second }) {
            d["split"] = [Double(first), Double(second), Double(split.ratio)]
        }
        d["recent"] = recent.map(\.uuidString)
        // The page had the keyboard: it is given back to it.
        if let web = shell.selected?.webView, let first = window.firstResponder as? NSView, first.isDescendant(of: web) { d["typing"] = true }
        // A Web Inspector docked in the page's view goes with its page.
        d["docked"] = shell.allTabs.compactMap { tab -> NSDictionary? in
            guard let web = tab.webView, web.superview === page, let inspector = Develop.inspector(of: web),
                  let view = inspector.value(forKey: "inspectorWebView") as? NSView, view.superview === page else { return nil }
            return ["view": view, "frame": NSValue(rect: view.frame), "mask": view.autoresizingMask.rawValue, "web": web,
                    "webFrame": NSValue(rect: web.frame), "webMask": web.autoresizingMask.rawValue]
        }
        d["ui"] = carriedInterface()
        return d
    }

    /// What is open over the page, to be opened again by the next core: the address field and what is typed in it,
    /// a panel, the finding, the popovers under the bar, a peek, an extension's window.
    private func carriedInterface() -> NSDictionary {
        let d = NSMutableDictionary()
        // The bars brought out by the pointer, or by a key, stay out.
        d["shown"] = [shell.sidebarShown, shell.topBarShown]
        if let omnibox, let asking = shell.asking {
            var ask: [String: Any] = ["kind": asking == .address ? "address" : asking == .newTab(privately: true) ? "private" : "new", "atTop": newTabAtTop]
            if let below = newTabBelow, let index = shell.tabs.firstIndex(of: below) { ask["below"] = index }
            if let group = pendingGroup { ask["group"] = group.id.uuidString }
            if let chip = shell.askChip { ask["chip"] = chip }
            ask.merge(typed(in: omnibox)) { $1 }
            d["ask"] = ask
        }
        if shell.editingAddress { d["editing"] = typed(in: nil) }
        if let panel = shell.panel, panel != .popout, let panelHost { d["panel"] = typed(in: panelHost).merging(["name": panel.rawValue]) { $1 } }
        if shell.finding { d["find"] = typed(in: findHost).merging(["text": shell.find.text, "typing": typingInFind]) { $1 } }
        if shell.downloadsOpen { d["downloads"] = downloadsShownByApp }
        if shell.siteInfoOpen { d["siteInfo"] = true }
        if let view = peekView {
            let peek = NSMutableDictionary()
            peek["tab"] = view.tab.carried()
            if let opener = peekOpener, let index = shell.tabs.firstIndex(of: opener) { peek["opener"] = index }
            d["peek"] = peek
        }
        if let popout = shell.popout, shell.panel == .popout {
            d["popout"] = ["tab": popout.tab.carried(), "size": NSValue(size: popout.size), "stand": popout.stand]
        }
        return d
    }

    /// What is typed in a field of `host` (or in whichever has the keyboard) and what of it is chosen.
    private func typed(in host: NSView?) -> [String: Any] {
        if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor, host.map({ editor.isDescendant(of: $0) }) ?? true {
            let range = editor.selectedRange()
            return ["text": editor.string, "from": range.location, "length": range.length]
        }
        func field(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for sub in view.subviews { if let found = field(sub) { return found } }
            return nil
        }
        guard let text = host.flatMap(field)?.stringValue else { return [:] }
        return ["text": text, "from": (text as NSString).length, "length": 0]
    }

    /// The selection put back in the field that has the keyboard, once it has it.
    private func reselect(_ d: [String: Any]) {
        guard let from = d["from"] as? Int, let length = d["length"] as? Int else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let editor = self?.window?.firstResponder as? NSTextView, editor.isFieldEditor, from + length <= (editor.string as NSString).length else { return }
            editor.setSelectedRange(NSRange(location: from, length: length))
        }
    }

    private func takeInterface(_ d: NSDictionary) {
        if let shown = d["shown"] as? [Bool], shown.count == 2, shown[0] || shown[1] {
            shell.sidebarShown = shown[0]
            shell.topBarShown = shown[1]
            layout(animated: false)
        }
        if let ask = d["ask"] as? [String: Any] {
            let kind = ask["kind"] as? String
            shell.carriedText = ask["text"] as? String
            shell.askChip = ask["chip"] as? String
            self.ask(kind == "address" ? .address : .newTab(privately: kind == "private"), atTop: ask["atTop"] as? Bool ?? false)
            if let index = ask["below"] as? Int, shell.tabs.indices.contains(index) { newTabBelow = shell.tabs[index] }
            if let group = ask["group"] as? String { pendingGroup = shell.tabs.compactMap(\.group).first { $0.id.uuidString == group } }
            reselect(ask)
        }
        if let editing = d["editing"] as? [String: Any] {
            shell.carriedText = editing["text"] as? String
            // Once the bar is there to see it change.
            DispatchQueue.main.async { [weak self] in
                self?.shell.editingAddress = true
                self?.layout(animated: false)
                self?.reselect(editing)
            }
        }
        if let panel = d["panel"] as? [String: Any], let name = (panel["name"] as? String).flatMap(Panel.init(rawValue:)) {
            shell.carriedText = panel["text"] as? String
            showPanel(name)
            reselect(panel)
        }
        if let find = d["find"] as? [String: Any] {
            shell.find.text = find["text"] as? String ?? ""
            findInPage(nil)
            if find["typing"] as? Bool != true, let web = shownWeb {
                DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(web) }
            } else {
                reselect(find)
            }
        }
        if let peek = d["peek"] as? NSDictionary, let state = peek["tab"] as? NSDictionary {
            var groups: [String: TabGroup] = [:]
            let tab = Tab(adopting: state, groups: &groups)
            let opener = (peek["opener"] as? Int).flatMap { shell.tabs.indices.contains($0) ? shell.tabs[$0] : nil }
            tab.host = self
            tab.profile = shell.profile
            if let web = tab.webView { showPeek(tab, web, from: opener) }
        }
        if let popout = d["popout"] as? NSDictionary, let state = popout["tab"] as? NSDictionary, let size = (popout["size"] as? NSValue)?.sizeValue {
            var groups: [String: TabGroup] = [:]
            let tab = Tab(adopting: state, groups: &groups)
            tab.host = self
            adoptPopout(tab, size: size, stand: popout["stand"])
        }
        // The popovers hang from buttons that are not there until the bar is laid out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            if let byApp = d["downloads"] as? Bool {
                self.shell.downloadsOpen = true
                self.downloadsShownByApp = byApp
                if byApp { self.putDownloadsAway(after: 4) }
            }
            if d["siteInfo"] as? Bool == true { self.shell.siteInfoOpen = true }
            self.layout(animated: false)
        }
    }

    /// Lets go of the window and its pages without closing anything.
    func release() {
        guard let window = window as? ShellWindow else { return }
        window.delegate = nil
        window.onFullScreen = nil
        for child in window.childWindows ?? [] {
            window.removeChildWindow(child)
            child.orderOut(nil)
        }
        hideRowCover()
        rowCover.remove()
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let lights { NotificationCenter.default.removeObserver(lights) }
        frameWait = nil
        mirrorWait = nil
        onKept = nil
        anchor?.release()
        anchor = nil
        peekView?.tab.release()
        peekView?.removeFromSuperview()
        peekView = nil
        shell.popout?.tab.release()
        monitors.forEach(Hooks.unmonitor)
        monitors = []
        if let monitor = splitMonitor { Hooks.unmonitor(monitor) }
        splitMonitor = nil
        toastTimer.invalidate()
        for timer in Array(revealing.values) + Array(hiding.values) { timer.invalidate() }
        for tab in shell.allTabs { tab.release() }
        standing = nil
        window.hooks = nil
        self.window = nil
    }

    private func adopt(_ d: NSDictionary) {
        guard let window = window as? ShellWindow else { return }
        // Extensions know the window and its tabs already: what they were given for each is pointed here.
        standing = ExtensionStand.adopt(d["stand"], for: self) as? any WKWebExtensionWindow
        windowedFrame = (d["windowedFrame"] as? NSValue)?.rectValue
        behaviorBeforeAnchor = (d["behaviorBefore"] as? NSNumber).map { NSWindow.CollectionBehavior(rawValue: $0.uintValue) }
        shell.fullScreen = window.edgeToEdge || window.styleMask.contains(.fullScreen)
        clockSettled = window.edgeToEdge
        shell.profile = Profiles.shared.profile(id: (d["profile"] as? String).flatMap(UUID.init(uuidString:))) ?? Profiles.main
        var pages: [(at: Int, web: WKWebView, hidden: Bool)] = []
        var moved: [Tab] = []
        var holders: [ObjectIdentifier: NSView] = [:]
        var readers: [Tab] = []
        func tabs(_ states: [NSDictionary], profile: Profile) -> [Tab] {
            var groups: [String: TabGroup] = [:]
            let made = states.map { state -> Tab in
                let tab = Tab(adopting: state, groups: &groups)
                tab.host = self
                tab.profile = profile
                if let place = state["reader"] as? Double {
                    tab.readerState.place = place
                    readers.append(tab)
                }
                if let at = state["inPage"] as? Int, let web = tab.webView {
                    pages.append((at, web, state["hidden"] as? Bool ?? false))
                    if let holder = state["holder"] as? NSView { holders[ObjectIdentifier(web)] = holder }
                }
                if (state["flags"] as? [String: Bool])?["autoPicture"] == true { moved.append(tab) }
                return tab
            }
            for (tab, state) in zip(made, states) {
                if let index = state["opener"] as? Int, made.indices.contains(index) { tab.opener = made[index] }
            }
            return made
        }
        shell.tabs = tabs(d["tabs"] as? [NSDictionary] ?? [], profile: shell.profile)
        for parked in d["parked"] as? [NSDictionary] ?? [] {
            guard let profile = Profiles.shared.profile(id: (parked["profile"] as? String).flatMap(UUID.init(uuidString:))) else { continue }
            let kept = tabs(parked["tabs"] as? [NSDictionary] ?? [], profile: profile)
            shell.parked[profile.id] = ParkedTabs(tabs: kept, selected: (parked["selected"] as? Int).flatMap { kept.indices.contains($0) ? kept[$0] : nil })
        }
        if let anchored = d["anchor"] as? SpaceAnchor.Window {
            let anchor = SpaceAnchor(adopting: anchored)
            self.anchor = anchor
            watch(anchor)
            anchor.mirrorShown = false
            anchor.mirror(window)
        }
        lights?.refresh()
        layout(animated: false)
        for entry in pages.sorted(by: { $0.at < $1.at }) {
            // A page in its own full screen is in WebKit's window; what holds its place here goes back where it was.
            if let holder = holders[ObjectIdentifier(entry.web)] {
                holder.frame = page.bounds
                holder.autoresizingMask = [.width, .height]
                page.addSubview(holder)
                continue
            }
            entry.web.frame = page.bounds
            entry.web.autoresizingMask = [.width, .height]
            page.addSubview(entry.web)
            entry.web.isHidden = entry.hidden
        }
        for docked in d["docked"] as? [NSDictionary] ?? [] {
            guard let view = docked["view"] as? NSView, let web = docked["web"] as? WKWebView,
                  let frame = (docked["frame"] as? NSValue)?.rectValue, let webFrame = (docked["webFrame"] as? NSValue)?.rectValue else { continue }
            view.frame = frame
            view.autoresizingMask = NSView.AutoresizingMask(rawValue: docked["mask"] as? UInt ?? 0)
            page.addSubview(view)
            web.autoresizingMask = NSView.AutoresizingMask(rawValue: docked["webMask"] as? UInt ?? 0)
            web.frame = webFrame
        }
        recent = (d["recent"] as? [String] ?? []).compactMap(UUID.init(uuidString:))
        let selected = (d["selected"] as? Int).flatMap { shell.tabs.indices.contains($0) ? shell.tabs[$0] : nil }
        if let split = d["split"] as? [Double], split.count == 3, shell.tabs.indices.contains(Int(split[0])), shell.tabs.indices.contains(Int(split[1])) {
            let first = shell.tabs[Int(split[0])], second = shell.tabs[Int(split[1])]
            select(first)
            splitWith(second)
            shell.split?.ratio = CGFloat(split[2])
            applySplit()
            if selected === second { select(second) }
        } else {
            select(selected)
        }
        for tab in moved { PiP.adopt(movedItself: tab) }
        for tab in readers { openReader(of: tab) }
        if d["typing"] as? Bool == true, let web = shell.selected?.webView { window.makeFirstResponder(web) }
        takeInterface(d["ui"] as? NSDictionary ?? [:])
        if window.edgeToEdge {
            settleLevel()
            followWithMirror()
            showClock()
        }
    }
}

/// A handle for moving the window by its top (asked for: in a window the edges were too thin to take it by). Near the top
/// edge, where nothing else comes out of it, a line fades in along the window's top and round its upper corners,
/// fading down the sides, as a frame round the part that is held (a pill along one edge looked like something else:
/// reported); while it shows, a 12-point strip there moves the window. The outermost points stay macOS's, for resizing.
final class GrabFrame: NSView {
    enum Side { case top }

    /// The edges it may show at, chosen by the window's layout.
    var allowed: Set<Side> = [] { didSet { if let side = shown, !allowed.contains(side) { show(nil) } } }
    private(set) var shown: Side?
    /// How near the edge the pointer comes before the line shows.
    static let reach: CGFloat = 14
    /// How wide the strip that takes the drag is.
    static let grip: CGFloat = 12
    /// The window's corner radius (measured from a picture of the window: 16 points).
    static let corner: CGFloat = 16
    /// How far down the sides the line goes before it has faded out.
    static let drop: CGFloat = 44
    private let rim = CAShapeLayer()
    private let fade = CAGradientLayer()
    private var waiting: Timer?
    private var pending: Side?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        rim.fillColor = nil
        rim.lineWidth = 4.5
        rim.lineCap = .round
        rim.strokeColor = CGColor(gray: 0.5, alpha: 0.8)
        rim.opacity = 0
        fade.colors = [CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 1), CGColor(gray: 0, alpha: 0)]
        rim.mask = fade
        layer?.addSublayer(rim)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }

    /// The pointer is at `point` (in this view's coordinates), or gone (nil).
    func follow(_ point: NSPoint?) {
        guard let point, bounds.contains(point) else { return wait(for: nil) }
        let near = allowed.contains(.top) && bounds.maxY - point.y <= Self.reach ? Side.top : nil
        if near == shown { waiting?.invalidate(); waiting = nil; pending = nil; return }
        if near == nil { return show(nil) }
        wait(for: near)
    }

    private func wait(for side: Side?) {
        guard side != pending || side == nil else { return }
        waiting?.invalidate()
        waiting = nil
        pending = side
        guard let side else { return show(nil) }
        waiting = Timer.kept(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.pending == side else { return }
                self.pending = nil
                self.waiting = nil
                self.show(side)
            }
        }
    }

    /// The window's top and upper corners, a little in from the edge, down the sides as far as `drop`.
    private func outline() -> CGPath {
        let inset = rim.lineWidth / 2 + 0.5
        let r = Self.corner - inset
        let left = inset, right = bounds.maxX - inset, top = bounds.maxY - inset
        let bottom = top - r - Self.drop
        let path = CGMutablePath()
        path.move(to: CGPoint(x: left, y: bottom))
        path.addLine(to: CGPoint(x: left, y: top - r))
        path.addArc(tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: left + r, y: top), radius: r)
        path.addLine(to: CGPoint(x: right - r, y: top))
        path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: top - r), radius: r)
        path.addLine(to: CGPoint(x: right, y: bottom))
        return path
    }

    private func show(_ side: Side?) {
        guard side != shown else { return }
        shown = side
        Debug.log("grab", side == nil ? "none" : "top")
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        if side != nil {
            CATransaction.setDisableActions(true)
            rim.frame = bounds
            rim.path = outline()
            fade.frame = bounds
            // Whole along the top and round the corners, gone by the end of the sides.
            let height = max(bounds.height, 1)
            let cornerEnd = Double(1 - Self.corner / height), sideEnd = Double(1 - (Self.corner + Self.drop) / height)
            fade.startPoint = CGPoint(x: 0.5, y: 1)
            fade.endPoint = CGPoint(x: 0.5, y: 0)
            fade.locations = [0, NSNumber(value: 1 - cornerEnd), NSNumber(value: 1 - sideEnd)]
            CATransaction.commit()
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.15)
            rim.opacity = 1
        } else {
            rim.opacity = 0
        }
        CATransaction.commit()
    }

    /// The strip that takes the drag while the line shows.
    private var strip: NSRect { NSRect(x: 3, y: bounds.maxY - Self.grip - 2, width: bounds.width - 6, height: Self.grip) }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard shown != nil, let superview else { return nil }
        return strip.contains(convert(point, from: superview)) ? self : nil
    }

    /// A press in the strip while the line shows, which moves the window. Asked by the window before AppKit sees the
    /// press: at the window's top, in the title bar's place, AppKit kept it for itself and the view never had it
    /// (measured: hit, no mouseDown, the window still).
    func takes(_ event: NSEvent) -> Bool {
        shown != nil && strip.contains(convert(event.locationInWindow, from: nil))
    }
}

/// The window's ground (the blurred desktop where no page is): taken by, it moves the window, as macOS's own
/// windows' backgrounds do (in a layout with the page set in from the edges, that border was the one place to hold).
final class Ground: NSGlassEffectView {
    override var mouseDownCanMoveWindow: Bool { true }
}

/// The window's content view: lays its children out when resized and says
/// when the pointer leaves the window.
final class RootView: NSView {
    var onLayout: (() -> Void)?
    var onExit: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseExited(with event: NSEvent) {
        onExit?()
    }
}

/// The browser's window: its full screen may be Backlight's own (see BrowserWindow.coversNotch), which covers the
/// menu bar's place. The class is the shell's (BLWindow), as the window outlives a core; what it does is here.
typealias ShellWindow = BLWindow

extension BLWindow {
    /// Takes the request and answers whether it did; otherwise macOS's own.
    var onFullScreen: (() -> Bool)? {
        get { (hooks as? WindowHooks)?.onFullScreen }
        set { (hooks as? WindowHooks)?.onFullScreen = newValue }
    }
}

final class WindowHooks: NSObject, BLWindowHooks {
    var onFullScreen: (() -> Bool)?

    /// In Backlight's own full screen the window has square corners: the screen's own curve at the top, square at the
    /// bottom, as the screen is. AppKit rounds a titled window's corners whatever it is told (its private radius, set or
    /// overridden, changed nothing: measured), so the window leaves its title bar off meanwhile; the top bar draws its
    /// own traffic lights there anyway.
    func window(_ window: BLWindow, edgeToEdgeChanged square: Bool) {
        // Changing the style hands the keyboard back to the window itself.
        let responder = window.firstResponder
        defer { if let responder, responder !== window.firstResponder { window.makeFirstResponder(responder) } }
        if square {
            window.titledStyle = window.styleMask
            // Not resizable either: at the screen's edges the pointer turned into a resize arrow.
            window.styleMask.remove([.titled, .resizable])
            // Nor a shadow: its 1-point outline ran round the screen's edges.
            window.hasShadow = false
        } else if window.titledStyle.rawValue != 0 {
            window.styleMask = window.titledStyle
            window.hasShadow = true
            window.titledStyle = []
        }
    }

    /// AppKit gives a child window its parent's level whenever the parent's changes: the clock's window (ClockPanel)
    /// is put back over the strip that covers the menu bar's row (RowCover, at the status bar's level), where the
    /// Dock out took it under the strip, the clock gone (measured).
    func windowLevelChanged(_ window: BLWindow) {
        window.childWindows?.forEach { if let clock = $0 as? ClockPanel { clock.level = ClockPanel.over } }
    }

    /// A press on the handle at the window's top (GrabFrame) moves the window.
    func window(_ window: BLWindow, send event: NSEvent, next: @escaping (NSEvent) -> Void) {
        if event.type == .leftMouseDown, let grab = window.contentView?.subviews.lazy.compactMap({ $0 as? GrabFrame }).first,
           grab.takes(event) {
            NSCursor.closedHand.push()
            window.performDrag(with: event)
            NSCursor.pop()
            return
        }
        next(event)
    }

    /// Without a title bar there is no close button, and AppKit would only beep.
    func window(_ window: BLWindow, performCloseNext next: @escaping () -> Void) {
        guard !window.styleMask.contains(.titled) else { return next() }
        if window.delegate?.windowShouldClose?(window) ?? true { window.close() }
    }

    func window(_ window: BLWindow, toggleFullScreenNext next: @escaping () -> Void) {
        Trail.note("fullscreen.toggle")
        if onFullScreen?() != true { next() }
    }

    func window(_ window: BLWindow, validate item: NSMenuItem, next: @escaping () -> Bool) -> Bool {
        if item.action == #selector(NSWindow.toggleFullScreen(_:)) {
            item.title = window.edgeToEdge || window.styleMask.contains(.fullScreen) ? "Exit Full Screen" : "Enter Full Screen"
            return true
        }
        return next()
    }
}

/// The clock that stands in for the menu bar's while full screen hides it.
struct MenuBarClock: View {
    var body: some View {
        Text(Minute.shared.now, format: .dateTime.hour().minute())
            .font(.system(size: 13, weight: .medium))
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            // Apple's glass, of what is under the clock's own window (ClockPanel): the page, or with the Dock touched the
            // strip showing the page's row (RowCover), the same either way.
            .glassEffect(.regular, in: .capsule)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
    }
}

/// The time to the minute, for the clocks, moved on at each minute's start. It took the place of SwiftUI's
/// TimelineView(.everyMinute): Swift's check that the clock's closure ran on the main actor, made as TimelineView
/// called it from inside SwiftUI's update, crashed on the main thread itself (EXC_BAD_ACCESS reading an executor in
/// swift_task_isCurrentExecutor, at 16:35:00 on 2026-11-27, after two days running; reported).
@MainActor
@Observable
final class Minute {
    static let shared = Minute()
    private(set) var now = Date()
    @ObservationIgnored private var timer: Timer?

    private init() {
        schedule()
        // The Mac's clock or time zone changed, or it woke: the time and the next minute again.
        for name in [NSNotification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            NotificationCenter.default.watch(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Minute.shared.tick() }
            }
        }
        NSWorkspace.shared.notificationCenter.watch(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Minute.shared.tick() }
        }
    }

    private func tick() {
        now = Date()
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        let next = Calendar.current.nextDate(after: Date(), matching: DateComponents(second: 0), matchingPolicy: .nextTime)
            ?? Date().addingTimeInterval(60)
        let timer = Timer(fire: next, interval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { Minute.shared.tick() }
        }
        RunLoop.main.add(Hooks.keep(timer), forMode: .common)
        self.timer = timer
    }
}

/// Shows the clock but lets every click through to the page under it.
/// A hosting view that stands over the page and keeps every event that falls inside its frame. SwiftUI hands a
/// mouse event that none of its views took (a click on the glass between two buttons, a scroll over a part with
/// nothing to scroll) to the view behind, by calling the same method on it (`NSHostingView.mouseDown`, measured:
/// it ended in the page's `WKWebView.mouseDown`), so a click on an empty part of the sidebar pressed a link of
/// the page under it. Its answer to hitTest cannot stop that; the view it forwards to can: a ClickShield stands
/// just below it, the same size, and the events that are forwarded end there.
final class SolidHost<V: View>: NSHostingView<V> {
    private var shield: ClickShield?
    private var frameWatch: (any NSObjectProtocol)?
    /// A click let go here, after SwiftUI has had it.
    var onClick: (() -> Void)?

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onClick?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let hit = super.hitTest(point) { return hit }
        guard !isHidden, alphaValue > 0.01, bounds.contains(convert(point, from: superview)) else { return nil }
        return self
    }

    /// The shield goes back to just below the host: for a host that is put somewhere else than the top of its
    /// superview after it came in (the shield is set below it at the moment it comes in).
    func placeShield() {
        guard let superview, let shield else { return }
        superview.addSubview(shield, positioned: .below, relativeTo: self)
    }

    override var isHidden: Bool {
        didSet { shield?.isHidden = isHidden }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        shield?.removeFromSuperview()
        shield = nil
        frameWatch.map(NotificationCenter.default.removeObserver)
        frameWatch = nil
        guard let superview else { return }
        let shield = ClickShield(frame: frame)
        shield.isHidden = isHidden
        superview.addSubview(shield, positioned: .below, relativeTo: self)
        self.shield = shield
        postsFrameChangedNotifications = true
        frameWatch = NotificationCenter.default.watch(forName: NSView.frameDidChangeNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.shield?.frame = self.frame } }
        }
    }
}

/// A view that takes every mouse event inside it and does nothing with it (see SolidHost).
final class ClickShield: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        isHidden || !bounds.contains(convert(point, from: superview)) ? nil : self
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func rightMouseDragged(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func otherMouseDragged(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func magnify(with event: NSEvent) {}
}

final class ClockHost: NSHostingView<MenuBarClock> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The full-screen clock in a window of its own, a child of the browser's, over it and over the strip that stands
/// over the menu bar's row while the Dock is out (RowCover). In the browser's window, its glass looked at what is
/// behind that window, macOS's hidden menu bar, black (reported with a photo of the screen); a blur of the window's own
/// page was plain at rest, but the strip, a picture of the row, showed it frosted with the Dock touched (reported with
/// photos). Here the glass is of what is under it on the screen, the page or the strip, live, and the picture of the
/// row leaves it out.
final class ClockPanel: NSPanel {
    static let over = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = Self.over
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        collectionBehavior = [.fullScreenAuxiliary, .transient, .ignoresCycle]
    }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Shows a message but lets every click through to what is under it. It
/// stays once made, a band across the window's width, and took the clicks
/// there: the lower half of the top bar in full screen, the first tabs in
/// the sidebar, the page (SwiftUI's allowsHitTesting doesn't stop the
/// hosting view itself from taking them).
final class ToastHost: NSHostingView<ToastView> {
    /// Only a pill with buttons takes clicks, and only on itself.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let shell = rootView.shell
        guard shell.toast?.actions.isEmpty == false else { return nil }
        var here = convert(point, from: superview)
        if !isFlipped { here.y = bounds.height - here.y }
        guard shell.toastPill.contains(here) else { return nil }
        return super.hitTest(point)
    }

    override var acceptsFirstResponder: Bool { rootView.shell.toast?.actions.isEmpty == false }

    override func keyDown(with event: NSEvent) {
        if !rootView.window.toastKey(event) { super.keyDown(with: event) }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { rootView.window.toastLostKeyboard() }
        return resigned
    }
}

/// The loading line under the notch: seen, never in the way of a click.
final class LoadingHost: NSHostingView<LoadingLine> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// How far the page on show has loaded, in a short line at the top middle
/// of the window (under the notch in full screen, above the top bar).
struct LoadingLine: View {
    let shell: Shell

    var body: some View {
        let tab = shell.selected
        let showing = tab?.isLoading == true
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(Color.white)
                    .frame(width: geo.size.width * max(0.06, min(1, tab?.progress ?? 0)))
                    .animation(.linear(duration: 0.15), value: tab?.progress ?? 0)
            }
        }
        // Seen on a white page too.
        .shadow(color: .black.opacity(0.35), radius: 1.5)
        .opacity(showing ? 1 : 0)
        .animation(.easeOut(duration: 0.25), value: showing)
    }
}

/// A window's frame moved to another over a third of a second, a step with each frame of the screen (its display link),
/// the window laid out at each size on the way: what the person sees dragging its corner, not a picture of it.
@MainActor
final class FrameAnimation: NSObject {
    private let window: NSWindow
    private let from: NSRect
    private let to: NSRect
    private let duration: CFTimeInterval
    private let done: () -> Void
    private var start: CFTimeInterval?
    private var link: CADisplayLink?

    private let step: () -> Void

    init(_ window: NSWindow, to: NSRect, duration: CFTimeInterval = 0.32, each step: @escaping () -> Void = {}, then done: @escaping () -> Void) {
        self.window = window
        self.step = step

        self.from = window.frame
        self.to = to
        self.duration = duration
        self.done = done
        super.init()
        let link = window.keptLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let start = self.start ?? link.timestamp
        self.start = start
        let t = min(1, max(0, (now - start) / duration))
        let eased = FrameAnimation.curve(t)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * eased).rounded() }
        let frame = t >= 1 ? to : NSRect(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY),
                                         width: mix(from.width, to.width), height: mix(from.height, to.height))
        window.setFrame(frame, display: true)
        step()
        guard t >= 1 else { return }
        link.invalidate()
        self.link = nil
        done()
    }
}

extension FrameAnimation {
    /// WebKit's curve for going into and out of full screen (a cubic Bézier through 0.25,0 and 0,1): it sets off gently
    /// and settles in long. Quick at first instead (a cubic ease-out), the first frame took 15% of the way at once, seen
    /// as a jump (recorded). Solved for x by bisection, then y from the same parameter.
    nonisolated static func curve(_ x: Double) -> Double {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        let (x1, y1, x2, y2) = (0.25, 0.0, 0.0, 1.0)
        func bezier(_ s: Double, _ a: Double, _ b: Double) -> Double {
            let u = 1 - s
            return 3 * u * u * s * a + 3 * u * s * s * b + s * s * s
        }
        var low = 0.0, high = 1.0, s = x
        for _ in 0..<40 {
            s = (low + high) / 2
            if bezier(s, x1, x2) < x { low = s } else { high = s }
        }
        return bezier(s, y1, y2)
    }
}

/// A FrameWait that holds itself until it is over (nothing else to keep it).
@MainActor
final class FrameWaitHolder {
    private var wait: FrameWait?
    private var me: FrameWaitHolder?
    @discardableResult
    init(_ window: NSWindow?, frames: Int, then: @escaping () -> Void) {
        guard let window else { then(); return }
        me = self
        wait = FrameWait(window, frames: frames) { [weak self] in
            then()
            self?.wait = nil
            self?.me = nil
        }
    }
}

/// `then` after the screen has drawn `frames` more frames of a window's display (its display link).
@MainActor
final class FrameWait: NSObject {
    private var left: Int
    private let then: () -> Void
    private var link: CADisplayLink?

    init(_ window: NSWindow, frames: Int, then: @escaping () -> Void) {
        left = frames
        self.then = then
        super.init()
        let link = window.keptLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        left -= 1
        guard left <= 0 else { return }
        link.invalidate()
        self.link = nil
        then()
    }
}

/// The window's content drawn larger or smaller as the window changes size, laid out as it was (its bounds kept at the
/// old size, AppKit scaling it to the frame), and laid out at the new size once, at the end: a page can't be laid out
/// again at every frame of the change (YouTube took 0.3–0.7 s each time, and stood at its old size, black beside it,
/// meanwhile: recorded). Live all the while, a video going on playing. At the end WebKit keeps the window as it looks
/// until the page has been drawn at its new size (its own hold of the window's picture), then shows it at once.
@MainActor
final class ScaledContent {
    private let view: NSView
    private let base: CGSize
    /// The size it is laid out at from the start, when given: the size it ends at.
    private let target: CGSize?
    private var cover: Cover?
    private var coverGone = false
    private var whenCoverGone: (() -> Void)?

    init(_ view: NSView) {
        self.view = view
        base = view.bounds.size
        target = nil
    }

    /// Laid out once, at the size it will end at, as the change begins, and drawn at the view's frame at each step from
    /// there: what the screen showed (a picture of the window, the video live in it) stands over it until the page has
    /// been laid out and drawn at that size, then crossfades, while the window is still changing size. Laid out at the
    /// end instead, the page stood scaled at its old layout for half a second after the window had stopped, and then
    /// changed in a crossfade at rest (reported: it should follow the window as a window dragged by its corner does,
    /// which a page that takes 0.3–0.7 s to lay itself out can't do at each frame).
    init(_ view: NSView, laidOutAt target: CGSize) {
        self.view = view
        base = view.bounds.size
        self.target = target
        begin(target)
    }

    private func begin(_ target: CGSize) {
        let pages = Self.pages(in: view)
        let cover = Self.cover(of: view, pages: pages)
        view.setBoundsSize(target)
        cover?.frame = view.bounds
        cover?.layoutSubtreeIfNeeded()
        cover?.live?.tick()
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        guard let cover else { coverGone = true; return }
        self.cover = cover
        // Held until then (the change's own closures may let go of it first).
        Self.uncover(cover, pages: pages, width: { web in web.frame.width }, watchdog: 1.5) {
            self.cover = nil
            self.coverGone = true
            let then = self.whenCoverGone
            self.whenCoverGone = nil
            then?()
        }
    }

    /// Drawn at the view's frame now, laid out at the old size (or at the size it ends at).
    func follow() {
        let wanted = target ?? base
        guard view.bounds.size != wanted else { return }
        view.setBoundsSize(wanted)
        cover?.frame = view.bounds
        cover?.live?.tick()
    }

    /// Laid out for its size again, behind what the screen shows now (a picture of the window, the video live in it) until
    /// the page has been laid out and drawn at the new size, then crossfaded. Laid out in sight, the page stood at its old
    /// size in a corner for a frame or two, black around it, and the video's box went dark for four or five while its
    /// layer was made again (recorded).
    func end(then: @escaping () -> Void = {}) {
        if target != nil {
            // Laid out at this size from the start: once what stands over it is gone.
            if view.bounds.size != view.frame.size {
                view.setBoundsSize(view.frame.size)
                cover?.frame = view.bounds
                view.needsLayout = true
                view.layoutSubtreeIfNeeded()
            }
            if coverGone { then() } else { whenCoverGone = then }
            return
        }
        let pages = Self.pages(in: view)
        let cover = Self.cover(of: view, pages: pages)
        view.setBoundsSize(view.frame.size)
        // Its frame is in the view's bounds, which have just changed: the whole view again, what is in it scaled along.
        cover?.frame = view.bounds
        cover?.layoutSubtreeIfNeeded()
        cover?.live?.tick()
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()
        guard let cover else { then(); return }
        Self.uncover(cover, pages: pages, width: { web in web.frame.width }, watchdog: 1) { then() }
    }

    /// `then` once each page has been laid out at its width and drawn, and its video has stood still filling its player
    /// and shown a frame (nextVideoFrame); `watchdog` seconds at most.
    static func whenSettled(_ pages: [WKWebView], watchdog: TimeInterval, then: @escaping () -> Void) {
        var waiting = pages.count
        var done = false
        let finish = {
            guard !done else { return }
            done = true
            then()
        }
        let waits = Waits()
        for web in pages {
            whenShown(web, width: web.frame.width) {
                web.callAsyncJavaScript(Self.nextVideoFrame, arguments: [:], in: nil, in: .defaultClient) { _ in
                    MainActor.assumeIsolated {
                        guard let window = web.window else { waiting -= 1; if waiting <= 0 { finish() }; return }
                        waits.list.append(FrameWait(window, frames: 2) {
                            _ = waits
                            waiting -= 1
                            if waiting <= 0 { finish() }
                        })
                    }
                }
            }
        }
        if pages.isEmpty { finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + watchdog) { MainActor.assumeIsolated { finish() } }
    }
    private final class Waits { var list: [FrameWait] = [] }

    /// The cover faded once each page has been laid out at its width and drawn, and a playing video has shown a frame
    /// at its new size (its layer is made again, dark until then: the cover went with the box still dark for three
    /// frames, recorded), and two frames of the screen more; `then` once it is gone. `watchdog`: for a page that
    /// doesn't draw.
    private static func uncover(_ cover: Cover, pages: [WKWebView], width: @escaping (WKWebView) -> CGFloat, watchdog: TimeInterval, then: @escaping () -> Void) {
        var waiting = pages.count
        var done = false
        let finish = {
            guard !done else { return }
            done = true
            // `then` once the cover is gone: a picture of the window taken while it faded had both layouts in it, the
            // old one see-through over the new (shown in the anchor while macOS changed desktops, recorded).
            let done = {
                cover.live?.stop()
                then()
            }
            if !Self.glide(cover, pages: pages, then: done) { Self.fade(cover, then: done) }
        }
        for web in pages {
            Self.whenShown(web, width: width(web)) {
                web.callAsyncJavaScript(Self.nextVideoFrame, arguments: [:], in: nil, in: .defaultClient) { _ in
                    MainActor.assumeIsolated {
                        guard let window = web.window else { waiting -= 1; if waiting <= 0 { finish() }; return }
                        cover.waits.append(FrameWait(window, frames: 2) {
                            waiting -= 1
                            if waiting <= 0 { finish() }
                        })
                    }
                }
            }
        }
        if pages.isEmpty { finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + watchdog) { MainActor.assumeIsolated { finish() } }
    }

    /// A picture of `window` over its content, and `page`'s video live in it where it is: what stands there for a moment
    /// while the content moves to another window.
    static func liveCover(over window: NSWindow, page web: WKWebView?) -> NSView? {
        guard let content = window.contentView, let create = BrowserWindow.createImage else { return nil }
        let frame = window.frame, top = NSScreen.screens.first?.frame.maxY ?? frame.maxY
        guard let image = create(CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height), .optionIncludingWindow,
                                 CGWindowID(window.windowNumber), [.bestResolution, .boundsIgnoreFraming])?.takeRetainedValue() else { return nil }
        let cover = LiveCover(frame: content.bounds)
        cover.wantsLayer = true
        cover.layer?.contents = image
        cover.layer?.contentsGravity = .resize
        if let web, let rect = LiveVideo.videoRect(in: web), let layer = web.layer, let root = content.layer, web.window === window {
            let box = NSView(frame: layer.convert(rect, to: root))
            box.wantsLayer = true
            box.layer?.backgroundColor = NSColor.black.cgColor
            cover.addSubview(box)
            cover.live = LiveVideo(web, in: box)
        }
        content.addSubview(cover, positioned: .above, relativeTo: nil)
        return cover
    }

    /// A picture of `source` where it is on the screen, over `target`'s content, and `page`'s video live in it.
    static func liveCover(of source: NSWindow, into target: NSWindow, page web: WKWebView?, still: CGImage? = nil) -> NSView? {
        guard let content = target.contentView, let create = BrowserWindow.createImage else { return nil }
        let frame = source.frame, top = NSScreen.screens.first?.frame.maxY ?? frame.maxY
        guard let image = create(CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height), .optionIncludingWindow,
                                 CGWindowID(source.windowNumber), [.bestResolution, .boundsIgnoreFraming])?.takeRetainedValue() else { return nil }
        let cover = LiveCover(frame: content.convert(target.convertFromScreen(frame), from: nil))
        cover.wantsLayer = true
        cover.layer?.contents = image
        cover.layer?.contentsGravity = .resize
        if let web, web.window === source, let rect = LiveVideo.videoRect(in: web), let layer = web.layer,
           let sourceRoot = source.contentView?.layer {
            let inSource = layer.convert(rect, to: sourceRoot)
            let box = NSView(frame: cover.convert(inSource, from: cover))
            box.wantsLayer = true
            box.layer?.backgroundColor = NSColor.black.cgColor
            // The video's frame under the mirror, whose first frames come a few frames late in another window (the box
            // was black for four, recorded).
            box.layer?.contents = still
            box.layer?.contentsGravity = .resizeAspect
            cover.addSubview(box)
            cover.live = LiveVideo(web, in: box)
        }
        content.addSubview(cover, positioned: .above, relativeTo: nil)
        return cover
    }

    final class LiveCover: NSView {
        var live: LiveVideo?
        override func removeFromSuperview() {
            live?.stop()
            live = nil
            super.removeFromSuperview()
        }
    }

    /// Waits for a playing video's next frame shown (0.5 s at most); at once without one.
    /// Waits until the page's largest video has kept its box for ten frames and then shown a frame (1.5 s at most):
    /// YouTube sizes its player again a while after the page is laid out at a new size, and uncovered before, the video
    /// stood small in a black box for a third of a second (recorded).
    private static let nextVideoFrame = """
    return await new Promise((resolve) => {
      let last = '', same = 0, over = false;
      const done = (why) => { if (!over) { over = true; resolve(why); } };
      setTimeout(() => done('timer'), 1500);
      const tick = () => {
        if (over) return;
        let v = null, seen = 0;
        for (const e of document.querySelectorAll('video')) {
          const r = e.getBoundingClientRect();
          if (r.width * r.height > seen) { seen = r.width * r.height; v = e; }
        }
        if (!v) return done('none');
        const r = v.getBoundingClientRect(), key = [r.left, r.top, r.width, r.height].map(Math.round).join(',') + ',' + v.videoWidth;
        // And it fills its player (the nearest box around it larger than it, one way at least): YouTube keeps the video
        // at its old size in a player already at the new one, black around it, for a while (recorded).
        let box = v.parentElement;
        for (let i = 0; box && i < 4; i++, box = box.parentElement) {
          const b = box.getBoundingClientRect();
          if (b.width > r.width + 2 || b.height > r.height + 2) break;
        }
        const b = box ? box.getBoundingClientRect() : r;
        const fills = !box || Math.abs(b.width - r.width) <= 2 || Math.abs(b.height - r.height) <= 2;
        same = key === last && fills ? same + 1 : 0;
        last = key;
        if (same >= 10) {
          if (v.paused || !v.requestVideoFrameCallback) return done('still');
          v.requestVideoFrameCallback(() => done('framed'));
          return;
        }
        requestAnimationFrame(tick);
      };
      requestAnimationFrame(tick);
    });
    """

    /// What is on the screen now over `view`: a picture of its window, and the shown page's video live where it is (a
    /// picture of a window has a video's box empty).
    private final class Cover: NSView {
        var live: LiveVideo?
        var waits: [FrameWait] = []
        /// The picture of the window, and the video's box over it.
        var picture: CALayer?
        weak var box: NSView?
        var glide: Glide?
    }

    private static func cover(of view: NSView, pages: [WKWebView]) -> Cover? {
        guard let window = view.window, let create = BrowserWindow.createImage else { return nil }
        let frame = window.frame, top = NSScreen.screens.first?.frame.maxY ?? frame.maxY
        guard let image = create(CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height), .optionIncludingWindow,
                                 CGWindowID(window.windowNumber), [.bestResolution, .boundsIgnoreFraming])?.takeRetainedValue() else { return nil }
        let cover = Cover(frame: view.bounds)
        cover.autoresizesSubviews = true
        cover.wantsLayer = true
        cover.autoresizingMask = [.width, .height]
        let picture = CALayer()
        picture.frame = cover.bounds
        picture.contents = image
        picture.contentsGravity = .resize
        picture.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        cover.layer?.addSublayer(picture)
        cover.picture = picture
        view.addSubview(cover, positioned: .above, relativeTo: nil)
        // The video where it shows now (its layer, as WebKit hands it over, in the window's coordinates).
        for web in pages {
            guard let rect = LiveVideo.videoRect(in: web), let root = view.layer, let layer = web.layer else { continue }
            let box = NSView(frame: cover.convert(layer.convert(rect, to: root), from: view))
            box.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin, .width, .height]
            box.wantsLayer = true
            box.layer?.backgroundColor = NSColor.black.cgColor
            cover.addSubview(box)
            cover.box = box
            cover.live = LiveVideo(web, in: box, keepsSize: true)
            break
        }
        return cover
    }

    /// The video in the cover moved from where it was to where the page has it now, the rest of the cover (its picture
    /// of the window) fading meanwhile, and the cover gone once the video stands over the page's own: crossfaded as a
    /// whole, the two videos showed see-through over each other in two places, the page's laid out anew beside the
    /// sidebar (recorded). False when there is no video to move.
    private static func glide(_ cover: Cover, pages: [WKWebView], then: @escaping () -> Void) -> Bool {
        guard let box = cover.box, let view = cover.superview, view.layer != nil,
              let web = pages.first(where: { LiveVideo.videoRect(in: $0) != nil }), let layer = web.layer,
              let rect = LiveVideo.videoRect(in: web), let picture = cover.picture else { return false }
        _ = rect
        // Where the page has its video, asked again at each step: YouTube lays itself out twice, the video larger and
        // then smaller (the box went to the first and the page's own showed smaller under it, recorded).
        let to = { [weak cover, weak view, weak web] () -> NSRect? in
            guard let cover, let view, let web, let layer = web.layer, let root = view.layer, let rect = LiveVideo.videoRect(in: web) else { return nil }
            return cover.convert(layer.convert(rect, to: root), from: view)
        }
        _ = layer
        let from = box.frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.15
        picture.add(fade, forKey: "fade")
        picture.opacity = 0
        CATransaction.commit()
        cover.glide = Glide(box, from: from, to: to, live: cover.live) {
            cover.removeFromSuperview()
            then()
        }
        return true
    }

    /// A view's frame moved by the screen's frames (its display link), the live video in it following each step.
    @MainActor
    final class Glide: NSObject {
        private let view: NSView
        private let from: NSRect
        private let to: () -> NSRect?
        private var last: NSRect
        private var still = 0
        private var after = 0
        private weak var live: LiveVideo?
        private let done: () -> Void
        private var link: CADisplayLink?
        private var start: CFTimeInterval?

        init(_ view: NSView, from: NSRect, to: @escaping () -> NSRect?, live: LiveVideo?, then done: @escaping () -> Void) {
            last = from
            self.view = view
            self.from = from
            self.to = to
            self.live = live
            self.done = done
            super.init()
            let link = view.keptLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func step(_ link: CADisplayLink) {
            let start = self.start ?? link.timestamp
            self.start = start
            let t = min(1, max(0, (link.targetTimestamp - start) / 0.25))
            let e = FrameAnimation.curve(t)
            let to = self.to() ?? last
            still = to.equalTo(last) ? still + 1 : 0
            last = to
            func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.frame = t >= 1 ? to : NSRect(x: mix(from.minX, to.minX), y: mix(from.minY, to.minY),
                                             width: mix(from.width, to.width), height: mix(from.height, to.height))
            CATransaction.commit()
            live?.tick()
            guard t >= 1 else { return }
            // Over once the page has kept its video in one place for a few frames (half a second at most after).
            after += 1
            guard still >= 6 || after >= 30 else { return }
            link.invalidate()
            self.link = nil
            // Once the screen has drawn it there: the page's own video stands under it, the same frame.
            _ = FrameWaitHolder(view.window, frames: 2, then: done)
        }
    }

    private static func fade(_ view: NSView, then: @escaping () -> Void = {}) {
        guard let layer = view.layer else { view.removeFromSuperview(); then(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { view.removeFromSuperview(); then() } }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.15
        layer.add(fade, forKey: "fade")
        layer.opacity = 0
        CATransaction.commit()
    }

    /// The pages shown in `view`.
    private static func pages(in view: NSView) -> [WKWebView] {
        var found: [WKWebView] = []
        func walk(_ v: NSView) {
            for sub in v.subviews where !sub.isHidden {
                if let web = sub as? WKWebView { found.append(web) } else { walk(sub) }
            }
        }
        walk(view)
        return found
    }

    /// `then` once the page's content layer, as WebKit hands it over ("content root"), is laid out at `width`: called
    /// from the change itself (key-value observing of the layer's bounds), inside the transaction WebKit shows it in,
    /// so what `then` changes shows in the same frame. Looked at with each frame of the screen too, for a page whose
    /// layer is made anew; a second at most.
    static func whenShown(_ web: WKWebView, width: CGFloat, then: @escaping () -> Void) {
        let shown = Shown(web, target: width / max(web.pageZoom, 0.1), then: then)
        shown.check()
    }

    @MainActor
    private final class Shown {
        let web: WKWebView
        let target: CGFloat
        let then: () -> Void
        var done = false
        var watch: NSKeyValueObservation?
        var wait: FrameWait?
        var frames = 0
        weak var observed: CALayer?
        /// Kept alive until done.
        var me: Shown?

        init(_ web: WKWebView, target: CGFloat, then: @escaping () -> Void) {
            self.web = web
            self.target = target
            self.then = then
            me = self
        }

        static func contentRoot(_ layer: CALayer, _ depth: Int) -> CALayer? {
            if layer.name == "content root" { return layer }
            guard depth < 8 else { return nil }
            for sub in layer.sublayers ?? [] { if let found = contentRoot(sub, depth + 1) { return found } }
            return nil
        }

        func finish() {
            guard !done else { return }
            done = true
            watch?.invalidate()
            watch = nil
            wait = nil
            then()
            me = nil
        }

        func check() {
            guard !done else { return }
            frames += 1
            guard let layer = web.layer, let window = web.window else { finish(); return }
            let root = Self.contentRoot(layer, 0)
            if let root, abs(root.bounds.width - target) <= 1 || frames >= 60 { finish(); return }
            if root == nil, frames >= 2 { finish(); return }
            if let root, root !== observed {
                observed = root
                watch = root.observe(\.bounds, options: [.new]) { [weak self] root, _ in
                    let width = root.bounds.width
                    MainActor.assumeIsolated {
                        guard let self, abs(width - self.target) <= 1 else { return }
                        self.finish()
                    }
                }
            }
            wait = FrameWait(window, frames: 1) { [weak self] in self?.check() }
        }
    }

}


/// Black over the whole screen behind a window, coming up over `duration` (WebKit's curve for full screen).
@MainActor
final class EdgeBackdrop {
    private let window: NSWindow

    init(below other: NSWindow, over frame: NSRect, duration: TimeInterval) {
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        // On the desktop it is on only: as an auxiliary of full screen it went along to the anchor's, over it, black,
        // and the window came in over it dim (recorded).
        window.collectionBehavior = [.ignoresCycle, .transient]
        window.level = other.level
        window.setFrame(frame, display: false)
        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.black.cgColor
        window.contentView = content
        if let layer = content.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0, 0, 1)
            layer.add(fade, forKey: "fade")
            layer.opacity = 1
            CATransaction.commit()
        }
        window.order(.below, relativeTo: other.windowNumber)
    }

    func remove() { window.orderOut(nil) }
}
