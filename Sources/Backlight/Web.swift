import AppKit
import WebKit

// How every page is set up.
enum Web {
    /// Appended to WebKit's user agent so pages see exactly what Safari sends.
    /// Without "Version/… Safari/…" some sites treat the browser as an
    /// unknown embedded view and serve a lesser page.
    static let userAgentName = "Version/\(safariVersion) Safari/605.1.15"

    private static var safariVersion: String {
        for path in ["/System/Cryptexes/App/System/Applications/Safari.app", "/Applications/Safari.app"] {
            if let version = Bundle(path: path)?.infoDictionary?["CFBundleShortVersionString"] as? String {
                return version
            }
        }
        return "27.0"
    }

    /// Schemes a tab loads itself. Anything else belongs to another app.
    static let inline: Set<String> = ["http", "https", "file", "about", "data", "blob"]

    /// The cookie jar every private tab shares: in memory only, never on
    /// disk, gone when the app quits. Shared, so that a site (Google behind a
    /// VPN, say) that wants proof you are a person asks once, not per tab.
    /// Set otherwise only by a core taking over (Handover): the private tabs' cookies are in it.
    static var privateStore: WKWebsiteDataStore?

    static func configuration(privately: Bool, store: WKWebsiteDataStore? = nil) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if privately, store == nil, privateStore == nil { privateStore = .nonPersistent() }
        config.websiteDataStore = store ?? (privately ? privateStore! : .default())
        furnish(config)
        // Extensions work in private tabs as well (see Extensions.opened).
        config.webExtensionController = Extensions.shared.controller
        return config
    }

    /// Everything of Backlight's on a configuration: its scripts, message handlers and preferences. Put on a new one,
    /// and again on a view's own when a core takes it over (Tab.adopt).
    static func furnish(_ config: WKWebViewConfiguration) {
        LastingSignIns.keep(config.websiteDataStore)
        Proxy.apply(to: config.websiteDataStore)
        // A page off screen is frozen: no script, no layout, no timers, but
        // everything it holds stays as it was (see Sleep.swift).
        config.preferences.inactiveSchedulingPolicy = .suspend
        config.applicationNameForUserAgent = userAgentName
        config.preferences.isElementFullscreenEnabled = true
        PiP.allow(in: config)
        config.allowsAirPlayForMediaPlayback = true
        config.userContentController.addOwn(Sleep.typingWatch)
        config.userContentController.add(Sleep.TypedFrames.shared, contentWorld: .defaultClient, name: Sleep.typedHandler)
        config.userContentController.addOwn(Keepsake.manualScroll)
        config.userContentController.addOwn(Keepsake.videoKeys)
        config.userContentController.addOwn(MediaKeys.watch)
        config.userContentController.addOwn(PageSmalls.imageBackdrop)
        Curtain.attach(config.userContentController)
        config.userContentController.addOwn(PageEyeDropper.script)
        config.userContentController.addScriptMessageHandler(PageEyeDropper.shared, contentWorld: .page, name: PageEyeDropper.name)
        config.userContentController.addOwn(PageSmalls.blockedWatch)
        config.userContentController.add(BlockedPopups.shared, contentWorld: .page, name: PageSmalls.blockedName)
        Geolocation.attach(to: config)
        WebNotifications.attach(to: config)
        LinkPreview.attach(to: config)
        config.userContentController.addOwn(LocalDev.jsonScript)
        Debug.attach(to: config)
        config.userContentController.add(DuskRelay.shared, contentWorld: Dusk.world, name: DuskRelay.name)
        config.userContentController.add(MediaDownload.shared, contentWorld: MediaDownload.world, name: MediaDownload.name)
        YouTubeGuard.attach(to: config)
        AgentPage.attach(to: config)
        // Off in WebKit unless turned on, and so off in Safari: scripts that
        // ask for it then do their work at once instead of when the page is
        // idle. Bitwarden's, which look over the page for fields whenever it
        // changes, among them.
        enable("RequestIdleCallbackEnabled", in: config.preferences)
        // Tracking parameters (fbclid, gclid and the like) taken off links,
        // from the list macOS keeps for Safari; and an http address tried
        // over https first, falling back when that fails.
        enable("FilterLinkDecorationByDefaultEnabled", in: config.preferences)
        enable("HTTPSByDefaultEnabled", in: config.preferences)
        // Inspect Element in a page's right-click menu (WebKit's private
        // `_setDeveloperExtrasEnabled:`); nothing runs until it is chosen.
        enableDeveloperExtras(in: config.preferences)
        // Pages draw as often as the screen does (Settings › General); before
        // what was chosen in the Develop and Debug menus, which wins.
        Features.applyRefresh(to: config.preferences)
        // What was chosen in the Develop and Debug menus.
        Features.applySaved(to: config.preferences)
    }

    /// WebKit's private `_setDeveloperExtrasEnabled:`: without it a page's
    /// inspector doesn't open.
    static func enableDeveloperExtras(in preferences: WKPreferences) {
        let extras = NSSelectorFromString("_setDeveloperExtrasEnabled:")
        guard preferences.responds(to: extras), let method = class_getMethodImplementation(WKPreferences.self, extras) else { return }
        typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method, to: SetBool.self)(preferences, extras, true)
    }

    /// WebKit's features by key, listed once: a tab used to ask for the whole list (hundreds, each read by key) three
    /// times as it was made.
    @MainActor private static let features: [String: NSObject] = {
        let list = NSSelectorFromString("_features")
        guard let meta = object_getClass(WKPreferences.self), class_respondsToSelector(meta, list),
              let all = (WKPreferences.self as AnyObject).perform(list)?.takeUnretainedValue() as? [NSObject] else { return [:] }
        var byKey: [String: NSObject] = [:]
        for feature in all { if let key = feature.value(forKey: "key") as? String { byKey[key] = feature } }
        return byKey
    }()

    /// Turns on one of WebKit's features by its key, with WebKit's private
    /// `_features` and `_setEnabled:forFeature:`; nothing if they are gone.
    private static func enable(_ key: String, in preferences: WKPreferences) {
        let set = NSSelectorFromString("_setEnabled:forFeature:")
        guard let feature = features[key], preferences.responds(to: set),
              let method = class_getMethodImplementation(WKPreferences.self, set)
        else { return }
        typealias SetFeature = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        unsafeBitCast(method, to: SetFeature.self)(preferences, set, true, feature)
    }
}

// MARK: - questions a page may ask

/// WebKit does nothing with alert(), confirm(), prompt() or a file input
/// unless somebody answers; each is the system's own sheet on the page's
/// window.
enum Dialogs {
    static func alert(from frame: WKFrameInfo, saying message: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = frame.securityOrigin.host.isEmpty ? "This page says" : "\(frame.securityOrigin.host) says"
        alert.informativeText = message
        return alert
    }

    /// Marks a sheet a page's question is on: it may stay up across an update (Handover), since its answer goes to
    /// WebKit, which the code that asked can still tell.
    static let pageSheet = NSUserInterfaceItemIdentifier("backlight.sheet.page")
    /// Posted with the alert once it is answered, for a core that has taken over the tab since it was asked.
    static let answeredElsewhere = Notification.Name("backlight.dialog.answered")

    static func show(_ alert: NSAlert, over webView: WKWebView, answered: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = webView.window {
            alert.window.identifier = pageSheet
            alert.beginSheetModal(for: window) { response in
                NotificationCenter.default.post(name: answeredElsewhere, object: alert)
                answered(response)
            }
        } else {
            answered(alert.runModal())
        }
    }
}

extension Tab: WKUIDelegate {
    /// Where the window is, for a page asking `outerWidth`, `outerHeight`, `screenX` and `screenY`. Unanswered,
    /// WebKit says a window of no size at the bottom of the screen: what a browser with no window (a headless
    /// one, as bot checks see it) says, and Google Docs on an older Safari took 0 / innerWidth for a quarter zoom.
    /// Safari answers with its window. This answers with the window as tall as it is but only as wide as the page,
    /// at the page's own place across: the sidebar beside a page is none of Safari's chrome, and counted,
    /// `outerWidth - innerWidth` passes 160, which Discord takes for docked DevTools and signs you out.
    @objc(_webView:getWindowFrameWithCompletionHandler:)
    func webView(_ webView: WKWebView, getWindowFrameWithCompletionHandler done: @escaping (CGRect) -> Void) {
        done(windowFrame(for: webView))
    }

    /// The identifier of the agent's backstage panel (AgentBackstage.swift), where a page is out of every screen.
    static let backstageIdentifier = "backlight.agent.backstage"

    /// The frame a page reads as its window's (in the screen's coordinates, as AppKit has them).
    func windowFrame(for webView: WKWebView) -> CGRect {
        // A page out of sight (a tab behind, one the agent reads) is in no window: it reads the window its tab
        // belongs to, as wide as it is laid out itself.
        // One hung backstage for the agent (AgentBackstage.swift) is out of every screen: it reads its tab's window.
        let own = webView.window?.identifier?.rawValue == Tab.backstageIdentifier ? nil : webView.window
        let window = own ?? (host as? BrowserWindow)?.window ?? Windows.front?.window ?? NSApp.mainWindow
        let width = webView.bounds.width
        guard let frame = window?.frame else {
            let screen = NSScreen.main?.visibleFrame ?? .zero
            return CGRect(x: screen.minX, y: screen.minY, width: width, height: webView.bounds.height)
        }
        guard width > 0 else { return frame }
        let across = own != nil ? webView.convert(webView.bounds, to: nil).minX : 0
        return CGRect(x: frame.minX + across, y: frame.minY, width: width, height: max(frame.height, webView.bounds.height))
    }

    /// A question from the page, shown. The
    /// one that is up is kept with its tab meanwhile, so the agent, in a tab it
    /// works in, can see it and answer it too.
    private func ask(_ alert: NSAlert, _ kind: String, _ message: String, field: NSTextField? = nil, over webView: WKWebView,
                     answered: @escaping (NSApplication.ModalResponse) -> Void) {
        dialog = Question(kind: kind, message: message, alert: alert, field: field)
        dialogBegan.wake()
        Dialogs.show(alert, over: webView) { [weak self] answer in
            self?.dialog = nil
            self?.dialogEnded.wake()
            answered(answer)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor () -> Void) {
        let alert = Dialogs.alert(from: frame, saying: message)
        alert.addButton(withTitle: "OK")
        ask(alert, "alert", message, over: webView) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (Bool) -> Void) {
        let alert = Dialogs.alert(from: frame, saying: message)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        ask(alert, "confirm", message, over: webView) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) {
        let alert = Dialogs.alert(from: frame, saying: prompt)
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: defaultText ?? "")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        ask(alert, "prompt", prompt, field: field, over: webView) { completionHandler($0 == .alertFirstButtonReturn ? field.stringValue : nil) }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
        // Files the person just let the agent give this page (its upload tool).
        if let offered, offered.until > Date() {
            self.offered = nil
            offerTaken.wake()
            return completionHandler(parameters.allowsMultipleSelection ? offered.files : Array(offered.files.prefix(1)))
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        let finish: (NSApplication.ModalResponse) -> Void = { completionHandler($0 == .OK ? panel.urls : nil) }
        if let window = webView.window {
            panel.identifier = Dialogs.pageSheet
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(panel.runModal())
        }
    }

    /// A site framed in another asking for its own cookies there (document.requestStorageAccess, after a click in the
    /// frame): Teams' SharePoint tab, a comment box or a sign-in set into another site's page. WebKit passes the
    /// question on only through this private method; unanswered, the page's request never settled. Asked as Safari asks;
    /// WebKit keeps a yes for that pair of sites itself. An agent working with nothing asked is told no.
    @objc(_webView:requestStorageAccessPanelForDomain:underCurrentDomain:completionHandler:)
    func requestStorageAccess(_ webView: WKWebView, domain: String, under current: String, completionHandler: @escaping (Bool) -> Void) {
        guard !agentUnasked, !domain.isEmpty, !current.isEmpty, domain != current else { return completionHandler(false) }
        let alert = NSAlert()
        alert.messageText = "Let \(domain) use its cookies on \(current)?"
        alert.informativeText = "\(domain) is part of this page and wants what it keeps on this Mac, such as your sign-in there. It could then know you were on \(current)."
        alert.addButton(withTitle: "Don't Allow")
        alert.addButton(withTitle: "Allow")
        Dialogs.show(alert, over: webView) { answer in completionHandler(answer == .alertSecondButtonReturn) }
    }

    /// The pointer over a link: where it goes, at the page's bottom left (Settings › General), as Safari and Chrome say.
    @objc(_webView:mouseDidMoveOverElement:withFlags:userInfo:)
    func mouseDidMoveOver(_ webView: WKWebView, _ element: NSObject?, _ flags: UInt, _ userInfo: NSObject?) {
        guard StatusLine.on, let window = host as? BrowserWindow, window.shell.selected === self else { return }
        let link = element?.value(forKey: "absoluteLinkURL") as? URL
        window.statusLine.show(link.map { Address.prettyFull($0) }, in: window.pageArea)
    }

    /// A page asking for the pointer (element.requestPointerLock), as browser games and 3D viewers do to turn the mouse
    /// into a camera. WebKit grants it on the Mac only through this private method; unanswered, every request was
    /// refused. Yes for the tab in front, never an agent's; the window says how to get the pointer back (Esc, which
    /// WebKit takes for the page itself) (after Search's PointerLock).
    @objc(_webViewDidRequestPointerLock:completionHandler:)
    func requestPointerLock(_ webView: WKWebView, completionHandler: @escaping (Bool) -> Void) {
        guard !agentUnasked, !isWorkedIn, let window = host as? BrowserWindow, window.shell.selected === self, webView.window?.isKeyWindow == true
        else { return completionHandler(false) }
        completionHandler(true)
        window.say("Press Esc to show your pointer")
    }

    @objc(_webViewDidLosePointerLock:)
    func lostPointerLock(_ webView: WKWebView) {}

    /// The page in front stopped answering, stuck in its own script (yab's Deaf: X's player went round a loop it never
    /// left). Said in the window with a Reload that starts the page again in a fresh process: an ordinary reload asks
    /// the stuck process first. Tabs out of sight are frozen, so this is only ever the page you see.
    @objc(_webViewWebProcessDidBecomeUnresponsive:)
    func webProcessDidBecomeUnresponsive(_ webView: WKWebView) {
        guard let window = host as? BrowserWindow, window.shell.selected === self, !isWorkedIn else { return }
        Debug.log("tab", "\(name): its page stopped answering")
        hungSaid = true
        window.say("\(name) isn't answering", actions: [
            Toast.Action(title: "Reload", symbol: "arrow.clockwise", help: "Start the page again in a fresh process", label: "Reload the page") { [weak self, weak webView] in
                guard let self, let webView, self.webView === webView else { return }
                self.hungSaid = false
                if self.isFrozen {
                    self.lostWhileFrozen()
                    if let url = self.url { self.load(url) }
                    return
                }
                let kill = NSSelectorFromString("_killWebContentProcessAndResetState")
                if webView.responds(to: kill) { webView.perform(kill) } else { webView.reload() }
            }
        ], lasting: true)
    }

    @objc(_webViewWebProcessDidBecomeResponsive:)
    func webProcessDidBecomeResponsive(_ webView: WKWebView) {
        guard hungSaid, let window = host as? BrowserWindow else { return }
        hungSaid = false
        if window.shell.toast?.text.hasSuffix("isn't answering") == true { window.dismissToast() }
    }

    /// "Leave this page?": the page's beforeunload asked, before a link, a typed address, a reload or a close by hand
    /// takes it away (WebKit asks only a delegate that answers this private method; without one it answered Leave, and
    /// what was typed went without a word). WebKit lets a page ask only once someone has used it.
    @objc(_webView:runBeforeUnloadConfirmPanelWithMessage:initiatedByFrame:completionHandler:)
    func runBeforeUnloadConfirmPanel(_ webView: WKWebView, message: String, initiatedByFrame frame: WKFrameInfo,
                                     completionHandler: @escaping (Bool) -> Void) {
        if agentUnasked { return completionHandler(true) }
        // Quitting, or its window closing: one question for all the pages (Leaving).
        if Leaving.refused(self) { return completionHandler(false) }
        if leaveAsked != nil { leaveAsked = .asking }
        let alert = NSAlert()
        alert.messageText = "Leave this page?"
        alert.informativeText = "\(frame.securityOrigin.host.isEmpty ? "This page" : frame.securityOrigin.host) may not have saved what you changed."
        // Stay is the default: Return keeps what was typed.
        alert.addButton(withTitle: "Stay")
        alert.addButton(withTitle: "Leave")
        Dialogs.show(alert, over: webView) { [weak self] answer in
            let leave = answer == .alertSecondButtonReturn
            if !leave { self?.leaveAsked = nil }
            completionHandler(leave)
        }
    }

    /// window.open and target=_blank: a new tab beside this one, built from
    /// the configuration WebKit hands over so the two pages can talk.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let host else { return nil }
        let tab = Tab(configuration: configuration)
        tab.openedByPage = true
        // ⌘ asks for it behind (or in front, as Settings › Tabs says); a plain click on a link that opens a window comes forward.
        let behind = UserDefaults.standard.object(forKey: "links.background") as? Bool ?? true
        var foreground = action.modifierFlags.contains(.command) ? (action.modifierFlags.contains(.shift) == behind) : true
        // A page that isn't the one looked at (an agent works in it, or its own script did it) doesn't take the place of the one that is.
        if let window = host as? BrowserWindow, !window.shows(self) { foreground = false }
        host.insert(tab, after: self, select: foreground)
        Sleep.noteScriptWindow(tab, opener: self)
        return tab.webView
    }

    /// The page called window.close(). Only a tab a page opened (window.open, target=_blank), or an extension's own
    /// page, may be closed so, as in
    /// Chrome: WebKit lets any tab whose history is one page close itself, and a sign-in that came back through
    /// redirects (Sign in with Apple) left exactly that, so the site's thank-you page closed the person's own tab,
    /// signed in to nothing (after Search, 1.0.x).
    func webViewDidClose(_ webView: WKWebView) {
        if Leaving.agreed(self) { return }
        // Closed by hand and its page said it may go (BrowserWindow.closeAsking).
        if leaveAsked == .asking {
            leaveAsked = nil
            host?.close(self)
            return
        }
        if leaveAsked == .waiting {
            Leaving.heardOut(self) { [weak self] in
                guard let self, self.leaveAsked == .waiting else { return }
                self.leaveAsked = nil
                self.host?.close(self)
            }
            return
        }
        // An extension's own page (its pop-out, a tab it opened) closes itself as in Chrome.
        guard openedByPage || url?.scheme == Extensions.scheme else { return }
        host?.close(self)
    }
}

/// A sign-in lasts as long as the site says it does.
///
/// WebKit's tracking prevention, on in every app made with it, cut sign-ins short: a cookie a page's own script
/// writes lived 7 days at most, and so did one a site sets from a server of its under another name (YouTube's sign-in
/// comes from accounts.youtube.com, in a frame) and what a site keeps in its storage after 7 days without a visit.
/// YouTube and Reddit signed out every week (yab's register, LastingSignIns.swift there). Tracking prevention is one
/// switch, and third-party cookie blocking is part of it: so with it off, cookies follow Safari's old rule "Allow from
/// websites I visit": a frame or a request from another site may set one only for a site you have opened yourself.
/// The ad networks you never open set nothing, and uBlock blocks the rest. A private tab's store keeps WebKit's rules.
enum LastingSignIns {
    private static let tracking = NSSelectorFromString("_setResourceLoadStatisticsEnabled:")
    private static let policy = NSSelectorFromString("_setCookieAcceptPolicy:completionHandler:")
    private static let done = NSHashTable<WKWebsiteDataStore>.weakObjects()

    static func keep(_ store: WKWebsiteDataStore) {
        guard store.isPersistent, !done.contains(store) else { return }
        done.add(store)
        if store.responds(to: tracking) {
            typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(store.method(for: tracking), to: SetBool.self)(store, tracking, false)
        }
        let cookies = store.httpCookieStore
        guard cookies.responds(to: policy) else { return }
        // WebKit calls the handler without checking it: it must be a block, and it escapes.
        typealias SetPolicy = @convention(c) (AnyObject, Selector, UInt, @escaping @convention(block) () -> Void) -> Void
        unsafeBitCast(cookies.method(for: policy), to: SetPolicy.self)(
            cookies, policy, HTTPCookie.AcceptPolicy.onlyFromMainDocumentDomain.rawValue, {})
    }
}
