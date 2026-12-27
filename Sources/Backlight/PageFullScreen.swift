import AppKit
import WebKit

// A page's own full screen (a video's), as WebKit tells it through its full-screen delegate (`_setFullscreenDelegate:`,
// macOS: will/did enter, will/did exit, each with the page's view). Backlight's window keeps out of the way meanwhile:
// it leaves the menu bar and its own levels alone while the page has the screen, so the two don't fight over them as
// the page goes in and comes out.
//
// How it goes in and out is Backlight's too (measured frame by frame, 60 fps recordings):
//
// - In place. WebKit puts the page in a window of its own (WebCoreFullScreenWindow) and hands that to macOS's full
//   screen, which makes a desktop for it: going in, the page was cut away at once for black and the video grew on
//   the new desktop; coming out, the desktops slid past each other under the shrinking video. Here the window stays
//   on the desktop shown, over everything, and the same animation WebKit has for macOS runs there: the video grows
//   out of the page while the page darkens behind it, and shrinks back into it as the page comes back.
// - From the video. WebKit grows the element the page asked for. YouTube asks for its whole app, so the animation
//   started from the whole page (the video, re-laid out to fill it, jumped in at its first frame) and ended on it
//   (the video sat over the whole page for 0.4 s, then the page came back at once). The rectangle WebKit grows from
//   is swapped for the video's picture, measured in the page just before it changes, when it lies inside the element.
@MainActor
final class PageFullScreen: NSObject {
    static let shared = PageFullScreen()
    /// A page of Backlight's is going into, in, or coming out of its own full screen.
    private(set) static var active = false
    private var watch: NSKeyValueObservation?

    /// Going in or coming out: too much in flight to pass to another core (Handover). In or out, it is passed on.
    static var moving: Bool { shared.transitioning || shared.lead != nil || shared.exitLead != nil || shared.returning != nil }

    /// The page's full screen as it stands, for the next core: WebKit's controller and window, the black behind them,
    /// what was measured going in (for the way out), and what stands where the page was.
    static func carried() -> NSDictionary? {
        guard active else { return nil }
        let s = shared
        s.stopWatching()
        let d = NSMutableDictionary()
        d["controller"] = s.controller
        d["window"] = s.fullWindow
        d["backdrop"] = s.backdrop
        d["options"] = s.optionsBefore.map { NSNumber(value: $0.rawValue) }
        if let (web, adjusted) = s.insetsAdjusted { d["insets"] = [web, NSNumber(value: adjusted)] }
        d["page"] = s.heldPage
        if let shot = s.shot {
            d["shot"] = true
            d["picture"] = shot.picture.map { NSValue(rect: $0) }
            d["box"] = shot.box.map { NSValue(rect: $0) }
            d["still"] = shot.still
            d["web"] = shot.web
        }
        d["placeholder"] = s.placeholder
        d["stillView"] = s.stillView
        d["stillPicture"] = s.stillPicture
        return d
    }

    static func take(_ d: NSDictionary) {
        install()
        let s = shared
        active = true
        s.controller = d["controller"] as? NSObject
        s.fullWindow = d["window"] as? NSWindow
        s.backdrop = d["backdrop"] as? NSWindow
        s.optionsBefore = (d["options"] as? NSNumber).map { NSApplication.PresentationOptions(rawValue: $0.uintValue) }
        if let insets = d["insets"] as? [Any], insets.count == 2, let web = insets[0] as? WKWebView, let adjusted = insets[1] as? Bool {
            s.insetsAdjusted = (web, adjusted)
        }
        s.heldPage = d["page"] as? NSView
        if d["shot"] != nil, let controller = s.controller {
            s.shot = Shot(controller: ObjectIdentifier(controller), picture: (d["picture"] as? NSValue)?.rectValue, still: d["still"] as? NSImage,
                          box: (d["box"] as? NSValue)?.rectValue, web: d["web"] as? WKWebView)
        }
        s.placeholder = d["placeholder"] as? NSView
        s.stillView = d["stillView"] as? NSImageView
        s.stillPicture = d["stillPicture"] as? CALayer
        if s.fullWindow != nil { s.startWatching() }
        Debug.log("fullscreen", "taken over, the page still in")
    }

    /// In place (above), unless turned off (`defaults write … fullscreen.inPlace -bool false`): macOS's own then.
    static var inPlace: Bool { UserDefaults.standard.object(forKey: "fullscreen.inPlace") as? Bool ?? true }
    /// How long going in and coming out take, in place.
    static let duration: TimeInterval = 0.4

    private let views = NSHashTable<WKWebView>.weakObjects()
    /// In place now: WebKit's controller and window, the black behind them, and the menu bar options to put back.
    private weak var controller: NSObject?
    private weak var fullWindow: NSWindow?
    private var backdrop: NSWindow?
    private var optionsBefore: NSApplication.PresentationOptions?
    private var observers: [any NSObjectProtocol] = []
    /// The page's view in full screen over the notch's row, and whether WebKit set its insets by itself before.
    fileprivate var insetsAdjusted: (WKWebView, Bool)?

    static func attach(_ web: WKWebView) {
        install()
        shared.views.add(web)
        let selector = NSSelectorFromString("_setFullscreenDelegate:")
        if web.responds(to: selector) { web.perform(selector, with: shared) }
        if Debug.enabled, shared.watch == nil {
            shared.watch = NSApp.observe(\.presentationOptions, options: [.new]) { app, _ in
                MainActor.assumeIsolated { Debug.log("fullscreen", "presentation options now \(app.presentationOptions.rawValue)") }
            }
        }
    }

    private func note(_ what: String, _ view: NSView) {
        Debug.log("fullscreen", "page \(what); window \(view.window.map { String(describing: type(of: $0)) } ?? "none"), options \(NSApp.presentationOptions.rawValue)")
    }

    @objc func _webViewWillEnterFullscreen(_ view: NSView) {
        PageFullScreen.active = true
        note("will enter", view)
    }
    @objc func _webViewDidEnterFullscreen(_ view: NSView) {
        note("did enter", view)
        heldPage = view
        // Begun at once (Lead): in once that has gone (handed over before, a press taking the video out came while it
        // stood, and the two crossed: recorded).
        if lead == nil { transitioning = false }
        // Out of sight now, behind the page's full screen: the frame it shows stays (and is taken again on the way out).
        stillLive?.stop()
        stillLive = nil
    }
    @objc func _webViewWillExitFullscreen(_ view: NSView) {
        note("will exit", view)
        transitioning = true
    }
    @objc func _webViewDidExitFullscreen(_ view: NSView) {
        PageFullScreen.active = false
        if let (web, adjusted) = insetsAdjusted, web === view {
            Self.setAutomaticInsets(web, adjusted)
            insetsAdjusted = nil
        }
        if returning == nil { forget() }
        note("did exit", view)
        Windows.all.forEach { $0.pageLeftFullScreen() }
        heldPage = view
        // Coming out in place, the page is still settling under what covers it: keys wait for that (uncoverWhenSettled).
        // Handed to it now, YouTube let a press asking to go in again drop (recorded).
        if returning == nil { transitioning = false }
    }

    // MARK: - WebKit's controller and window

    private static var installed = false

    /// WebKit's full-screen controller is told: to go in (`enterFullScreen:`, the page still as it was), that the page
    /// has gone in (`beganEnterFullScreenWithInitialFrame:finalFrame:…`, the rectangles to animate between), and its
    /// window is asked into and out of macOS's full screen (`enterFullScreenMode:`, `exitFullScreenMode:`, AppKit's,
    /// which the window doesn't override). Each is wrapped; a method this WebKit lacks is left alone.
    private static func install() {
        guard !installed else { return }
        installed = true
        installGlobeF()
        installHold()
        guard let controllerClass = NSClassFromString("WKFullScreenWindowController"),
              let windowClass = NSClassFromString("WebCoreFullScreenWindow") else { return }

        typealias Enter = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?) -> Void
        let enter = NSSelectorFromString("enterFullScreen:")
        if let method = class_getInstanceMethod(controllerClass, enter) {
            let original = unsafeBitCast(method_getImplementation(method), to: Enter.self)
            let wrapper: @convention(block) (AnyObject, UnsafeMutableRawPointer?) -> Void = { controller, handler in
                MainActor.assumeIsolated { shared.measure(for: controller) }
                original(controller, enter, handler)
            }
            Hooks.replace(method, with: wrapper)
        }

        // Coming out begins here, as the page asks (the delegate hears of it a moment later): keys held from now.
        let exit = NSSelectorFromString("exitFullScreen:")
        if let method = class_getInstanceMethod(controllerClass, exit) {
            let original = unsafeBitCast(method_getImplementation(method), to: Enter.self)
            let wrapper: @convention(block) (AnyObject, UnsafeMutableRawPointer?) -> Void = { controller, handler in
                MainActor.assumeIsolated { shared.transitioning = true }
                original(controller, exit, handler)
            }
            Hooks.replace(method, with: wrapper)
        }

        typealias Replace = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void
        let replace = NSSelectorFromString("_replaceView:with:")
        if let method = class_getInstanceMethod(controllerClass, replace), let placeholderClass = NSClassFromString("WKFullScreenPlaceholderView") {
            let original = unsafeBitCast(method_getImplementation(method), to: Replace.self)
            let wrapper: @convention(block) (AnyObject, AnyObject?, AnyObject?) -> Void = { controller, old, new in
                original(controller, replace, old, new)
                if let view = new as? NSView, view.isKind(of: placeholderClass) {
                    MainActor.assumeIsolated { shared.placeholderShown(view, by: controller) }
                }
            }
            Hooks.replace(method, with: wrapper)
        }

        typealias Began = @convention(c) (AnyObject, Selector, CGRect, CGRect, UnsafeMutableRawPointer?) -> Void
        let began = NSSelectorFromString("beganEnterFullScreenWithInitialFrame:finalFrame:completionHandler:")
        if let method = class_getInstanceMethod(controllerClass, began) {
            let original = unsafeBitCast(method_getImplementation(method), to: Began.self)
            let wrapper: @convention(block) (AnyObject, CGRect, CGRect, UnsafeMutableRawPointer?) -> Void = { controller, initial, final, handler in
                let (from, to) = MainActor.assumeIsolated { () -> (CGRect, CGRect) in
                    var to = final
                    if inPlace, let window = (controller as? NSWindowController)?.window {
                        // Joining desktops as it will in place before WebKit orders it in (enterInPlace): WebKit gives
                        // it back its own way right after, and that, for a moment, was enough for macOS to take it off
                        // the desktop of Backlight's full screen and go to another (recorded).
                        window.collectionBehavior = inPlaceBehavior
                        // The whole screen, the row beside the notch too: WebKit keeps below it, for macOS's full
                        // screen, which does (the video stopped short of the top, reported).
                        if let screen = window.screen ?? NSScreen.main, screen.safeAreaInsets.top > 0, let content = window.contentView {
                            window.setFrame(screen.frame, display: false)
                            to = screen.frame
                            // WebKit's views inside, down to the page's, set to the window's size as it was.
                            @MainActor func fill(_ view: NSView) {
                                for sub in view.subviews {
                                    if sub.frame.size != view.bounds.size, abs(sub.frame.height - view.bounds.height) < 80 { sub.frame = view.bounds }
                                    if !(sub is WKWebView) { fill(sub) }
                                }
                            }
                            fill(content)
                            // Nor a row kept for WebKit's window's title bar over the page (in macOS's full screen it is
                            // out of sight; here it is clear, and the page started below it: measured, 32 points).
                            if let object = controller as? NSObject, let web = webView(of: object) {
                                shared.insetsAdjusted = (web, automaticInsets(web))
                                setAutomaticInsets(web, false)
                                Debug.log("fullscreen", "insets over the page were \(web.obscuredContentInsets)")
                                web.obscuredContentInsets = NSEdgeInsetsZero
                                // And none for WebKit to put back as it begins to come out: it put back the ones it had
                                // kept from going in, and the page moved 32 points down, black above it, for two frames
                                // before shrinking (recorded). The page's own come back once it is out (did exit),
                                // under what covers it then.
                                clearSavedInsets(controller)
                            }
                        }
                    }
                    return (shared.startingFrame(for: controller, initial: initial, final: to), to)
                }
                // Begun already (Lead): nothing left to grow. WebKit shrinks back to where it grew from, coming out, so
                // that is set to the video's picture once it has begun (it came out with a cut, recorded).
                let begun = MainActor.assumeIsolated { shared.lead != nil }
                original(controller, began, begun ? to : from, to, handler)
                if begun { setInitialFrame(controller, from) }
            }
            Hooks.replace(method, with: wrapper)
        }

        // The page's view back in Backlight's window: covered there at once (its picture, the video live in it), and
        // WebKit's window, which shows a picture of the video's last frame until the page has drawn itself again
        // (0.3–0.45 s, the page busy with its own handlers: measured), out of sight. The video stood still all that while.
        typealias Cont = @convention(c) (AnyObject, Selector, Bool) -> Void
        let cont = NSSelectorFromString("_continueExitingFullscreenAfterPostingNotificationAndExitImmediately:")
        if let method = class_getInstanceMethod(controllerClass, cont) {
            let original = unsafeBitCast(method_getImplementation(method), to: Cont.self)
            let wrapper: @convention(block) (AnyObject, Bool) -> Void = { controller, immediately in
                original(controller, cont, immediately)
                MainActor.assumeIsolated {
                    guard !immediately, shared.returning == ObjectIdentifier(controller),
                          let cover = shared.coverForReturn(controller) else { return }
                    shared.covered = ObjectIdentifier(controller)
                    Debug.log("fullscreen", "covered: the page's view back in Backlight's window")
                    (controller as? NSWindowController)?.window?.alphaValue = 0
                    shared.uncoverWhenSettled(cover, controller)
                    shared.landExitLead()
                }
            }
            Hooks.replace(method, with: wrapper)
        }

        typealias Finish = @convention(c) (AnyObject, Selector) -> Void
        let finish = NSSelectorFromString("completeFinishExitFullScreenAnimation")
        if let method = class_getInstanceMethod(controllerClass, finish) {
            let original = unsafeBitCast(method_getImplementation(method), to: Finish.self)
            let wrapper: @convention(block) (AnyObject) -> Void = { controller in
                // Covered already, as soon as the page's view was back (below).
                let early = MainActor.assumeIsolated { () -> Bool in
                    guard shared.covered == ObjectIdentifier(controller) else { return false }
                    shared.covered = nil
                    return true
                }
                if early {
                    original(controller, finish)
                    MainActor.assumeIsolated { (controller as? NSWindowController)?.window?.alphaValue = 1 }
                    return
                }
                let cover = MainActor.assumeIsolated { shared.coverForReturn(controller) }
                original(controller, finish)
                MainActor.assumeIsolated {
                    if let cover { shared.uncoverWhenSettled(cover, controller) }
                    shared.landExitLead()
                }
            }
            Hooks.replace(method, with: wrapper)
        }

        typealias Mode = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
        for (name, going) in [("enterFullScreenMode:", true), ("exitFullScreenMode:", false)] {
            let selector = NSSelectorFromString(name)
            guard let inherited = class_getInstanceMethod(NSWindow.self, selector),
                  class_getInstanceMethod(windowClass, selector).map({ method_getImplementation($0) == method_getImplementation(inherited) }) ?? false
            else { continue }
            let appKit = unsafeBitCast(method_getImplementation(inherited), to: Mode.self)
            let wrapper: @convention(block) (NSWindow, AnyObject?) -> Void = { window, sender in
                let taken = MainActor.assumeIsolated {
                    going ? shared.enterInPlace(window, controller: sender) : shared.exitInPlace(window, controller: sender)
                }
                if !taken { appKit(window, selector, sender) }
            }
            // Replace, not add: a core before this one (Handover) added it, and left it as the class it came from had it.
            class_replaceMethod(windowClass, selector, imp_implementationWithBlock(wrapper), method_getTypeEncoding(inherited))
            // A method added can't be taken away: left as the class it came from had it.
            nonisolated(unsafe) let added = (windowClass as AnyClass, inherited)
            Hooks.onRetire {
                if let own = class_getInstanceMethod(added.0, selector) { method_setImplementation(own, method_getImplementation(added.1)) }
            }
        }
    }

    // MARK: - fn F

    /// fn F (the Globe key and F) is Backlight's full screen, the window's, never the page's: macOS took the window
    /// into full screen and the key went on to the page as an F, which YouTube takes as its own full-screen key, so
    /// both went in and out together (reported). With a page in its own full screen in front, fn F takes it out.
    // MARK: - Keys pressed while the page goes in or comes out

    /// Going in (from WebKit's `enterFullScreen:` to the page's being in) or coming out (from the page's leaving to its
    /// being out): the page's keys meanwhile are held and handed to it once it is there. A page asked to go in or out
    /// while it is on its way did nothing (pressed twice quickly, f left the video in full screen; pressed again as
    /// it came out, it stayed out: reported as odd behaviour on quick presses, recorded).
    private var transitioning = false {
        didSet { if !transitioning, oldValue { replayHeld() } }
    }
    private var held: [NSEvent] = []
    /// The page the held keys are for.
    private weak var heldPage: NSView?
    private var stateWatch: NSKeyValueObservation?

    private static func installHold() {
        _ = NSEvent.watchLocal(matching: [.keyDown, .keyUp]) { event in
            let kept = MainActor.assumeIsolated { () -> Bool in
                let shared = PageFullScreen.shared
                guard shared.transitioning, !event.modifierFlags.contains(.command),
                      event.window is ShellWindow || event.window?.className == "WebCoreFullScreenWindow" else { return false }
                if shared.held.count < 16 { shared.held.append(event) }
                Debug.log("fullscreen", "key \(event.keyCode) \(event.type == .keyDown ? "down" : "up") held while the page changes")
                return true
            }
            return kept ? nil : event
        }
    }

    private func replayHeld() {
        guard !held.isEmpty else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let shared = PageFullScreen.shared
                guard !shared.transitioning else { return }
                // Once WebKit has the page in or out itself: told the page is out, WebKit is still on its way out a
                // moment longer, and the page's asking to go in again then was dropped (recorded).
                if let web = shared.heldPage as? WKWebView, web.fullscreenState == .enteringFullscreen || web.fullscreenState == .exitingFullscreen {
                    Debug.log("fullscreen", "held keys wait for WebKit (state \(web.fullscreenState.rawValue))")
                    shared.stateWatch = web.observe(\.fullscreenState, options: [.new]) { web, _ in
                        MainActor.assumeIsolated {
                            guard web.fullscreenState != .enteringFullscreen, web.fullscreenState != .exitingFullscreen else { return }
                            PageFullScreen.shared.stateWatch = nil
                            PageFullScreen.shared.replayHeld()
                        }
                    }
                    return
                }
                // One press at a time (down to its up): two at once, the second asked the page to go in again while
                // it was going in, and was lost (recorded). The rest once the page has heard this one and, if it
                // goes in or out for it, once that is over.
                var events: [NSEvent] = []
                var pressed: UInt16?
                while !shared.held.isEmpty {
                    let event = shared.held.removeFirst()
                    events.append(event)
                    if event.type == .keyDown, pressed == nil { pressed = event.keyCode }
                    if event.type == .keyUp, event.keyCode == pressed { break }
                }
                defer {
                    if !shared.held.isEmpty, let web = shared.heldPage as? WKWebView {
                        web.evaluateJavaScript("0") { _, _ in
                            MainActor.assumeIsolated { if !PageFullScreen.shared.transitioning { PageFullScreen.shared.replayHeld() } }
                        }
                    }
                }
                for event in events {
                    // To the page's own window now (WebKit's, in; Backlight's, out): just out, the key window is still
                    // WebKit's, on its way out, and the key went nowhere.
                    let page = shared.heldPage
                    if let page, let window = page.window, !window.isKeyWindow { window.makeKey() }
                    if let page, let window = page.window, !((window.firstResponder as? NSView)?.isDescendant(of: page) ?? false) {
                        window.makeFirstResponder(page)
                    }
                    guard let window = page?.window ?? NSApp.keyWindow,
                          let again = NSEvent.keyEvent(with: event.type, location: .zero, modifierFlags: event.modifierFlags,
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                       context: nil, characters: event.characters ?? "",
                                                       charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                                                       isARepeat: event.isARepeat, keyCode: event.keyCode) else { continue }
                    Debug.log("fullscreen", "key \(event.keyCode) \(event.type == .keyDown ? "down" : "up") handed to the page now, to \(window.firstResponder.map { String(describing: type(of: $0)) } ?? "none") in \(type(of: window))")
                    NSApp.sendEvent(again)
                }
            }
        }
    }

    /// A press of fn F taken here and not yet let go.
    private var globeFHeld = false

    private static func installGlobeF() {
        _ = NSEvent.watchLocal(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            if Debug.enabled, event.keyCode == 3 || event.keyCode == 63 {
                let kind = event.type == .keyDown ? "down" : event.type == .keyUp ? "up" : "flags"
                let window = event.window.map { String(describing: type(of: $0)) } ?? "none"
                MainActor.assumeIsolated { Debug.log("keys", "\(event.keyCode) \(kind) flags \(event.modifierFlags.rawValue) repeat \(event.type == .keyDown && event.isARepeat) window \(window)") }
            }
            let taken = MainActor.assumeIsolated { shared.globeF(event) }
            return taken ? nil : event
        }
    }

    /// Whether the event is taken here.
    private func globeF(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.function, .command, .control, .option, .shift])
        // The rest of a press of fn F taken here (its repeats while held, its key up) is never the page's: passed on,
        // the repeats reached YouTube as f, which took its video into full screen too (held half a second; recorded
        // with real Globe key events).
        if event.keyCode == 3, event.type == .keyUp || (event.type == .keyDown && event.isARepeat) {
            guard globeFHeld else { return false }
            if event.type == .keyUp { globeFHeld = false }
            return true
        }
        guard event.type == .keyDown, event.keyCode == 3, flags == .function else { return false }
        if globeFAction() { globeFHeld = true; return true }
        return false
    }

    /// fn F: the page out of its own full screen, else Backlight's full screen in or out. Whether there was a window for it.
    private func globeFAction() -> Bool {
        let key = NSApp.keyWindow
        if let window = fullWindow, key === window, let controller {
            Debug.log("fullscreen", "fn F: the page leaves its full screen")
            controller.perform(NSSelectorFromString("requestExitFullScreen"))
            return true
        }
        guard let window = key as? ShellWindow else { return false }
        Debug.log("fullscreen", "fn F: Backlight's full screen")
        window.toggleFullScreen(nil)
        return true
    }

    // MARK: - From the video

    /// The page's largest video in sight: its picture (the video fitted into its box) in the page's coordinates, the
    /// page's viewport, and the frame it shows, as a JPEG (none when the video is another site's and may not be read).
    /// Asked as the page is about to change for full screen: WebKit's own message to the page comes after this one, so
    /// the page answers as it still is.
    private static let measureScript = """
    (() => {
      let best = null, seen = 0;
      for (const v of document.querySelectorAll('video')) {
        const r = v.getBoundingClientRect();
        const w = Math.min(r.right, innerWidth) - Math.max(r.left, 0), h = Math.min(r.bottom, innerHeight) - Math.max(r.top, 0);
        if (w <= 0 || h <= 0 || w * h <= seen) continue;
        seen = w * h;
        let x = r.left, y = r.top, pw = r.width, ph = r.height;
        const fit = getComputedStyle(v).objectFit;
        if (v.videoWidth > 0 && v.videoHeight > 0 && fit !== 'cover' && fit !== 'fill') {
          const s = Math.min(r.width / v.videoWidth, r.height / v.videoHeight);
          pw = v.videoWidth * s; ph = v.videoHeight * s; x += (r.width - pw) / 2; y += (r.height - ph) / 2;
        }
        best = { v, x, y, w: pw, h: ph, box: [r.left, r.top, r.width, r.height] };
      }
      if (!best) return null;
      window.__backlightBox = best.box;
      let still = null;
      const v = best.v;
      if (v.videoWidth > 0 && v.readyState >= 2) {
        try {
          const s = Math.min(1, 1920 / v.videoWidth), c = document.createElement('canvas');
          c.width = Math.round(v.videoWidth * s); c.height = Math.round(v.videoHeight * s);
          c.getContext('2d').drawImage(v, 0, 0, c.width, c.height);
          still = c.toDataURL('image/jpeg', 0.9);
        } catch (e) {}
      }
      return JSON.stringify({ x: best.x, y: best.y, w: best.w, h: best.h, iw: innerWidth, ih: innerHeight, still });
    })()
    """
    private static let world = WKContentWorld.world(name: "Backlight full screen")

    /// What was measured for the page going into full screen now, and the still put over WebKit's picture of the page.
    private struct Shot {
        let controller: ObjectIdentifier
        var picture: NSRect?
        var still: NSImage?
        /// The video's box (its layer's), and the page, known at once.
        var box: NSRect?
        weak var web: WKWebView?
    }
    private var shot: Shot?
    private weak var placeholder: NSView?
    private var stillView: NSImageView?

    private func measure(for controller: AnyObject) {
        // Asked again on the way in (the page asking for full screen once more while it goes in): measured then, the page
        // was half in already, and the video's box was put at the wrong place (recorded).
        if transitioning, fullWindow == nil, shot?.controller == ObjectIdentifier(controller), placeholder != nil {
            Debug.log("fullscreen", "asked again on the way in: as measured")
            return
        }
        transitioning = true
        // A new time in: what the last one left (still fading out) is not this one's.
        cycle += 1
        stillLive?.stop()
        stillLive = nil
        stillView?.removeFromSuperview()
        stillView = nil
        stillPicture = nil
        let key = ObjectIdentifier(controller)
        shot = Shot(controller: key)
        guard let object = controller as? NSObject, let web = Self.webView(of: object), let window = web.window else {
            Debug.log("fullscreen", "measuring: no page view")
            return
        }
        // Where the page's view is on the screen now: it is moved into WebKit's window before the answer comes.
        let onScreen = window.convertToScreen(web.convert(web.bounds, to: nil))
        // The video's box from its layer, at once, for the live video over WebKit's picture of the page (showStill),
        // which comes before the page answers.
        if let rect = LiveVideo.videoRect(in: web) {
            shot?.box = window.convertToScreen(web.convert(rect, to: nil))
            shot?.web = web
        }
        let asked = Date()
        web.evaluateJavaScript(Self.measureScript, in: nil, in: Self.world) { [weak self] result in
            if case .failure(let error) = result { Debug.log("fullscreen", "measuring failed: \(error)") }
            guard let self, self.shot?.controller == key, case .success(let value) = result, let text = value as? String,
                  let n = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let x = n["x"] as? Double, let y = n["y"] as? Double, let w = n["w"] as? Double, let h = n["h"] as? Double,
                  let iw = n["iw"] as? Double, let ih = n["ih"] as? Double, iw > 0 else { return }
            let scale = onScreen.width / iw
            let top = onScreen.maxY - max(0, onScreen.height - ih * scale)
            let picture = NSRect(x: onScreen.minX + x * scale, y: top - (y + h) * scale, width: w * scale, height: h * scale)
            self.shot?.picture = picture
            if let url = n["still"] as? String, let comma = url.firstIndex(of: ","),
               let data = Data(base64Encoded: String(url[url.index(after: comma)...])) {
                self.shot?.still = NSImage(data: data)
            }
            Debug.log("fullscreen", "video's picture at \(NSStringFromRect(picture.integral)) (page's view \(NSStringFromRect(onScreen))), still \(self.shot?.still != nil), \(Int(Date().timeIntervalSince(asked) * 1000)) ms")
            self.showStill()
        }
    }

    /// WebKit's picture of the page, which stands in for it in Backlight's window while the page is in full screen, has
    /// the video's box black (the video isn't in a picture of the window): the video's frame is put over it, so the
    /// page doesn't flash a black box while it goes in (170 ms, recorded) and comes back as it was.
    fileprivate func placeholderShown(_ view: NSView, by controller: AnyObject) {
        guard shot?.controller == ObjectIdentifier(controller) else { return }
        placeholder = view
        Debug.log("fullscreen", "WebKit's picture of the page in place")
        showStill()
    }

    private func showStill() {
        guard let placeholder, let window = placeholder.window else { return }
        if stillView == nil, let box = shot?.box {
            // WebKit's picture of the page has the video's box empty: the video stands there, live, from the first frame.
            let view = NSImageView(frame: placeholder.convert(window.convertFromScreen(box), from: nil))
            view.imageScaling = .scaleProportionallyUpOrDown
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.black.cgColor
            placeholder.addSubview(view)
            stillView = view
            if let web = shot?.web {
                stillLive = LiveVideo(web, in: view)
                if Self.inPlace, lead == nil, let screen = window.screen ?? NSScreen.main {
                    startLead(web, box: box, screen: screen)
                }
            }
        }
        if let still = shot?.still {
            if stillView == nil, let picture = shot?.picture {
                let view = NSImageView(frame: placeholder.convert(window.convertFromScreen(picture), from: nil))
                view.imageScaling = .scaleAxesIndependently
                view.wantsLayer = true
                placeholder.addSubview(view)
                stillView = view
            }
            if let lead { lead.setStill(still) }
            if stillLive != nil, let layer = stillView?.layer {
                // Under the live video, for the frames before its first shows: NSImageView draws its image over its
                // layer's sublayers, and the video stood still there until the animation began (0.5 s, recorded).
                let picture = stillPicture ?? CALayer()
                picture.frame = layer.bounds
                picture.contents = still
                picture.contentsGravity = .resizeAspect
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                if picture.superlayer == nil { layer.insertSublayer(picture, at: 0) }
                CATransaction.commit()
                stillPicture = picture
            } else {
                stillView?.image = still
            }
        }
    }
    private var stillLive: LiveVideo?
    private var stillPicture: CALayer?
    /// Counts the times in, so that what is left of one is not taken for the next.
    private var cycle = 0

    /// Going in begun at once (Lead), until WebKit's window stands where it does.
    private var lead: Lead?
    private func startLead(_ web: WKWebView, box: NSRect, screen: NSScreen) {
        let lead = Lead(web, box: box, screen: screen)
        self.lead = lead
        Debug.log("fullscreen", "going in at once from \(NSStringFromRect(box.integral))")
        // A watchdog for a page that never goes in (refused, or slow beyond reason): what was begun goes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self, weak lead] in
            MainActor.assumeIsolated {
                guard let self, let lead, self.lead === lead, self.fullWindow == nil else { return }
                Debug.log("fullscreen", "the page didn't go in: what was begun goes")
                self.dropLead()
            }
        }
    }
    private func dropLead() {
        lead?.fade()
        lead = nil
        if fullWindow == nil { transitioning = false }
    }

    /// The rectangle the animation starts from: the video's picture, when it is in the element going full screen.
    private func startingFrame(for controller: AnyObject, initial: CGRect, final: CGRect) -> CGRect {
        let picture = shot?.controller == ObjectIdentifier(controller) ? shot?.picture : nil
        let chosen: CGRect
        if let picture, picture.width >= 80, picture.height >= 45, initial.insetBy(dx: -2, dy: -2).contains(picture) { chosen = picture } else { chosen = initial }
        Debug.log("fullscreen", "growing from \(NSStringFromRect(chosen.integral)) (element \(NSStringFromRect(initial.integral)), to \(NSStringFromRect(final.integral)))")
        return chosen
    }

    // MARK: - Coming back

    /// frameScript, smaller (taken and passed over quicker).
    fileprivate static var liveFrameScript: String {
        frameScript.replacingOccurrences(of: "Math.min(1, 1920 / best.videoWidth)", with: "Math.min(1, 1280 / best.videoWidth)")
    }
    private static let frameScript = """
    (() => {
      let best = null, seen = 0;
      for (const v of document.querySelectorAll('video')) {
        const r = v.getBoundingClientRect(), a = r.width * r.height;
        if (a > seen && v.videoWidth > 0 && v.readyState >= 2) { seen = a; best = v; }
      }
      if (!best) return null;
      try {
        const s = Math.min(1, 1920 / best.videoWidth), c = document.createElement('canvas');
        c.width = Math.round(best.videoWidth * s); c.height = Math.round(best.videoHeight * s);
        c.getContext('2d').drawImage(best, 0, 0, c.width, c.height);
        return c.toDataURL('image/jpeg', 0.9);
      } catch (e) { return null; }
    })()
    """

    /// The video's frame now, put where the page's picture has the video; then `then`. The quarter-second timer is a
    /// watchdog for a page that doesn't answer (WebKit would otherwise never be told the animation is over).
    private func grabFrame(_ controller: NSObject, then: @escaping () -> Void) {
        var done = false
        let finish = {
            guard !done else { return }
            done = true
            then()
        }
        guard shot != nil, let web = Self.webView(of: controller) else { finish(); return }
        let asked = Date()
        web.evaluateJavaScript(Self.frameScript, in: nil, in: Self.world) { [weak self] result in
            MainActor.assumeIsolated {
                if let self, case .success(let value) = result, let url = value as? String, let comma = url.firstIndex(of: ","),
                   let data = Data(base64Encoded: String(url[url.index(after: comma)...])), let image = NSImage(data: data) {
                    self.shot?.still = image
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    // Where the frame from going in stands (a layer of its own, under the live video then): set as
                    // the view's image as well, the two showed together for two frames, out of line (recorded).
                    if let picture = self.stillPicture { picture.contents = image } else { self.stillView?.image = image }
                    CATransaction.commit()
                    Debug.log("fullscreen", "video's frame taken in \(Int(Date().timeIntervalSince(asked) * 1000)) ms")
                }
                finish()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { finish() } }
    }

    /// Coming out in place, until WebKit has put the page back.
    fileprivate var returning: ObjectIdentifier?

    /// What is on the screen as WebKit puts the page back (its picture of the page from before, the video's last frame
    /// where the video lands), held over the page until it has settled. YouTube re-lays its page out as it comes back:
    /// its bar gone and the video smaller for ten frames, then right again (recorded).
    private func coverForReturn(_ controller: AnyObject) -> NSView? {
        guard returning == ObjectIdentifier(controller) else { forget(); return nil }
        guard let object = controller as? NSObject,
              let placeholder = object.perform(NSSelectorFromString("webViewPlaceholder"))?.takeUnretainedValue() as? NSView,
              let superview = placeholder.superview, let window = placeholder.window,
              let page = placeholder.layer?.contents else { return nil }
        let cover = NSView(frame: placeholder.frame)
        cover.wantsLayer = true
        cover.layer?.contents = page
        cover.layer?.contentsGravity = .resize
        cover.autoresizingMask = placeholder.autoresizingMask
        if let picture = shot?.picture {
            let frame = window.convertFromScreen(picture)
            let video = NSView(frame: cover.convert(frame, from: nil))
            video.wantsLayer = true
            video.layer?.backgroundColor = NSColor.black.cgColor
            video.layer?.contentsGravity = .resizeAspect
            if let still = shot?.still { video.layer?.contents = still.cgImage(forProposedRect: nil, context: nil, hints: nil) }
            cover.addSubview(video)
            // The video itself over its last frame, live, where it lands, whatever the page does with it meanwhile.
            if let web = Self.webView(of: object) { liveVideo = LiveVideo(web, in: video) }
        }
        superview.addSubview(cover, positioned: .above, relativeTo: placeholder)
        return cover
    }

    /// Waits until the page is laid out again as it was before full screen: its video's box where it was then (taken
    /// by measureScript), three frames running, and a playing video has shown a frame. YouTube lays itself out twice
    /// after leaving full screen, 0.18 s apart, the video larger and then smaller (reported as the video jumping inside
    /// the window); five or fifteen still frames came before its second time. A page whose video moved for good (it
    /// scrolled, say) is waited for until the layout has stood still for 20 frames, and 1.5 s at most, by a timer too,
    /// since frames don't come while the window is covered.
    private static let settleScript = """
    return await new Promise((resolve) => {
      const start = performance.now(), box = window.__backlightBox;
      window.__backlightBox = null;
      let quiet = 0, same = 0, changes = 0, over = false, framed = true;
      const watch = new ResizeObserver(() => { quiet = 0; changes++; });
      const done = (why) => {
        if (over) return;
        over = true; watch.disconnect();
        resolve(JSON.stringify({ waited: Math.round(performance.now() - start), changes, framed, why }));
      };
      watch.observe(document.documentElement);
      let largest = null, seen = 0;
      for (const v of document.querySelectorAll('video')) {
        watch.observe(v);
        const r = v.getBoundingClientRect();
        if (r.width * r.height > seen) { seen = r.width * r.height; largest = v; }
        if (!v.paused && v.requestVideoFrameCallback && r.width > 0) {
          framed = false;
          v.requestVideoFrameCallback(() => { framed = true; });
        }
      }
      setTimeout(() => done('timer'), 1500);
      const tick = () => {
        if (over) return;
        quiet++;
        if (box && largest) {
          const r = largest.getBoundingClientRect();
          const at = Math.abs(r.left - box[0]) < 2 && Math.abs(r.top - box[1]) < 2 && Math.abs(r.width - box[2]) < 2 && Math.abs(r.height - box[3]) < 2;
          same = at ? same + 1 : 0;
          if (same >= 3 && framed) return done('as before');
        }
        if (quiet >= 20 && framed) return done('still');
        requestAnimationFrame(tick);
      };
      requestAnimationFrame(tick);
    });
    """

    /// `then` once the page has settled (settleScript), or at once without a page.
    private static func whenSettled(_ web: WKWebView?, then: @escaping (String) -> Void) {
        guard let web else { then("no page"); return }
        let started = Date()
        web.callAsyncJavaScript(settleScript, arguments: [:], in: nil, in: world) { result in
            MainActor.assumeIsolated {
                then("\((try? result.get()) as? String ?? "\(result)") in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            }
        }
    }

    /// Fades a cover away, then takes it out.
    private static func fadeAway(_ cover: NSView, then: @escaping () -> Void = {}) {
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { cover.removeFromSuperview(); then() } }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.3
        cover.layer?.add(fade, forKey: "fade")
        cover.layer?.opacity = 0
        CATransaction.commit()
    }

    private func uncoverWhenSettled(_ cover: NSView, _ controller: AnyObject) {
        returning = nil
        let web = (controller as? NSObject).flatMap(Self.webView(of:))
        var done = false
        let uncover = { (said: String) in
            guard !done else { return }
            done = true
            Debug.log("fullscreen", "page settled: \(said)")
            self.transitioning = false
            // Only what was this time's: keys held meanwhile may have taken the page in again already.
            let this = self.cycle
            let live = self.liveVideo
            self.liveVideo = nil
            Self.fadeAway(cover) {
                live?.stop()
                if self.cycle == this { self.forget() }
            }
        }
        Self.whenSettled(web) { uncover($0) }
        // A watchdog for a page that never answers.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { MainActor.assumeIsolated { uncover("no answer") } }
    }

    /// Covered as soon as the page's view was back (see install), per controller.
    fileprivate var covered: ObjectIdentifier?
    private var liveVideo: LiveVideo?



    // MARK: - In place

    /// While WebKit orders it in: on every desktop, as WebKit has it then, and allowed on the desktop of Backlight's full
    /// screen (macOS's, the anchor's).
    private static let inPlaceBehavior: NSWindow.CollectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces, .ignoresCycle]
    /// Once in: on the desktop it is on, only. Left on every desktop, it went along to whichever one was shown, over it
    /// in full screen (reported). Leaving its desktop takes the page out of full screen (startWatching).
    private static let inBehavior: NSWindow.CollectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]

    private typealias Animate = @convention(c) (AnyObject, Selector, AnyObject, Double) -> Void

    private func call(_ controller: NSObject, _ name: String, _ window: NSWindow, duration: Double) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type(of: controller), selector) else { return }
        unsafeBitCast(method_getImplementation(method), to: Animate.self)(controller, selector, window, duration)
    }

    /// WebKit's window over everything on the desktop shown, black behind it, and WebKit's own animation for macOS's
    /// full screen played there; WebKit is told it is in once that is over. False leaves it to macOS.
    private func enterInPlace(_ window: NSWindow, controller sender: AnyObject?) -> Bool {
        guard Self.inPlace, let controller = sender as? NSObject, let screen = window.screen ?? NSScreen.main,
              controller.responds(to: NSSelectorFromString("window:startCustomAnimationToEnterFullScreenWithDuration:")) else { return false }
        self.controller = controller
        fullWindow = window
        window.collectionBehavior = Self.inBehavior
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)

        let backdrop = self.backdrop ?? Self.makeBackdrop()
        self.backdrop = backdrop
        backdrop.setFrame(screen.frame, display: false)
        Self.setOpacity(backdrop, 0, animated: false)
        backdrop.order(.below, relativeTo: window.windowNumber)

        // The menu bar and the Dock go, unless Backlight's full screen has them gone already.
        let options = NSApp.presentationOptions
        if options.isEmpty {
            optionsBefore = options
            NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        }
        startWatching()
        Debug.log("fullscreen", "in place: \(NSStringFromRect(window.frame)) on \(NSStringFromRect(screen.frame))")

        // Begun already (Lead): WebKit's window comes in as it will stand, under it.
        let lead = self.lead
        Self.setOpacity(backdrop, 1, animated: lead == nil)
        let duration = lead == nil ? Self.duration : 0.05
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let controller = self.controller else { return }
                if let lead, lead === self.lead, let window = self.fullWindow {
                    lead.handOver(to: window) { [weak self] in
                        if self?.lead === lead { self?.lead = nil }
                        self?.transitioning = false
                        Debug.log("fullscreen", "begun at once: WebKit's window shown")
                    }
                }
                controller.perform(NSSelectorFromString("windowDidEnterFullScreen:"), with: Notification(name: NSWindow.didEnterFullScreenNotification, object: self.fullWindow))
                // WebKit shows its window's title bar in full screen, for macOS's, which keeps it out of sight until
                // the pointer goes to the top. Here it would stand over the video.
                if let window = self.fullWindow { Self.setTitlebarAlpha(window, 0) }
            }
        }
        call(controller, "window:startCustomAnimationToEnterFullScreenWithDuration:", window, duration: duration)
        CATransaction.commit()
        return true
    }

    private func exitInPlace(_ window: NSWindow, controller sender: AnyObject?) -> Bool {
        guard let controller = sender as? NSObject, window === fullWindow else { return false }
        stopWatching()
        returning = ObjectIdentifier(controller)
        // Not on the desktop shown: WebKit has finished by itself (it tells itself so in that case).
        guard window.isOnActiveSpace else {
            putBack()
            return true
        }
        let backdrop = self.backdrop
        // Coming out Backlight's way: the video, live, shrinks from the screen to its box in the page in a window of its
        // own, the black going behind it, and WebKit's window, out of sight, does its part at once under it. WebKit's own
        // animation went in steps, the video held two or three frames at a time while YouTube laid its page out again
        // (100%, 80%, 70%, then its box: reported as the video going back and jumping at the end; recorded).
        var lead: Lead?
        if let picture = shot?.picture, let web = Self.webView(of: controller), let screen = window.screen ?? NSScreen.main {
            let made = Lead(web, from: screen.frame, to: picture, screen: screen, darkening: false)
            lead = made
            exitLead = made
            if let backdrop { Self.setOpacity(backdrop, 0, animated: false) }
        } else if let backdrop {
            Self.setOpacity(backdrop, 0, animated: true)
        }
        // The menu bar back as the video begins to shrink, macOS bringing it down over the page coming back: put back at
        // the end, its row stood black (a hidden menu bar beside the notch) for the whole way out, then came at once
        // (reported as the menu bar coming back oddly from black; recorded).
        if let optionsBefore {
            NSApp.presentationOptions = optionsBefore
            self.optionsBefore = nil
        }
        // WebKit fades its black from black to the colour its view has, which is black by now: the page came back at
        // once at the end (recorded). Clear, it fades in under the shrinking video.
        Debug.log("fullscreen", "coming out in place")
        if let background = Self.view(controller, "_backgroundView") {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            background.layer?.backgroundColor = NSColor.clear.cgColor
            CATransaction.commit()
        }
        let completion: () -> Void = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let controller = self.controller else { return }
                // WebKit's window out of sight as soon as it has shrunk, the video live where it has landed in WebKit's
                // picture of the page under it: WebKit's window stood there two frames more, its last frame the whole
                // full-screen page squeezed into the video's box (the video larger, out of line: a jump at the end of
                // coming out, reported, recorded).
                if let view = self.stillView, let web = Self.webView(of: controller), self.stillLive == nil {
                    self.stillLive = LiveVideo(web, in: view)
                }
                window.alphaValue = 0
                // The video's frame now, where it has landed, over WebKit's picture of the page: what stood there was
                // the frame from going in, and WebKit's own picture of the video's spot is black.
                self.grabFrame(controller) {
                    controller.perform(NSSelectorFromString("windowDidExitFullScreen:"), with: Notification(name: NSWindow.didExitFullScreenNotification, object: window))
                    self.putBack()
                }
            }
        }
        if let lead {
            // WebKit's window out of sight once this one stands over it, and WebKit's way out once this one has landed:
            // begun with it, WebKit's work (the page's view going back into Backlight's window) held the screen's
            // drawing for two or three frames and the shrinking video jumped (recorded); after, it happens under a
            // video standing still where it belongs.
            lead.onStart = { [weak window] in window?.alphaValue = 0 }
            lead.whenLanded { [weak self, weak window] in
                guard let self, let window else { return }
                CATransaction.begin()
                CATransaction.setCompletionBlock(completion)
                self.call(controller, "window:startCustomAnimationToExitFullScreenWithDuration:", window, duration: 0.05)
                CATransaction.commit()
            }
            return true
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        call(controller, "window:startCustomAnimationToExitFullScreenWithDuration:", window, duration: Self.duration)
        CATransaction.commit()
        return true
    }

    /// Coming out Backlight's way (exitInPlace), until it has landed and the page is back under it.
    private var exitLead: Lead?
    private func landExitLead() {
        guard let lead = exitLead else { return }
        lead.whenLanded { [weak self, weak lead] in
            guard let self, let lead, self.exitLead === lead else { return }
            self.exitLead = nil
            lead.remove()
            Debug.log("fullscreen", "came out Backlight's way")
        }
    }

    /// The page's view WebKit's controller is for, kept in a WeakObjCPtr (a C++ wrapper around a weak reference).
    private static func webView(of controller: NSObject) -> WKWebView? {
        typealias Load = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<AnyObject>?
        guard let ivar = class_getInstanceVariable(type(of: controller), "_webView"),
              (ivar_getTypeEncoding(ivar).map { String(cString: $0) } ?? "").hasPrefix("{WeakObjCPtr<WKWebView>"),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_loadWeakRetained") else { return nil }
        let load = unsafeBitCast(symbol, to: Load.self)
        let address = UnsafeMutableRawPointer(Unmanaged.passUnretained(controller).toOpaque()) + ivar_getOffset(ivar)
        return load(address)?.takeRetainedValue() as? WKWebView
    }

    /// Whether WebKit sets the insets over the page from its window's title bar (`_automaticallyAdjustsContentInsets`).
    fileprivate static func automaticInsets(_ web: WKWebView) -> Bool {
        typealias Get = @convention(c) (AnyObject, Selector) -> Bool
        let selector = NSSelectorFromString("_automaticallyAdjustsContentInsets")
        guard let method = class_getInstanceMethod(WKWebView.self, selector) else { return true }
        return unsafeBitCast(method_getImplementation(method), to: Get.self)(web, selector)
    }
    fileprivate static func setAutomaticInsets(_ web: WKWebView, _ on: Bool) {
        typealias Set = @convention(c) (AnyObject, Selector, Bool) -> Void
        let selector = NSSelectorFromString("_setAutomaticallyAdjustsContentInsets:")
        guard let method = class_getInstanceMethod(WKWebView.self, selector) else { return }
        unsafeBitCast(method_getImplementation(method), to: Set.self)(web, selector, on)
    }

    /// WebKit's controller's `_savedObscuredContentInsets` (a RectEdges<float>: four floats), set to none.
    nonisolated private static func clearSavedInsets(_ controller: AnyObject) {
        guard let ivar = class_getInstanceVariable(type(of: controller), "_savedObscuredContentInsets"),
              (ivar_getTypeEncoding(ivar).map { String(cString: $0) } ?? "").hasPrefix("{RectEdges<float>") else { return }
        let address = UnsafeMutableRawPointer(Unmanaged.passUnretained(controller).toOpaque()) + ivar_getOffset(ivar)
        for i in 0..<4 { address.storeBytes(of: Float(0), toByteOffset: i * 4, as: Float.self) }
    }

    /// WebKit's controller's `_initialFrame`, the rectangle it grew from and shrinks back to.
    nonisolated private static func setInitialFrame(_ controller: AnyObject, _ frame: CGRect) {
        guard let ivar = class_getInstanceVariable(type(of: controller), "_initialFrame"),
              (ivar_getTypeEncoding(ivar).map { String(cString: $0) } ?? "").hasPrefix("{CGRect=") else { return }
        let address = UnsafeMutableRawPointer(Unmanaged.passUnretained(controller).toOpaque()) + ivar_getOffset(ivar)
        address.storeBytes(of: frame, as: CGRect.self)
    }

    /// AppKit's (private) title bar opacity, the one WebKit sets.
    private static func setTitlebarAlpha(_ window: NSWindow, _ alpha: CGFloat) {
        typealias Set = @convention(c) (AnyObject, Selector, CGFloat) -> Void
        let selector = NSSelectorFromString("setTitlebarAlphaValue:")
        guard let method = class_getInstanceMethod(type(of: window), selector) else { return }
        unsafeBitCast(method_getImplementation(method), to: Set.self)(window, selector, alpha)
    }

    /// One of WebKit's controller's views, kept in a RetainPtr (a C++ wrapper around the object's pointer).
    private static func view(_ controller: NSObject, _ name: String) -> NSView? {
        guard let ivar = class_getInstanceVariable(type(of: controller), name),
              (ivar_getTypeEncoding(ivar).map { String(cString: $0) } ?? "").hasPrefix("{RetainPtr<NSView>") else { return nil }
        let address = UnsafeRawPointer(Unmanaged.passUnretained(controller).toOpaque()) + ivar_getOffset(ivar)
        guard let pointer = address.load(as: UnsafeRawPointer?.self) else { return nil }
        return Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue() as? NSView
    }

    private func putBack() {
        backdrop?.orderOut(nil)
        if let optionsBefore { NSApp.presentationOptions = optionsBefore }
        optionsBefore = nil
        fullWindow = nil
        controller = nil
    }

    /// Done with this page's full screen: what was measured and put over WebKit's picture of the page goes.
    private func forget() {
        dropLead()
        exitLead?.remove()
        exitLead = nil
        stillLive?.stop()
        stillLive = nil
        stillView?.removeFromSuperview()
        stillView = nil
        stillPicture = nil
        shot = nil
        placeholder = nil
    }

    private static func makeBackdrop() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.backgroundColor = NSColor.black.cgColor
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        return window
    }

    /// The black's opacity, in the same transaction and with the same timing as WebKit's animation (its curve for
    /// anything under 0.8 s). The window's own alpha, through its animator, only changed at the end (recorded).
    private static func setOpacity(_ window: NSWindow, _ opacity: Float, animated: Bool) {
        guard let layer = window.contentView?.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if animated {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = layer.presentation()?.opacity ?? layer.opacity
            animation.toValue = opacity
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0, 0, 1)
            layer.add(animation, forKey: "fade")
        }
        layer.opacity = opacity
        CATransaction.commit()
    }

    /// The page's full screen in place is over everything: when Backlight is left (another app, another desktop),
    /// the page leaves it, as it would its own desktop being left. With another screen, what is used there leaves the page
    /// as it is: it goes only for an app in front on its own screen, or when that screen shows another desktop.
    private func startWatching() {
        guard observers.isEmpty else { return }
        let leave: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                let shared = PageFullScreen.shared
                guard let controller = shared.controller, let window = shared.fullWindow else { return }
                guard !NSApp.isActive || !window.isOnActiveSpace else { return }
                if NSScreen.screens.count > 1, shared.staysBeside(window) { return }
                Debug.log("fullscreen", "left Backlight: the page leaves its full screen")
                controller.perform(NSSelectorFromString("requestExitFullScreen"))
            }
        }
        // The browser's window was made key again while the page was in full screen over it, once in a few times on the
        // desktop of Backlight's full screen (recorded; by macOS, nothing of Backlight's asked), and the page's keys went
        // to it (f didn't take the video out). The keyboard goes back to the page.
        let rekey: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                let shared = PageFullScreen.shared
                guard let window = shared.fullWindow, shared.controller != nil, let other = NSApp.keyWindow as? ShellWindow,
                      other !== window, window.isVisible, window.isOnActiveSpace else { return }
                Debug.log("fullscreen", "the browser's window took the keyboard: back to the page")
                window.makeKey()
            }
        }
        observers = [
            NotificationCenter.default.watch(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main, using: rekey),
            NotificationCenter.default.watch(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: leave),
            NSWorkspace.shared.notificationCenter.watch(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: leave),
            // From one other app to the next, one of them perhaps on the page's screen.
            NSWorkspace.shared.notificationCenter.watch(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
                if MainActor.assumeIsolated({ NSScreen.screens.count > 1 }) { leave(note) }
            },
        ]
    }

    /// Whether the page's full screen is still what its screen shows, and what is in front is on another one.
    private func staysBeside(_ window: NSWindow) -> Bool {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // Told that Backlight is no longer in front before macOS says which app is: asked again as that one is named.
        if !NSApp.isActive, front == nil || front == getpid() { return true }
        guard let number = window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              all.contains(where: { ($0[kCGWindowNumber as String] as? Int) == window.windowNumber }) else { return false }
        guard !NSApp.isActive, let front else { return true }
        let stays = OtherScreen.isElsewhere(app: front, windows: all, screen: CGDisplayBounds(number), pointer: CGEvent(source: nil)?.location ?? .zero)
        Debug.log("fullscreen", "another app in front, \(stays ? "on another screen: the page stays" : "on the page's screen")")
        return stays
    }

    private func stopWatching() {
        for observer in observers {
            NotificationCenter.default.unwatch(observer)
            NSWorkspace.shared.notificationCenter.unwatch(observer)
        }
        observers = []
    }
}

/// A page's video shown live somewhere else (a cover over the page), whatever size and place the page gives it meanwhile:
/// a second host of the video's own render context (the `CALayerHost` WebKit puts under its `WebAVPlayerLayer`, the
/// frames coming from the GPU process), scaled to fill `host`. Looked for again at each frame of the screen, as the page
/// may make the layer anew.
@MainActor
final class LiveVideo: NSObject {
    private weak var web: WKWebView?
    private let container = CALayer()
    private let mirror: CALayer
    private var link: CADisplayLink?
    private weak var source: CALayer?
    private var logged = false
    private var lastSize = CGSize.zero

    /// The video's frames are drawn at the size its host had when this began, kept: WebKit changes the host's size a few
    /// frames before the frames come at the new size (the video's box went dark, or showed the old frames small, meanwhile).
    private let keepsSize: Bool
    private var kept: CGSize?
    private weak var hostLayer: CALayer?

    convenience init?(_ web: WKWebView, in host: NSView, keepsSize: Bool = false) {
        guard let layer = host.layer else { return nil }
        self.init(web, inLayer: layer, linkedTo: host, keepsSize: keepsSize)
    }

    /// In a layer of one's own (one AppKit doesn't lay out), the frames of the screen `view` is on driving it.
    init?(_ web: WKWebView, inLayer layer: CALayer, linkedTo view: NSView, keepsSize: Bool = false) {
        guard let kind = NSClassFromString("CALayerHost") as? CALayer.Type else { return nil }
        self.web = web
        self.hostLayer = layer
        self.keepsSize = keepsSize
        mirror = kind.init()
        super.init()
        mirror.anchorPoint = .zero
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = layer.bounds
        container.masksToBounds = true
        container.addSublayer(mirror)
        layer.addSublayer(container)
        CATransaction.commit()
        // The screen's frames, not the view's: a view's display link stopped once its window went into full screen
        // (the anchor's), and the video stood at its old size in a box grown around it (recorded).
        let link = (view.window?.screen ?? NSScreen.main)?.keptLink(target: self, selector: #selector(tick)) ?? view.keptLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        tick()
    }

    /// The page's playing video's frame now (a picture, from the page), or nil within a tenth of a second (a watchdog
    /// for a page that doesn't answer). Stands under a mirror of the video while the mirror's first frames come.
    static func still(of web: WKWebView?, then: @escaping (CGImage?) -> Void) {
        var done = false
        let finish = { (image: CGImage?) in
            guard !done else { return }
            done = true
            then(image)
        }
        guard let web else { finish(nil); return }
        web.evaluateJavaScript(PageFullScreen.liveFrameScript, in: nil, in: .defaultClient) { result in
            MainActor.assumeIsolated {
                guard case .success(let value) = result, let url = value as? String, let comma = url.firstIndex(of: ","),
                      let data = Data(base64Encoded: String(url[url.index(after: comma)...])) else { finish(nil); return }
                finish(NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { finish(nil) } }
    }

    /// Where the page's video is, in its view's layer's coordinates (WebKit's `WebAVPlayerLayer`), if it has one.
    static func videoRect(in web: WKWebView) -> CGRect? {
        guard let root = web.layer else { return nil }
        func player(_ layer: CALayer, _ depth: Int) -> CALayer? {
            if layer.name == "WebAVPlayerLayer" { return layer }
            guard depth < 40 else { return nil }
            for sub in layer.sublayers ?? [] { if let found = player(sub, depth + 1) { return found } }
            return nil
        }
        guard let found = player(root, 0), found.bounds.width > 1, found.bounds.height > 1 else { return nil }
        return found.convert(found.bounds, to: root)
    }

    /// WebKit's host of the video's frames: the `CALayerHost` under the `WebAVPlayerLayer`.
    private static func find(_ layer: CALayer, _ depth: Int) -> CALayer? {
        if layer.name == "WebAVPlayerLayer" { return layer.sublayers?.first { String(describing: type(of: $0)) == "CALayerHost" } }
        guard depth < 40 else { return nil }
        for sub in layer.sublayers ?? [] { if let found = find(sub, depth + 1) { return found } }
        return nil
    }

    @objc func tick() {
        guard let root = web?.layer else { return }
        // Looked for again at each frame: the page makes the host anew when its video's box changes, the old one left
        // in a part of the tree no longer shown, its size stale (the video was fitted to it, and jumped; recorded).
        source = Self.find(root, 0) ?? source
        guard let source, source.bounds.width > 0, source.bounds.height > 0,
              let context = source.value(forKey: "contextId") as? NSNumber, context.uint32Value != 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The host's size, which follows the view it is in (a layer's sublayers don't).
        if let bounds = hostLayer?.bounds, container.frame != bounds { container.frame = bounds }
        if (mirror.value(forKey: "contextId") as? NSNumber)?.uint32Value != context.uint32Value {
            if Debug.enabled, logged { Debug.log("fullscreen", "live video: context now \(context) (was \((mirror.value(forKey: "contextId") as? NSNumber)?.uint32Value ?? 0))") }
            mirror.setValue(context, forKey: "contextId")
        }
        // The frames fill the host's bounds, fitted (the video's gravity); the same bounds here, scaled to the box.
        let size = keepsSize ? (kept ?? source.bounds.size) : source.bounds.size
        if kept == nil { kept = size }
        mirror.bounds = CGRect(origin: .zero, size: size)
        mirror.position = .zero
        let scale = min(container.bounds.width / size.width, container.bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        var t = CATransform3DMakeTranslation((container.bounds.width - fitted.width) / 2, (container.bounds.height - fitted.height) / 2, 0)
        t = CATransform3DScale(t, scale, scale, 1)
        mirror.transform = t
        CATransaction.commit()
        if !logged { logged = true; Debug.log("fullscreen", "live video: context \(context), host \(NSStringFromRect(source.bounds)), box \(NSStringFromRect(container.bounds))") }
        if Debug.enabled, source.bounds.size != lastSize {
            lastSize = source.bounds.size
            Debug.log("fullscreen", "live video source now \(NSStringFromSize(source.bounds.size)), sublayers \((source.sublayers ?? []).map { NSStringFromRect($0.frame) }), transform \(source.transform.m11)")
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
        container.removeFromSuperlayer()
    }
}

/// A video's full screen begun at once, as the key is pressed: the video, live, grows from its box to the whole screen
/// while black comes up behind it, over everything. WebKit only starts its own animation once the page has been laid
/// out for full screen (0.4–0.5 s on YouTube, the video waiting in its box meanwhile: recorded), and then has nothing
/// left to grow: its window comes in where this one already stands, and this one goes once WebKit's has been drawn.
@MainActor
final class Lead: NSObject {
    let window: NSWindow
    private let black = CALayer()
    private let stage = CALayer()
    private let picture = CALayer()
    private var live: LiveVideo?
    private var link: CADisplayLink?
    private var start: CFTimeInterval?
    private var held = 0
    /// Once it is on the screen, as its animation begins.
    var onStart: (() -> Void)?
    private let darkening: Bool
    private let from: NSRect
    private let to: NSRect
    private var grown = false
    private var whenGrown: (() -> Void)?
    private var wait: FrameWait?

    /// Going in: from the video's box to the whole screen, black coming up behind it.
    convenience init(_ web: WKWebView, box: NSRect, screen: NSScreen) {
        self.init(web, from: box, to: screen.frame, screen: screen, darkening: true)
    }

    /// `from`, `to`: on the screen. `darkening`: black comes up behind (going in), or goes (coming out).
    init(_ web: WKWebView, from start: NSRect, to end: NSRect, screen: NSScreen, darkening: Bool) {
        self.darkening = darkening
        self.web = web
        // The page goes on drawing under this window, which covers it: taken for hidden, WebKit held its frames (and the
        // page's own animation frames) until this one went, and the page's last layout change came after (a jump).
        PiP.keepAwake(web, true, for: "fullscreen")
        let frame = screen.frame
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        from = start.offsetBy(dx: -frame.minX, dy: -frame.minY)
        to = end.offsetBy(dx: -frame.minX, dy: -frame.minY)
        super.init()
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.animationBehavior = .none
        window.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle]
        window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
        window.setFrame(frame, display: false)
        let content = NSView(frame: NSRect(origin: .zero, size: frame.size))
        content.wantsLayer = true
        window.contentView = content
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        black.frame = content.bounds
        black.backgroundColor = NSColor.black.cgColor
        black.opacity = darkening ? 0 : 1
        content.layer?.addSublayer(black)
        let small = darkening ? from : to
        let screenBounds = content.bounds
        let scale = min(screenBounds.width / max(small.width, 1), screenBounds.height / max(small.height, 1))
        let big = NSRect(x: (screenBounds.width - small.width * scale) / 2, y: (screenBounds.height - small.height * scale) / 2,
                         width: small.width * scale, height: small.height * scale)
        stage.anchorPoint = .zero
        stage.bounds = CGRect(origin: .zero, size: big.size)
        stage.position = big.origin
        content.layer?.addSublayer(stage)
        let s = small.width / big.width
        smallTransform = CATransform3DConcat(CATransform3DMakeScale(s, s, 1),
                                             CATransform3DMakeTranslation(small.minX - big.minX, small.minY - big.minY, 0))
        stage.transform = darkening ? smallTransform : CATransform3DIdentity
        picture.frame = stage.bounds
        stage.addSublayer(picture)
        picture.contentsGravity = .resizeAspect
        CATransaction.commit()
        live = LiveVideo(web, inLayer: stage, linkedTo: content)
        window.orderFrontRegardless()
        let link = window.keptLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// The video's frame as it was asked, under the live one while its first frames come.
    func setStill(_ image: NSImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image
        CATransaction.commit()
    }

    @objc private func step(_ link: CADisplayLink) {
        // Begun once the window is on the screen, the video where it was: a new window takes a frame or two to come, and
        // the first one seen had the video a third of the way already (recorded).
        // What goes with it (WebKit's window out of sight, coming out) once it is on the screen, standing as that one
        // does, and the animation two frames after: done as the animation began, the window server held the screen
        // for a frame and the shrinking video jumped two frames' worth (recorded, 3 runs in 3).
        if held == 1, let started = onStart { onStart = nil; started() }
        if held < 3 { held += 1; return }
        link.invalidate()
        self.link = nil
        // Run by Core Animation, not stepped here: coming out, the page's view going back into Backlight's window held
        // the main thread for a tenth of a second, and the video stood still and then jumped (recorded).
        let layer = stage
        let curve = CAMediaTimingFunction(controlPoints: 0.25, 0, 0, 1)
        let target = darkening ? CATransform3DIdentity : smallTransform
        CATransaction.begin()
        // Only the animations added here: setting the end values with actions on added an implicit one of its own (a
        // quarter of a second, the default) over each, and as it ended the stage went back to where the longer one was
        // (16 pixels, then the last seven frames again: reported as the video going back and jumping at the end; seen
        // in the layer's animation keys, "move,transform").
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { self.land() } }
        let move = CABasicAnimation(keyPath: "transform")
        move.fromValue = layer.transform
        move.toValue = target
        move.duration = PageFullScreen.duration
        move.timingFunction = curve
        // Begun two frames from now, standing at its start until then: begun at once, its first frame reached the screen
        // a frame late, with the time gone by already counted, and the second frame jumped twice as far (measured
        // from the recording's own frame times, 3 runs in 3).
        let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + 2.0 / 60
        move.beginTime = begin
        move.fillMode = .backwards
        layer.add(move, forKey: "move")
        layer.transform = target
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = black.opacity
        fade.toValue = darkening ? 1 : 0
        fade.duration = PageFullScreen.duration
        fade.timingFunction = curve
        fade.beginTime = black.convertTime(CACurrentMediaTime(), from: nil) + 2.0 / 60
        fade.fillMode = .backwards
        black.add(fade, forKey: "fade")
        black.opacity = darkening ? 1 : 0
        CATransaction.commit()
    }

    private func land() {
        guard !gone, !grown else { return }
        grown = true
        whenGrown?()
        whenGrown = nil
    }

    /// The video laid out once, large (fitted to the screen at the small box's shape), and drawn at the small box by a
    /// transform (scaled about its corner, then moved): what Core Animation moves between.
    private var smallTransform = CATransform3DIdentity

    /// WebKit's window is in, where this one stands: this one goes once it has grown and that one has been drawn.
    func handOver(to full: NSWindow, then: @escaping () -> Void = {}) {
        guard grown else {
            whenGrown = { [weak self] in self?.handOver(to: full, then: then) }
            return
        }
        // Once the page has its video where it stays, filling the screen, and has shown a frame there: YouTube lays
        // its full screen out twice, the video smaller with its title and controls first (handed over then, the video
        // shrank and grew again, reported as a jump at the end of going in).
        guard let web else { wait = FrameWait(full, frames: 2) { [weak self] in self?.fade(then: then) }; return }
        web.callAsyncJavaScript(Self.placedScript, arguments: [:], in: nil, in: .defaultClient) { [weak self] result in
            MainActor.assumeIsolated {
                guard let self, self.link == nil, !self.gone else { return }
                if case .success(let value) = result { Debug.log("fullscreen", "video placed for full screen: \(value as? String ?? "?")") }
                // Then at once, two frames on, no crossfade: WebKit's own video is right from then on, while this one's
                // is not (a second host of the video's frames gets them at their new size a few frames before its own
                // size changes, and showed a frame of the video magnified), and crossfaded, the two showed together,
                // one of them out of place (reported as a black flicker and a part of the video blown up going in;
                // found frame by frame in the person's own recording; 0 such frames in 8 runs after, 6 in 6 before).
                self.wait = FrameWait(full, frames: 2) { [weak self] in
                    self?.remove()
                    then()
                }
            }
        }
    }
    private weak var web: WKWebView?
    private var gone = false

    /// Waits until the largest video fills the viewport one way (the other fitted) and has kept its box for three frames,
    /// then for its next frame shown; a second and a half at most.
    private static let placedScript = """
    return await new Promise((resolve) => {
      const start = performance.now();
      let last = '', same = 0, over = false;
      const done = (why) => { if (!over) { over = true; resolve(why + ' ' + Math.round(performance.now() - start) + ' ms'); } };
      setTimeout(() => done('timer'), 1500);
      const tick = () => {
        if (over) return;
        let v = null, seen = 0;
        for (const e of document.querySelectorAll('video')) {
          const r = e.getBoundingClientRect();
          if (r.width * r.height > seen) { seen = r.width * r.height; v = e; }
        }
        if (!v) return done('none');
        const r = v.getBoundingClientRect(), key = [r.left, r.top, r.width, r.height].map(Math.round).join(',');
        const fills = r.width >= innerWidth - 2 || r.height >= innerHeight - 2;
        same = key === last && fills ? same + 1 : 0;
        last = key;
        if (same >= 3) {
          if (v.paused || !v.requestVideoFrameCallback) return done('placed');
          v.requestVideoFrameCallback(() => done('placed, framed'));
          return;
        }
        requestAnimationFrame(tick);
      };
      requestAnimationFrame(tick);
    });
    """

    /// `then` once it has reached where it goes (at once if it has).
    func whenLanded(_ then: @escaping () -> Void) {
        if grown { then(); return }
        let before = whenGrown
        whenGrown = { before?(); then() }
    }

    /// Gone at once (what is under it shows the same).
    func remove() {
        gone = true
        link?.invalidate()
        link = nil
        whenGrown = nil
        close()
    }

    /// Gone, fading (watchdog and the page leaving before it is in).
    func fade(then: @escaping () -> Void = {}) {
        gone = true
        link?.invalidate()
        link = nil
        whenGrown = nil
        guard let layer = window.contentView?.layer else { close(); then(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { self.close(); then() } }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1
        animation.toValue = 0
        animation.duration = 0.12
        layer.add(animation, forKey: "fade")
        layer.opacity = 0
        CATransaction.commit()
    }

    private func close() {
        if let web { PiP.keepAwake(web, false, for: "fullscreen") }
        live?.stop()
        live = nil
        window.orderOut(nil)
    }
}
