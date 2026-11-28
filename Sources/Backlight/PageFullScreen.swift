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
    private var observers: [NSObjectProtocol] = []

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
    @objc func _webViewDidEnterFullscreen(_ view: NSView) { note("did enter", view) }
    @objc func _webViewWillExitFullscreen(_ view: NSView) { note("will exit", view) }
    @objc func _webViewDidExitFullscreen(_ view: NSView) {
        PageFullScreen.active = false
        if returning == nil { forget() }
        note("did exit", view)
        Windows.all.forEach { $0.pageLeftFullScreen() }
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
            method_setImplementation(method, imp_implementationWithBlock(wrapper))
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
            method_setImplementation(method, imp_implementationWithBlock(wrapper))
        }

        typealias Began = @convention(c) (AnyObject, Selector, CGRect, CGRect, UnsafeMutableRawPointer?) -> Void
        let began = NSSelectorFromString("beganEnterFullScreenWithInitialFrame:finalFrame:completionHandler:")
        if let method = class_getInstanceMethod(controllerClass, began) {
            let original = unsafeBitCast(method_getImplementation(method), to: Began.self)
            let wrapper: @convention(block) (AnyObject, CGRect, CGRect, UnsafeMutableRawPointer?) -> Void = { controller, initial, final, handler in
                let from = MainActor.assumeIsolated {
                    // Joining desktops as it will in place before WebKit orders it in (enterInPlace): WebKit gives it
                    // back its own way right after, and that, for a moment, was enough for macOS to take it off the
                    // desktop of Backlight's full screen and go to another (recorded).
                    if inPlace, let window = (controller as? NSWindowController)?.window { window.collectionBehavior = inPlaceBehavior }
                    return shared.startingFrame(for: controller, initial: initial, final: final)
                }
                original(controller, began, from, final, handler)
            }
            method_setImplementation(method, imp_implementationWithBlock(wrapper))
        }

        typealias Finish = @convention(c) (AnyObject, Selector) -> Void
        let finish = NSSelectorFromString("completeFinishExitFullScreenAnimation")
        if let method = class_getInstanceMethod(controllerClass, finish) {
            let original = unsafeBitCast(method_getImplementation(method), to: Finish.self)
            let wrapper: @convention(block) (AnyObject) -> Void = { controller in
                let cover = MainActor.assumeIsolated { shared.coverForReturn(controller) }
                original(controller, finish)
                if let cover { MainActor.assumeIsolated { shared.uncoverWhenSettled(cover, controller) } }
            }
            method_setImplementation(method, imp_implementationWithBlock(wrapper))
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
            class_addMethod(windowClass, selector, imp_implementationWithBlock(wrapper), method_getTypeEncoding(inherited))
        }
    }

    // MARK: - fn F

    /// fn F (the Globe key and F) is Backlight's full screen, the window's, never the page's: macOS took the window
    /// into full screen and the key went on to the page as an F, which YouTube takes as its own full-screen key, so
    /// both went in and out together (reported). With a page in its own full screen in front, fn F takes it out.
    private static func installGlobeF() {
        _ = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.function, .command, .control, .option, .shift])
            guard event.keyCode == 3, flags == .function, !event.isARepeat else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                let key = NSApp.keyWindow
                if let window = shared.fullWindow, key === window, let controller = shared.controller {
                    Debug.log("fullscreen", "fn F: the page leaves its full screen")
                    controller.perform(NSSelectorFromString("requestExitFullScreen"))
                    return true
                }
                guard let window = key as? ShellWindow else { return false }
                Debug.log("fullscreen", "fn F: Backlight's full screen")
                window.toggleFullScreen(nil)
                return true
            }
            return handled ? nil : event
        }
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
        best = { v, x, y, w: pw, h: ph };
      }
      if (!best) return null;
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
    }
    private var shot: Shot?
    private weak var placeholder: NSView?
    private var stillView: NSImageView?

    private func measure(for controller: AnyObject) {
        let key = ObjectIdentifier(controller)
        shot = Shot(controller: key)
        guard let object = controller as? NSObject, let web = Self.webView(of: object), let window = web.window else {
            Debug.log("fullscreen", "measuring: no page view")
            return
        }
        // Where the page's view is on the screen now: it is moved into WebKit's window before the answer comes.
        let onScreen = window.convertToScreen(web.convert(web.bounds, to: nil))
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
        guard stillView == nil, let placeholder, let window = placeholder.window, let picture = shot?.picture, let still = shot?.still else { return }
        let view = NSImageView(frame: placeholder.convert(window.convertFromScreen(picture), from: nil))
        view.image = still
        view.imageScaling = .scaleAxesIndependently
        view.wantsLayer = true
        placeholder.addSubview(view)
        stillView = view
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
                    self.stillView?.image = image
                    CATransaction.commit()
                    Debug.log("fullscreen", "video's frame taken in \(Int(Date().timeIntervalSince(asked) * 1000)) ms")
                }
                finish()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { MainActor.assumeIsolated { finish() } }
    }

    /// Coming out in place, until WebKit has put the page back.
    private var returning: ObjectIdentifier?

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
        }
        superview.addSubview(cover, positioned: .above, relativeTo: placeholder)
        return cover
    }

    /// Waits until the page's layout has stood still for 15 frames, a heuristic (nothing tells when a page is done
    /// re-laying itself out: YouTube did it again 0.35 s after a change of size, after five still frames), and a
    /// playing video has shown a frame. 1.2 s at most, by a timer too, since frames don't come while the window is
    /// covered.
    private static let settleScript = """
    return await new Promise((resolve) => {
      const start = performance.now();
      let quiet = 0, changes = 0, over = false, framed = true;
      const watch = new ResizeObserver(() => { quiet = 0; changes++; });
      const done = () => {
        if (over) return;
        over = true; watch.disconnect();
        resolve(JSON.stringify({ waited: Math.round(performance.now() - start), changes, framed }));
      };
      watch.observe(document.documentElement);
      for (const v of document.querySelectorAll('video')) {
        watch.observe(v);
        if (!v.paused && v.requestVideoFrameCallback && v.getBoundingClientRect().width > 0) {
          framed = false;
          v.requestVideoFrameCallback(() => { framed = true; });
        }
      }
      setTimeout(done, 1200);
      const tick = () => { if (over) return; if (++quiet >= 15 && framed) done(); else requestAnimationFrame(tick); };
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
        fade.duration = 0.18
        cover.layer?.add(fade, forKey: "fade")
        cover.layer?.opacity = 0
        CATransaction.commit()
    }

    private func uncoverWhenSettled(_ cover: NSView, _ controller: AnyObject) {
        returning = nil
        let web = (controller as? NSObject).flatMap(Self.webView(of:))
        Self.whenSettled(web) { said in
            Debug.log("fullscreen", "page settled: \(said)")
            Self.fadeAway(cover) { self.forget() }
        }
    }

    // MARK: - Backlight's own full screen

    /// A video's frame and where it is in its window.
    struct Still {
        let image: CGImage
        let rect: NSRect
    }

    /// The largest video in sight in `web` and its frame now, or nil; `then` within a fifth of a second (a watchdog
    /// for a page that doesn't answer).
    static func videoFrame(in web: WKWebView?, then: @escaping (Still?) -> Void) {
        var done = false
        let finish = { (still: Still?) in
            guard !done else { return }
            done = true
            then(still)
        }
        guard let web, web.window != nil else { finish(nil); return }
        web.evaluateJavaScript(measureScript, in: nil, in: world) { result in
            MainActor.assumeIsolated {
                guard case .success(let value) = result, let text = value as? String,
                      let n = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                      let x = n["x"] as? Double, let y = n["y"] as? Double, let w = n["w"] as? Double, let h = n["h"] as? Double,
                      let iw = n["iw"] as? Double, let ih = n["ih"] as? Double, iw > 0,
                      let url = n["still"] as? String, let comma = url.firstIndex(of: ","),
                      let data = Data(base64Encoded: String(url[url.index(after: comma)...])),
                      let image = NSImage(data: data)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { finish(nil); return }
                let bounds = web.bounds, scale = bounds.width / iw
                let top = max(0, bounds.height - ih * scale)
                let inView = NSRect(x: x * scale, y: web.isFlipped ? top + y * scale : bounds.height - top - (y + h) * scale,
                                    width: w * scale, height: h * scale)
                finish(Still(image: image, rect: web.convert(inView, to: nil)))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { finish(nil) } }
    }

    /// A picture of `window` with the video's frame drawn where the video is: a picture of the window has the video's
    /// box empty (a blurred grey on YouTube), which grew to the screen and back with Backlight's full screen (recorded).
    static func picture(_ picture: CGImage?, with still: Still?, of window: NSWindow) -> CGImage? {
        guard let picture, let still, window.frame.width > 0 else { return picture }
        let scale = CGFloat(picture.width) / window.frame.width
        guard let context = CGContext(data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: picture.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return picture }
        context.interpolationQuality = .high
        context.draw(picture, in: CGRect(x: 0, y: 0, width: picture.width, height: picture.height))
        let rect = still.rect
        context.draw(still.image, in: CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale))
        return context.makeImage() ?? picture
    }

    /// `picture` over the whole of `window` (or over `rect` of it, in the window's coordinates) until its page has settled at the window's new size, then faded away. The
    /// window shown at its new size had the page as it was laid out for the old one for a few frames (black beside it)
    /// and a playing video's box empty for a quarter of a second, then the page laid out again (recorded).
    static func hold(_ picture: CGImage?, over window: NSWindow, in rect: NSRect? = nil, page web: WKWebView?) {
        guard let picture, let content = window.contentView else { return }
        let cover = NSView(frame: content.bounds)
        cover.wantsLayer = true
        cover.autoresizingMask = [.width, .height]
        if let rect {
            // Where the anchor stood (below the row beside the notch), black around it, as macOS showed it.
            cover.layer?.backgroundColor = NSColor.black.cgColor
            let shown = CALayer()
            shown.frame = content.convert(rect, from: nil)
            shown.contents = picture
            shown.contentsGravity = .resize
            cover.layer?.addSublayer(shown)
        } else {
            cover.layer?.contents = picture
            cover.layer?.contentsGravity = .resize
        }
        content.addSubview(cover)
        whenSettled(web) { said in
            Debug.log("edges", "page settled under the cover: \(said)")
            fadeAway(cover)
        }
    }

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

        Self.setOpacity(backdrop, 1, animated: true)
        let duration = Self.duration
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let controller = self.controller else { return }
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
        if let backdrop { Self.setOpacity(backdrop, 0, animated: true) }
        // WebKit fades its black from black to the colour its view has, which is black by now: the page came back at
        // once at the end (recorded). Clear, it fades in under the shrinking video.
        Debug.log("fullscreen", "coming out in place")
        if let background = Self.view(controller, "_backgroundView") {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            background.layer?.backgroundColor = NSColor.clear.cgColor
            CATransaction.commit()
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let controller = self.controller else { return }
                // The video's frame now, where it has landed, over WebKit's picture of the page: what stood there was
                // the frame from going in, and WebKit's own picture of the video's spot is black.
                self.grabFrame(controller) {
                    controller.perform(NSSelectorFromString("windowDidExitFullScreen:"), with: Notification(name: NSWindow.didExitFullScreenNotification, object: window))
                    self.putBack()
                }
            }
        }
        call(controller, "window:startCustomAnimationToExitFullScreenWithDuration:", window, duration: Self.duration)
        CATransaction.commit()
        return true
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
        stillView?.removeFromSuperview()
        stillView = nil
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
    /// the page leaves it, as it would its own desktop being left.
    private func startWatching() {
        guard observers.isEmpty else { return }
        let leave: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated {
                let shared = PageFullScreen.shared
                guard let controller = shared.controller, let window = shared.fullWindow else { return }
                guard !NSApp.isActive || !window.isOnActiveSpace else { return }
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
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main, using: rekey),
            NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: leave),
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: leave),
        ]
    }

    private func stopWatching() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observers = []
    }
}
