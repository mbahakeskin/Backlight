import AppKit
import Observation
import WebKit

/// What a tab needs from the window it lives in.
protocol TabHost: AnyObject {
    func insert(_ tab: Tab, after opener: Tab?, select: Bool)
    func close(_ tab: Tab)
    func open(_ url: URL, from tab: Tab?, select: Bool)
    func retitled(_ tab: Tab)
    func painted(_ tab: Tab)
}

/// One page. Its web view is built only when first needed, so a tab that has
/// never been looked at costs no web content process.
@Observable
final class Tab: NSObject, Identifiable {
    /// Its own, and the same after an update has passed it on (Handover).
    @ObservationIgnored private(set) var id = UUID()
    let isPrivate: Bool

    @ObservationIgnored weak var host: (any TabHost)?
    /// The tab a link in which opened this one.
    @ObservationIgnored weak var opener: Tab?
    /// A page's script opened it (window.open, target=_blank), in this run of the app: the only kind of tab a page
    /// may close with window.close().
    @ObservationIgnored var openedByPage = false
    /// The address last loaded again after an answer with no address (see decidePolicyFor response), so that it is tried
    /// once only.
    @ObservationIgnored var emptyAnswerRetried: URL?
    /// Closing it by hand asked its page first (BrowserWindow.closeAsking): waiting on the page, or its question up.
    enum LeaveAsk { case waiting, asking }
    @ObservationIgnored var leaveAsked: LeaveAsk?
    /// The address another one was tried for (NetRetry.instead), and the one being tried again after it failed.
    @ObservationIgnored var triedInstead: URL?
    @ObservationIgnored var insteadTried: URL?
    /// Its page was ended for growing past the memory ceiling (MemoryCeiling), and how big it was then.
    @ObservationIgnored var stoppedForMemory: UInt64?
    /// Dusk settings changed while this tab was frozen; reapplied on thaw.
    @ObservationIgnored var duskStale = false
    /// Its first load waits its turn behind other pages loading out of sight (LoadTurns).
    @ObservationIgnored var waitingTurn: (() -> Void)?
    /// Where the page says its site's search is described (OpenSearch), for Tab › Add This Site's Search (Keywords).
    @ObservationIgnored var offeredSearch: URL?
    /// The window said its page isn't answering (webProcessDidBecomeUnresponsive).
    @ObservationIgnored var hungSaid = false
    @ObservationIgnored var retrying: (url: URL, attempt: Int)?

    private(set) var title = ""
    private(set) var url: URL?
    /// When the page last went into or out of its own full screen (see PiP.follow).
    @ObservationIgnored var fullscreenChanged = Date.distantPast
    /// The address Backlight's page about a failed load stands in for.
    @ObservationIgnored private var errorShown: URL?
    private(set) var isLoading = false
    private(set) var progress = 0.0
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    var icon: NSImage? { didSet { if icon !== oldValue { iconPNG = nil } } }
    /// The icon as the session keeps it (a 32-pixel PNG), made once per icon rather than at every save.
    @ObservationIgnored var iconPNG: Data?
    var pinned = false
    /// The group it belongs to, if any (Groups.swift).
    var group: TabGroup?
    /// Whose cookies and history it uses (Profiles.swift); set as it is put in a window.
    var profile: Profile = Profiles.main
    /// Its page's text is a translation (Translate.swift), and one is being made.
    var isTranslated = false
    var isTranslating = false
    /// Its page is making sound now (Mute.swift), and what the tab itself has said about its sound (nil: its site's say stands).
    var isPlayingAudio = false
    /// The camera and the microphone as the page has them (CaptureMark).
    var camera: WKMediaCaptureState = .none
    var microphone: WKMediaCaptureState = .none
    var muteSaid: Bool?
    @ObservationIgnored var audioWatch: AudioWatch?
    /// The speaker stays for a moment after the sound stops (a gap between songs, a video ending into the next).
    @ObservationIgnored var audioQuiet: Task<Void, Never>?
    /// Its timers kept at full pace while it plays out of sight (Tab.fullPace), and the wait before they slow again.
    @ObservationIgnored var pacing = false
    @ObservationIgnored var paceEnd: Task<Void, Never>?
    /// The page has the camera or the microphone (Calls).
    @ObservationIgnored var onCall = false
    /// Whether its page has an article, and the reader over it (Reader.swift).
    let readerState = ReaderState()
    /// Its page was let go to give the memory back (see Sleep.swift); it
    /// comes back where it was when the tab is next shown.
    private(set) var isUnloaded = false
    /// Darkened by Dusk, as its page last said (see Dusk.swift).
    var dusked = false
    /// What the page measured: true, dark by itself; nil, not yet measured.
    @ObservationIgnored var duskNative: Bool?
    /// The page's frames that asked whether it is darkened, to be told when
    /// that changes; let go of with the page.
    @ObservationIgnored var duskFrames: [WKFrameInfo] = []
    /// What the page loads that looks like video, on a site listed for the
    /// download button (see MediaSniffer.swift).
    @ObservationIgnored var sniffer: MediaSniffer?

    /// Location answers given in this tab, by site (see Permissions.swift).
    @ObservationIgnored var locationAnswers: [String: Bool] = [:]
    /// Notification answers likewise (see Notifications.swift).
    @ObservationIgnored var notificationAnswers: [String: Bool] = [:]
    /// Its page is suspended (see Freeze in Sleep.swift).
    @ObservationIgnored var isFrozen = false
    /// When it was last on screen.
    @ObservationIgnored var lastSeen = Date()
    /// Whether the page, when it was last on screen, held something typed and not sent.
    @ObservationIgnored var hasTypedInput = false
    /// The frames in the page now that something was typed in (Sleep.typingWatch).
    @ObservationIgnored var typedFrames: [WKFrameInfo] = []
    /// What the page looked like when it was last on screen, as a JPEG, shown
    /// while an unloaded tab loads again.
    @ObservationIgnored var snapshot: Data?
    /// Which picture is the latest asked for: one that takes longer to encode than the next took to ask for must not
    /// replace it.
    @ObservationIgnored var snapshotToken = 0
    /// Where the page was scrolled to when it was last on screen. WebKit's
    /// saved state doesn't carry it for the page being shown, so an unloaded
    /// tab scrolls back here itself once it has loaded.
    @ObservationIgnored var scrolled: CGPoint?
    @ObservationIgnored var scrollBack: CGPoint?
    /// The boxes and frames that were scrolled when it was last on screen, as Keepsake.collect wrote them (kept in the
    /// session), and the same waiting to be put back once it has loaded again.
    @ObservationIgnored var innerScroll: String?
    @ObservationIgnored var innerBack: String?
    /// Its page's session storage when it was last on screen (in memory only), and the script giving it back to the
    /// next view, until that view's page has loaded (Keepsake.swift).
    /// What the page kept for the length of its tab, as WebKit gave it (Keepsake.swift); in memory only.
    @ObservationIgnored var sessionBlob: Data?

    @ObservationIgnored private(set) var webView: WKWebView?
    @ObservationIgnored private var configuration: WKWebViewConfiguration?
    /// The cookie jar it was made with, kept across an unload.
    @ObservationIgnored private var store: WKWebsiteDataStore?
    /// Its back-forward list and scroll position, kept across an unload.
    @ObservationIgnored private var savedState: Any?
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []
    /// Its video is in Picture in Picture (see PiP.swift).
    @ObservationIgnored var inPictureInPicture = false
    /// When its web process last ended, for telling a crash loop apart.
    @ObservationIgnored private var crashes: [Date] = []

    // What the Develop menu set for this tab, kept across an unload (see
    // Develop.swift and Viewport.swift).
    @ObservationIgnored var userAgent: String?
    /// The size its page is shown at, in a frame (Stage.swift); `nil` fills the window.
    @ObservationIgnored var stageSize: CGSize?
    /// The window an extension asked for, when this page is its popup (Popout.swift).
    @ObservationIgnored var popout: PopoutWindow?
    /// What extensions are given for this tab, the same one for as long as it lasts (ExtensionStand).
    @ObservationIgnored private var standing: (any WKWebExtensionTab)?
    var stand: any WKWebExtensionTab {
        if let standing { return standing }
        let made = TabStand()
        made.target = self
        standing = made
        return made
    }
    @ObservationIgnored var look: NSAppearance.Name?
    @ObservationIgnored var javaScriptOff = false
    @ObservationIgnored var imagesOff = false
    @ObservationIgnored var stylesOff = false
    @ObservationIgnored var crossOriginOff = false
    @ObservationIgnored var localFilesOff = false
    /// The site whose saved zoom the page has, so that zoom is put on only
    /// when the site changes (see Tab.applySiteZoom).
    @ObservationIgnored var zoomedFor: String?
    /// The site whose Develop settings this tab is following (SiteDevelop.swift).
    @ObservationIgnored var developHost: String?

    /// Touch events are made for its pages (TouchEmulation.swift), and the script that does it.
    @ObservationIgnored var touch = false
    @ObservationIgnored var touchScript: WKUserScript?
    /// The agent works in it with the developer tools on: its console and network are watched (AgentPage.watch).
    @ObservationIgnored var agentWatched = false
    /// The controller of scripts it is counted on for the watching (AgentPage.applyWatch), if any.
    @ObservationIgnored weak var watchController: WKUserContentController?
    /// YouTube stopped a video in this tab under Chrome's agent: Safari's here from now on (YouTubeGuard).
    @ObservationIgnored var youTubeAsSafari = false
    /// The script that tells YouTube's page script the truth while its servers are told "Chrome" (SiteDevelop.scriptTruth).
    @ObservationIgnored var scriptTruth: (script: WKUserScript, controller: WKUserContentController)?
    // What the agent tools keep with a tab (see Agent.swift).
    /// Its number, as the agent knows it.
    @ObservationIgnored var agentNumber: Int?
    /// Opened by the agent (`open`, or a link in a page it worked in): the tabs `close` with `yours` may close. A tab the
    /// person had open and the agent was let into is not one, whatever it did there.
    @ObservationIgnored var agentOpened = false
    /// The web view's points to a pixel of the last picture the agent took.
    @ObservationIgnored var agentScale: CGFloat = 1
    /// The last pictures it took, by number, so a click can be given in the
    /// pixels of a part of the view or of a tile of the page (see PictureFrame).
    @ObservationIgnored var agentFrames: [Int: PictureFrame] = [:]
    @ObservationIgnored var agentPictures = 0
    // What the agent waits for in a page, each woken by its own event (see Waiters).
    /// Main-frame navigations the page's delegate was asked about and let go: one begun by
    /// a click is decided before it shows as loading, so this is how a wait knows to wait.
    @ObservationIgnored var navigationIntents = 0
    @ObservationIgnored var agentIntents = 0
    @ObservationIgnored let loadEnded = Waiters()
    @ObservationIgnored let loadBegun = Waiters()
    /// How many documents have come to be in this tab: a script that began in one is lost when it goes (see Call.script).
    @ObservationIgnored var commits = 0
    /// An element the person picked for the agent (AgentPick.swift), until the agent has read it.
    @ObservationIgnored var picked: String?
    /// The language its document is in, when it is not English (see Call.language), said once for each document.
    @ObservationIgnored var language: (documents: Int, name: String?)?
    @ObservationIgnored let dialogEnded = Waiters()
    @ObservationIgnored let dialogBegan = Waiters()
    @ObservationIgnored let offerTaken = Waiters()

    /// Until the page is no longer loading.
    func settled(atMost seconds: Double = 10) async {
        guard let web = webView, web.isLoading else { return }
        await loadEnded.wait(atMost: seconds)
    }

    /// Until the page has begun loading, if it hasn't: for a navigation that was decided on and not yet started.
    func beginning(atMost seconds: Double) async {
        guard let web = webView, !web.isLoading else { return }
        await loadBegun.wait(atMost: seconds)
    }
    /// What the page logged and loaded, while the developer tools are on.
    struct Logged {
        let id: Int
        let date: Date
        let kind: String
        let text: String
        /// For a network line, with the bodies turned on: the whole of it.
        let detail: String
        /// Whose page it was: a tab goes from site to site, and the agent may be let into one and not the other.
        let site: String?
        /// For a call that changes something: which of `rawCalls` it is.
        var call = 0
    }
    /// A call that changes something, as the page made it, whole: what `api` sends again. Never shown to the agent.
    struct RawCall {
        let method: String
        let url: String
        let headers: [String: String]
        let body: String?
        let form: [[String]]?
        /// A body that was not kept (a file, a very big one).
        let unsupported: Bool
        /// The origin of the page that made it (scheme://host:port): only a page of that origin may have it sent again, so a call
        /// made on one site is never sent, with its headers, from another.
        var pageOrigin = ""
    }
    @ObservationIgnored var rawCalls: [Int: RawCall] = [:]
    @ObservationIgnored var rawCallOrder: [Int] = []
    @ObservationIgnored var logged: [Logged] = []
    @ObservationIgnored var logSerial = 0
    /// `logSerial` when the agent's last action began: the calls the page made after it are what the action did.
    @ObservationIgnored var actionMark = 0
    /// The last picture the agent took of this tab (how it was asked for, and a fingerprint), for `if_changed`.
    @ObservationIgnored var agentLastPicture: (key: String, hash: Int)?
    /// A question from the page that is up now (alert, confirm, prompt).
    struct Question {
        let kind: String
        let message: String
        let alert: NSAlert
        let field: NSTextField?
    }
    @ObservationIgnored var dialog: Question?
    /// The agent switched JavaScript, images or styles off here (`render`): put
    /// back when it lets the tab go.
    @ObservationIgnored var agentRendered = false
    /// The frames from other sites in the page now (AgentPage.frames).
    @ObservationIgnored var frames: [WKFrameInfo] = []
    /// Files the person let the agent give the next file chooser, and until when.
    @ObservationIgnored var offered: (files: [URL], until: Date)?

    /// A new, empty tab. A private one shares the private tabs' cookie jar,
    /// which lives in memory and goes when the app quits (see Web.swift).
    /// Given the address it is about to open, its view is made for that
    /// address: an extension's page needs a view of that extension's kind.
    init(privately: Bool, opening address: URL? = nil) {
        isPrivate = privately
        url = address
        super.init()
    }

    /// A tab a page asked for, sharing that page's configuration.
    init(configuration: WKWebViewConfiguration) {
        isPrivate = !configuration.websiteDataStore.isPersistent
        self.configuration = configuration
        super.init()
        _ = makeWebView()
    }

    /// The agent is working in this tab and the person has turned the asking
    /// off: what a page asks (location, notifications, opening another app)
    /// is answered no, without a question.
    var agentUnasked: Bool {
        AgentAccess.bypass && AgentAccess.shared.holds(self)
    }

    /// What its page says is waiting, read off the front of its title as WhatsApp, Messenger, X and Discord put it there
    /// ("(3) WhatsApp", "(12+) …"): shown on a pinned tab, which shows no title (Search's UnreadBadge).
    var unread: String? {
        guard title.hasPrefix("("), let close = title.firstIndex(of: ")") else { return nil }
        let inside = title[title.index(after: title.startIndex)..<close]
        guard !inside.isEmpty, inside.count <= 5, inside.allSatisfy({ $0.isNumber || $0 == "+" }), inside.first?.isNumber == true,
              inside != "0" else { return nil }
        return String(inside)
    }

    /// What the sidebar and the top bar call it.
    var name: String {
        if !title.isEmpty { return title }
        if let url { return Address.pretty(url) }
        return isPrivate ? "Private Tab" : "New Tab"
    }

    // MARK: - the web view

    func makeWebView() -> WKWebView {
        if let webView { return webView }
        // An extension's page is shown only by a view made the way that
        // extension's own are; any other page, the usual configuration.
        let config = configuration
            ?? (isPrivate ? nil : url.flatMap { Extensions.shared.configuration(for: $0) })
            ?? Web.configuration(privately: isPrivate, store: store ?? (isPrivate ? nil : profile.dataStore))
        store = config.websiteDataStore
        let web = PageView(frame: .zero, configuration: config)
        web.hooks = PageHooks(web)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.allowsMagnification = true
        web.isInspectable = true
        webView = web
        Dusk.shared.arm(self, for: url)
        MediaDownload.shared.arm(self, for: url)
        YouTubeGuard.shared.arm(self, for: url)
        Viewport.apply(to: self, web)
        Develop.apply(to: self, web)
        // A new view: counted on its controller if watched, and let go of the last view's.
        if agentWatched || watchController != nil { AgentPage.applyWatch(to: self, web) }
        // Clear until the page first draws something, over the window's own
        // gray: a new page was a white flash before.
        Tab.drawsBackground(web, false)
        let observe = NSSelectorFromString("_setObservedRenderingProgressEvents:")
        if web.responds(to: observe), let method = class_getMethodImplementation(WKWebView.self, observe) {
            typealias SetEvents = @convention(c) (AnyObject, Selector, UInt) -> Void
            unsafeBitCast(method, to: SetEvents.self)(web, observe, Tab.firstVisuallyNonEmptyLayout)
        }
        watch(web)
        watchAudio(web)
        PageFullScreen.attach(web)
        if let savedState {
            armKeepsake(web)
            web.interactionState = savedState
            self.savedState = nil
            scrollBack = scrolled
        } else if isUnloaded, let url {
            // Restored without its history: the page it was on, at least.
            armKeepsake(web)
            web.load(URLRequest(url: url))
            scrollBack = scrolled
        }
        isUnloaded = false
        return web
    }

    /// Its back-forward list, to be written down (see Session.swift).
    var historyState: Data? {
        (webView?.interactionState ?? savedState) as? Data
    }

    /// Made from a saved session: unloaded, with what it takes to come back.
    func restore(url: URL?, title: String, state: Data?) {
        self.url = url
        self.title = title
        savedState = state
        isUnloaded = true
    }

    private func watch(_ web: WKWebView) {
        watching = [
            web.observe(\.title) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.title = web.title ?? ""
                    self.host?.retitled(self)
                    Tab.nameFullScreen(web)
                    Extensions.shared.changed(self, .title)
                    if !self.isPrivate, let url = web.url { self.profile.history.retitle(url, self.title) }
                }
            },
            web.observe(\.url) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    guard let self, let url = web.url else { return }
                    let sameSite = url.host() == self.url?.host()
                    if !sameSite { self.icon = nil }
                    self.url = url
                    // The page went to another address (a script's, say) under a reader: it no longer shows this page.
                    if let reading = self.readerState.view, !Reader.same(reading.article.url, url) { self.readerPageChanged() }
                    // Another site may be a muted one, or no longer.
                    if !sameSite { self.applyMute() }
                    if !self.isPrivate { Session.touch() }
                    Extensions.shared.changed(self, .URL)
                }
            },
            web.observe(\.fullscreenState) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    self?.fullscreenChanged = Date()
                    Tab.nameFullScreen(web)
                }
            },
            web.observe(\.isLoading) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isLoading = web.isLoading
                    if web.isLoading { self.loadBegun.wake() } else { self.loadEnded.wake() }
                    Extensions.shared.changed(self, .loading)
                }
            },
            web.observe(\.cameraCaptureState) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.captureChanged(web) }
            },
            web.observe(\.microphoneCaptureState) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.captureChanged(web) }
            },
            web.observe(\.estimatedProgress) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.progress = web.estimatedProgress }
            },
            web.observe(\.canGoBack) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.canGoBack = web.canGoBack }
            },
            web.observe(\.canGoForward) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.canGoForward = web.canGoForward }
            },
        ]
    }

    func load(_ url: URL) {
        self.url = url
        navigationIntents += 1
        Freeze.thaw(self)
        let web = makeWebView()
        if url.isFileURL {
            // A file may read only what sits beside it.
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            web.load(URLRequest(url: url))
        }
    }

    /// Lets the page go but keeps what it takes to bring it back: its history,
    /// its scroll position and its cookie jar.
    func unload() {
        Trail.note("tab.unload", ["frozen": isFrozen])
        if isFrozen {
            lostWhileFrozen()
            return
        }
        guard let web = webView, !isUnloaded else { return }
        savedState = web.interactionState
        configuration = nil
        discard()
        isUnloaded = true
    }

    /// The page's process ended while it was frozen (or a frozen view had to
    /// be dropped without waking it). WebKit can't resume a view without its
    /// process and keeps it suspended for good, and nearly everything done to
    /// it then throws, reload included: that crashed Backlight. The view is
    /// let go without calling throwing methods, keeping its history (reading
    /// `interactionState` and `_close` don't throw), and the tab comes back
    /// like an unloaded one when next shown.
    func lostWhileFrozen() {
        guard let web = webView else { return }
        Debug.log("tab", "\(name): frozen view unloaded")
        Trail.note("tab.lost_frozen", ["agent": agentWatched])
        // What a discarded tab lets go of (the memory ceiling and Sleep come here without going through `discard`).
        PiP.forget(web)
        Calls.ended(self)
        AgentRecorder.stop(self)
        InspectorWatch.end(self)
        paceEnd?.cancel()
        pacing = false
        Freeze.drop(web)
        AgentPage.watch(self, false)
        savedState = web.interactionState
        isFrozen = false
        duskStale = false
        watching = []
        stopWatchingAudio()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        let close = Selector(("_close"))
        if web.responds(to: close) { web.perform(close) }
        web.removeFromSuperview()
        webView = nil
        configuration = nil
        isUnloaded = true
    }

    /// Its sound stopped: the page muted, and each video and sound in it muted, paused and its source taken away.
    /// Said while the page is still in its window: once out of it, WebKit slows the page's process, and the page
    /// heard all this only 3.5 s later, the video playing on meanwhile (measured, Instagram; "the sound goes on for
    /// 3-4 seconds after the tab is closed", reported). A source taken away ends the player there and then, what it
    /// had queued with it; muted and paused only, a player may unmute and play its video again by itself.
    func silence() {
        guard !isFrozen, let web = webView, silenced !== web else { return }
        silenced = web
        let mute = Selector(("_setPageMuted:"))
        if web.responds(to: mute) {
            typealias SetMuted = @convention(c) (AnyObject, Selector, UInt) -> Void
            unsafeBitCast(web.method(for: mute), to: SetMuted.self)(web, mute, 1) // WKMediaMutedState audio
        }
        let quiet = """
        document.querySelectorAll('video,audio').forEach(m => {
          try { m.muted = true; m.volume = 0; m.pause(); m.removeAttribute('src'); m.srcObject = null; m.load(); } catch (e) {}
        })
        """
        web.evaluateJavaScript(quiet, in: nil, in: .defaultClient) { _ in }
        web.pauseAllMediaPlayback(completionHandler: nil)
    }
    /// The view it was said to: a tab unloaded and brought back has another.
    @ObservationIgnored private weak var silenced: WKWebView?

    /// Lets the page go: its process ends.
    func discard() {
        Trail.note("tab.discard", ["frozen": isFrozen, "unloaded": webView == nil, "agent": agentWatched])
        if let web = webView { PiP.forget(web) }
        Calls.ended(self)
        AgentRecorder.stop(self)
        InspectorWatch.end(self)
        paceEnd?.cancel()
        pacing = false
        if isFrozen {
            lostWhileFrozen()
            return
        }
        // Counted off the controller of scripts it may share with its opener (AgentPage.applyWatch).
        AgentPage.watch(self, false)
        watching = []
        stopWatchingAudio()
        // A frozen view throws on stopLoading (see Freeze).
        Freeze.thaw(self)
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        silence()
        if let web = webView {
            let selector = Selector(("_close"))
            if web.responds(to: selector) { web.perform(selector) }
        }
        webView?.removeFromSuperview()
        webView = nil
    }
}

// MARK: - navigation

extension Tab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        // Develop › Disable JavaScript: for every page this tab loads.
        if javaScriptOff { preferences.allowsContentJavaScript = false }
        PrivacySignals.apply(to: preferences)
        if action.shouldPerformDownload {
            decisionHandler(.download, preferences)
            return
        }
        guard let url = action.request.url else {
            decisionHandler(.allow, preferences)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        // The error page's "Visit Anyway…" for a certificate the Mac doesn't trust (Trust.offer).
        if scheme == Trust.visitScheme {
            decisionHandler(.cancel, preferences)
            if let shown = webView.url { Trust.offer(shown, in: self, web: webView) }
            return
        }
        // An extension's own pages: its inline menu in a page's frame, its
        // popup popped out into a tab. WebKit's extension engine decides what
        // a page may load from it; a private tab has no extensions.
        if scheme == Extensions.scheme {
            decisionHandler(webView.configuration.webExtensionController == nil ? .cancel : .allow, preferences)
            return
        }
        guard Web.inline.contains(scheme) else {
            decisionHandler(.cancel, preferences)
            handOff(url, action: action)
            return
        }
        // Shift-click peeks at the link over this page (Peek.swift).
        if action.navigationType == .linkActivated, ["http", "https"].contains(scheme),
           action.modifierFlags.contains(.shift), action.modifierFlags.intersection([.command, .option, .control]).isEmpty,
           let window = host as? BrowserWindow, !agentUnasked {
            decisionHandler(.cancel, preferences)
            window.peek(url, from: self)
            return
        }
        // The site's own Develop settings, in place before the request is made.
        if action.targetFrame?.isMainFrame ?? true, ["http", "https"].contains(scheme), let host = url.host() {
            SiteDevelop.shared.prepare(self, for: host)
        }
        // ⌘-click opens beside this tab and stays here; ⇧⌘-click goes with it (Settings › Tabs turns it the other way).
        if action.navigationType == .linkActivated, ["http", "https"].contains(scheme),
           action.modifierFlags.contains(.command) {
            decisionHandler(.cancel, preferences)
            let behind = UserDefaults.standard.object(forKey: "links.background") as? Bool ?? true
            host?.open(url, from: self, select: action.modifierFlags.contains(.shift) == behind)
            return
        }
        // A move within the page (an anchor) isn't a load.
        let here = webView.url?.absoluteString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
        let there = url.absoluteString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
        if action.targetFrame?.isMainFrame ?? true, !(url.fragment != nil && here == there) { navigationIntents += 1 }
        // The next document gets the dark pages' script and the download
        // button's, or none: decided
        // here because here is the last moment before it loads.
        if action.targetFrame?.isMainFrame ?? true, ["http", "https"].contains(scheme) {
            Dusk.shared.arm(self, for: url)
            MediaDownload.shared.arm(self, for: url)
            YouTubeGuard.shared.arm(self, for: url)
        }
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        // A main-frame answer with no address is not a file: WebKit sometimes hands one over while a page moves to a new
        // process (YouTube's service worker asleep, macOS 27.0.1), and taken for a download it saved the page as
        // www.youtube.com.html. Not loaded, and the address asked for once more; a second time for the same address,
        // only not loaded (after Search 66808d3).
        if response.isForMainFrame, response.response.url == nil {
            decisionHandler(.cancel)
            if !isFrozen, let address = webView.url, emptyAnswerRetried != address {
                emptyAnswerRetried = address
                Debug.log("tab", "\(name): an answer with no address; loading \(address.host() ?? "it") again")
                webView.load(URLRequest(url: address))
            }
            return
        }
        // A file on this Mac that reads as text: shown, not saved (PageSmalls.text).
        if response.isForMainFrame, !response.canShowMIMEType, let file = response.response.url, let data = PageSmalls.text(at: file) {
            decisionHandler(.cancel)
            if !isFrozen { webView.load(data, mimeType: "text/plain", characterEncodingName: "utf-8", baseURL: file) }
            return
        }
        let attachment = (response.response as? HTTPURLResponse)?
            .value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") ?? false
        decisionHandler(response.canShowMIMEType && !attachment ? .allow : .download)
    }

    /// A server asking who you are, or whether its certificate will do (Trust.swift).
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        Trust.answer(challenge, in: self, web: webView) { disposition, credential in completionHandler(disposition, credential) }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        Downloads.shared.adopt(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        Downloads.shared.adopt(download)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        // A new document has its own text again, and its own colours.
        isTranslated = false
        dusked = false
        duskNative = nil
        duskFrames = []
        applyMute()
        readerPageChanged()
        // Another page: the frames noted were the last one's.
        frames = []
        typedFrames = []
        commits += 1
        Garbage.commits += 1
        applySiteZoom(webView)
    }

    /// A site has the zoom it was given (see SiteZoom): put on when the tab
    /// goes to another site, not at every page of the same one.
    private func applySiteZoom(_ web: WKWebView) {
        guard !isFrozen else { return }
        let site = web.url?.host()
        guard site != zoomedFor else { return }
        zoomedFor = site
        let level = site.flatMap { SiteZoom.shared.level(for: $0) } ?? 1
        if let window = web.window?.windowController as? BrowserWindow { window.setUserZoom(level, on: web) } else { web.pageZoom = level }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // A frozen page still reports a load that finished as it froze; no
        // script may reach it until it is woken (see Freeze).
        // Where it was, the window's scroll and its boxes' and frames' (Keepsake.swift); put back from within the page,
        // again while it is still growing.
        if !isFrozen {
            finishKeepsake(webView)
            // Dark pages: once it has all come in, for a page that drew its look late.
            Dusk.shared.look(self)
            refreshAudio()
        }
        host?.painted(self)
        if (host as? BrowserWindow)?.shell.selected === self { probeReader() }
        // Not Backlight's own page saying it couldn't be opened.
        if let shown = errorShown, webView.url == shown { errorShown = nil; return }
        retrying = nil
        if !isPrivate, let url = webView.url { profile.history.record(url, title: webView.title ?? "") }
        PageWords.loaded(self, webView)
        Favicons.fetch(for: self)
    }

    /// An extension recording (Loom, a screen recorder): macOS shows only its own dot in the menu bar, which names no
    /// extension and has no Stop. Its page here says so in the window, for as long as it records, with a Stop that
    /// ends the camera and the microphone (after Search's RecordingIndicator). A site's own page is left to the
    /// speaker and camera marks every page has.
    func captureChanged(_ web: WKWebView) {
        Calls.changed(self, web)
        guard !isFrozen, let url = web.url, url.scheme == Extensions.scheme, let window = Windows.front else { return }
        let camera = web.cameraCaptureState == .active, microphone = web.microphoneCaptureState == .active
        let said = window.shell.toast?.text.hasPrefix("● ") == true
        guard camera || microphone else {
            if said { window.dismissToast() }
            return
        }
        let name = Extensions.shared.controller.extensionContext(for: url)?.webExtension.displayName ?? "An extension"
        let what = camera && microphone ? "your camera and microphone" : camera ? "your camera" : "your microphone"
        window.say("● \(name) is recording \(what)", actions: [
            Toast.Action(title: "Stop", symbol: "stop.fill", help: "Stop the recording", label: "Stop the recording") { [weak web] in
                web?.setCameraCaptureState(.none, completionHandler: nil)
                web?.setMicrophoneCaptureState(.none, completionHandler: nil)
            }
        ], lasting: true)
    }

    /// A video in full screen, shared from Meet, Zoom or Discord: WebKit lends the page to a full-screen window of its
    /// own with no title, and a screen-share picker lists windows by name, so it offered only the browser's window,
    /// which shows WebKit's placeholder. That window takes the page's title now, kept as it changes, and stays out of
    /// the Window menu (after Search, FullScreenTitle.swift). A browser window is never renamed.
    static func nameFullScreen(_ web: WKWebView) {
        guard web.fullscreenState == .inFullscreen, let window = web.window,
              !Windows.all.contains(where: { $0.window === window }) else { return }
        window.isExcludedFromWindowsMenu = true
        let title = web.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let wanted = title.isEmpty ? (web.url?.host() ?? "Backlight") : title
        if window.title != wanted { window.title = wanted }
    }

    /// WebKit's `_WKRenderingProgressEventFirstVisuallyNonEmptyLayout`.
    static let firstVisuallyNonEmptyLayout: UInt = 1 << 1

    /// WebKit's private `_setDrawsBackground:`.
    static func drawsBackground(_ web: WKWebView, _ draws: Bool) {
        let set = NSSelectorFromString("_setDrawsBackground:")
        guard web.responds(to: set), let method = class_getMethodImplementation(WKWebView.self, set) else { return }
        typealias SetBool = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method, to: SetBool.self)(web, set, draws)
    }

    /// The page has drawn something: from now on it draws its own background
    /// (white for a page that names none, as everywhere).
    @objc(_webView:renderingProgressDidChange:)
    func renderingProgressDidChange(_ webView: WKWebView, _ events: UInt) {
        guard events & Tab.firstVisuallyNonEmptyLayout != 0 else { return }
        Tab.drawsBackground(webView, true)
        // Dark pages: a page's first frame is what it looks like.
        Dusk.shared.look(self)
    }

    // A page that couldn't be reached left the tab blank, with nothing for
    // Reload to try again (a search on a shaky connection, typed into a new
    // tab). Now, as in Safari, the tab shows why at the address it was
    // going to, so Reload and the page's own button go there again.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let error = error as NSError
        let failing = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL
        Debug.log("tab", "\(name): couldn't open \(failing?.host() ?? "?"): \(error.domain) \(error.code) \(error.localizedDescription)")
        // Stopped on purpose: by the person, by a download or another app
        // taking the address, by a new address before this one came.
        let stopped = (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && [102, 204].contains(error.code))
        guard !stopped, var failing, ["http", "https"].contains(failing.scheme?.lowercased() ?? "") else { return }
        failing = NetRetry.asked(self, failing: failing)
        if NetRetry.instead(self, webView, failing: failing, error) { return }
        errorShown = failing
        webView.loadSimulatedRequest(URLRequest(url: failing), responseHTML: Tab.errorPage(for: failing, error))
        NetRetry.later(self, failing: failing, error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        let error = error as NSError
        guard !(error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled) else { return }
        Debug.log("tab", "\(name): stopped loading: \(error.domain) \(error.code) \(error.localizedDescription)")
    }

    private static func errorPage(for url: URL, _ error: NSError) -> String {
        let escape = { (text: String) in
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let host = escape(url.host() ?? url.absoluteString)
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark">
        <title>\(host)</title><style>
        body { font: 14px -apple-system, system-ui; display: grid; place-items: center; min-height: 90vh; margin: 0; color: CanvasText; background: Canvas; }
        main { max-width: 440px; padding: 24px; text-align: center; }
        h1 { font-size: 20px; font-weight: 600; margin: 0 0 8px; }
        p { color: GrayText; margin: 0 0 20px; line-height: 1.45; }
        button { font: inherit; padding: 6px 16px; border-radius: 8px; border: 0; background: AccentColor; color: AccentColorText; }
        </style></head><body><main>
        <h1>Can't open \(host)</h1>
        <p>\(escape(error.localizedDescription))</p>
        <button onclick="location.reload()">Try Again</button>
        \(Trust.isCertificate(error) ? "<p style=\"margin-top:20px\"><a href=\"\(Trust.visitScheme):\" style=\"color:GrayText\">Show the certificate and visit anyway…</a></p>" : "")
        </main></body></html>
        """
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Trail.noteCounted("page.process_ended", ["frozen_tab": isFrozen, "shown": isOnScreen, "for_memory": stoppedForMemory != nil])
        // Ended for its memory (MemoryCeiling): not loaded again into the same growth; it says why, with a Try Again.
        if let bytes = stoppedForMemory {
            stoppedForMemory = nil
            guard let address = webView.url ?? url else { return }
            errorShown = address
            let error = NSError(domain: "Backlight", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "This page used \(bytes >> 20) MB of memory, more than Backlight lets one page have, and was stopped."])
            webView.loadSimulatedRequest(URLRequest(url: address), responseHTML: Tab.errorPage(for: address, error))
            return
        }
        // macOS ends a frozen page's process when it holds too much memory
        // out of sight; that view can't be woken or reloaded any more.
        if isFrozen {
            lostWhileFrozen()
            return
        }
        // A page whose process keeps dying is not reloaded into another
        // crash: after the third in a minute it is left for a manual reload.
        let now = Date()
        crashes = crashes.filter { now.timeIntervalSince($0) < 60 } + [now]
        Debug.log("tab", "\(name): its web process ended (\(crashes.count) in the last minute)")
        guard crashes.count < 3 else {
            (host as? BrowserWindow)?.say("\(name) keeps crashing; reload it to try again")
            return
        }
        webView.reload()
    }

    /// An address for another app (mail, a call, a meeting link). Only a
    /// click, or the page itself, may ask, and the other app opens only once
    /// you say so, except a mail or phone link you just clicked.
    private func handOff(_ url: URL, action: WKNavigationAction) {
        // In a tab the agent works in with nothing asked: not opened, not asked.
        if agentUnasked { return Debug.log("tab", "\(name): not opening another app for \(url.scheme ?? "")") }
        let clicked = action.navigationType == .linkActivated
        guard clicked || action.targetFrame?.isMainFrame ?? true,
              let app = NSWorkspace.shared.urlForApplication(toOpen: url)
        else { return }
        let scheme = url.scheme?.lowercased() ?? ""
        // An email link in the webmail chosen in Settings › General, in a tab beside this one.
        if clicked, scheme == "mailto", let compose = Webmail.compose(url) {
            host?.open(compose, from: self, select: true)
            return
        }
        if clicked, ["mailto", "tel"].contains(scheme) {
            NSWorkspace.shared.open(url)
            return
        }
        let alert = NSAlert()
        let name = FileManager.default.displayName(atPath: app.path)
        alert.messageText = "Open \(name)?"
        alert.informativeText = "\(url.host() ?? "This page") wants to open \(name)."
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        guard let web = webView else { return }
        Dialogs.show(alert, over: web) { answer in
            if answer == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
        }
    }
}

/// The page's web view. Its class is the shell's (BLPageView), as the view outlives a core; what it does is here.
typealias PageView = BLPageView

extension BLPageView {
    /// A step of a glided notch, to the page.
    func glide(_ event: NSEvent) { scroll(by: event) }
}

/// A click that reaches the page while one of the panels over it (the sidebar, the top bar) is where it fell is written
/// down with the calls that brought it there (debug log). And the page is not told the pointer moves over a panel: it
/// learns that through its own tracking areas, which AppKit serves whatever stands in front of the page, so a link under
/// the sidebar showed its hover and its tooltip.
final class PageHooks: NSObject, BLPageHooks {
    /// The page has been told the pointer is over it, and not told it left.
    private var pointerOver = false
    private weak var view: BLPageView?

    init(_ view: BLPageView) {
        self.view = view
        super.init()
    }

    private func panel(_ view: BLPageView, _ event: NSEvent) -> String? {
        (view.window?.windowController as? BrowserWindow)?.panelOver(event)
    }

    private func trace(_ view: BLPageView, _ what: String, _ event: NSEvent) {
        guard Debug.enabled, let over = panel(view, event) else { return }
        let calls = Thread.callStackSymbols.dropFirst(2).prefix(14).map { line -> String in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            return parts.dropFirst(3).prefix(1).joined()
        }
        Debug.log("click", "the page got \(what) under the \(over): \(calls.joined(separator: " < "))")
    }

    /// The page told the pointer has left, at the place it is.
    private func leave(_ view: BLPageView, _ event: NSEvent) {
        guard pointerOver else { return }
        pointerOver = false
        if let exit = NSEvent.enterExitEvent(with: .mouseExited, location: event.locationInWindow, modifierFlags: event.modifierFlags,
                                             timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                             eventNumber: 0, trackingNumber: 0, userData: nil) {
            view.leave(by: exit)
        }
    }

    /// A mouse wheel's notches, glided (WheelGlide.swift).
    private lazy var glider = view.map { WheelGlide($0) }

    // Quiet about keys its page didn't use. WebKit sends such a key back, the same event, a second time, where nothing
    // takes it and macOS plays its "can't do that" sound: typing into editors that put the text in themselves (X's
    // reply box, anything built on Draft.js) beeped at every key, and so did a game's arrows (yab, QuietWebView.swift).
    // Safari keeps those quiet. Arrows, Home, End and the page keys are offered as key equivalents first, where WebKit
    // takes them for the page, so they are noted there too. ⌘ and ⌃ are left to beep when nothing has them.
    private var handed: [NSEvent] = []

    /// When Escape was last pressed in the page's full screen (Settings › General › Press Esc twice to leave full screen).
    private var lastEscape: TimeInterval?

    func page(_ view: BLPageView, event: NSEvent, kind: BLPageEvent, next: @escaping (NSEvent) -> Void) {
        switch kind {
        case .mouseMoved:
            if panel(view, event) != nil { return leave(view, event) }
            pointerOver = true
        case .mouseEntered:
            if panel(view, event) != nil { return }
            pointerOver = true
        case .mouseExited:
            pointerOver = false
        case .cursorUpdate:
            if panel(view, event) != nil { return }
        case .mouseDown:
            trace(view, "mouseDown", event)
        case .mouseUp:
            trace(view, "mouseUp", event)
        case .scrollWheel:
            if glider?.take(event) == true { return }
        case .keyDown:
            // WebKit leaves a page's full screen at the first Escape, before the page's own listeners, so a video went
            // at a touch of the key meant for something else. With the setting on, the first one is kept from it and a
            // second within a second and a half leaves (Search's FullScreenEscape).
            if event.keyCode == 53, view.fullscreenState == .inFullscreen, UserDefaults.standard.bool(forKey: "fullscreen.escapeTwice"),
               event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) {
                if let last = lastEscape, event.timestamp - last < 1.5 {
                    lastEscape = nil
                } else {
                    lastEscape = event.timestamp
                    return
                }
            }
            if let index = handed.firstIndex(where: { PageHooks.same($0, event) }) {
                handed.remove(at: index)
                return
            }
            hand(event)
        default:
            break
        }
        next(event)
    }

    func page(_ view: BLPageView, keyEquivalent event: NSEvent, next: @escaping (NSEvent) -> Bool) -> Bool {
        let taken = next(event)
        if taken, event.type == .keyDown, view.window?.firstResponder === view, event.modifierFlags.isDisjoint(with: [.command, .control]) {
            hand(event)
        }
        return taken
    }

    func pageLeaving(_ view: BLPageView) { glider?.stop() }

    private func hand(_ event: NSEvent) {
        handed.append(event)
        if handed.count > 16 { handed.removeFirst() }
    }

    /// The same key press: the event WebKit sends back is the one it was given, and no two presses share a timestamp.
    private static func same(_ one: NSEvent, _ other: NSEvent) -> Bool {
        one === other || (one.timestamp == other.timestamp && one.keyCode == other.keyCode && one.type == other.type)
    }
}

// MARK: - an update passing the tab on (Handover)

extension Tab {
    /// What the next core needs to have this tab as it is: values as they can be written down, and the page itself,
    /// which goes on running.
    func carried() -> NSMutableDictionary {
        let d = NSMutableDictionary()
        d["id"] = id.uuidString
        d["stand"] = stand
        d["private"] = isPrivate
        d["saved"] = try? JSONEncoder().encode(Session.snapshot(of: self))
        d["unloaded"] = isUnloaded
        d["web"] = webView
        d["configuration"] = configuration
        d["store"] = store
        d["icon"] = icon
        d["snapshot"] = snapshot
        d["sessionStorage"] = sessionBlob
        d["userAgent"] = userAgent
        d["stageSize"] = stageSize.map { NSValue(size: $0) }
        d["look"] = look?.rawValue
        d["frames"] = frames
        d["duskFrames"] = duskFrames
        d["locations"] = locationAnswers
        d["notifications"] = notificationAnswers
        d["number"] = agentNumber
        d["mute"] = muteSaid
        d["duskNative"] = duskNative
        d["language"] = language.map { ["documents": $0.documents, "name": $0.name ?? ""] }
        d["offeredSearch"] = offeredSearch
        d["seen"] = lastSeen
        d["flags"] = ["typed": hasTypedInput, "pinned": pinned, "frozen": isFrozen, "playing": isPlayingAudio, "translated": isTranslated,
                      "openedByPage": openedByPage, "agentOpened": agentOpened, "agentRendered": agentRendered, "youTubeAsSafari": youTubeAsSafari,
                      "js": javaScriptOff, "images": imagesOff, "styles": stylesOff, "origin": crossOriginOff, "files": localFilesOff,
                      "touch": touch, "picture": inPictureInPicture, "autoPicture": PiP.movedItself(self), "dusked": dusked]
        d["commits"] = commits
        d["waiting"] = waitingTurn != nil
        d["reader"] = readerState.view?.place
        if let dialog {
            var question: [String: Any] = ["kind": dialog.kind, "message": dialog.message, "alert": dialog.alert]
            question["field"] = dialog.field
            d["dialog"] = question
        }
        return d
    }

    /// The page let go of, not closed: nothing of this core's left on it or watching it.
    func release() {
        standing = nil
        guard let web = webView else { return }
        AgentPage.watch(self, false)
        watching = []
        stopWatchingAudio()
        paceEnd?.cancel()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        (web as? PageView)?.hooks = nil
        if let lean = Develop.ownRules { for list in lean { web.configuration.userContentController.remove(list) } }
        web.configuration.userContentController.removeOwn()
        webView = nil
    }

    convenience init(adopting d: NSDictionary, groups: inout [String: TabGroup]) {
        self.init(privately: d["private"] as? Bool ?? false)
        standing = ExtensionStand.adopt(d["stand"], for: self) as? any WKWebExtensionTab
        id = (d["id"] as? String).flatMap(UUID.init(uuidString:)) ?? id
        let flags = d["flags"] as? [String: Bool] ?? [:]
        if let data = d["saved"] as? Data, let saved = try? JSONDecoder().decode(Session.SavedTab.self, from: data) {
            if let saved = saved.group {
                let known = groups[saved.id] ?? TabGroup(id: UUID(uuidString: saved.id) ?? UUID(), name: saved.name, color: saved.color, collapsed: saved.collapsed)
                groups[saved.id] = known
                group = known
            }
            url = saved.url
            title = saved.title
            if let scroll = saved.scroll, scroll.count == 2 { scrolled = CGPoint(x: scroll[0], y: scroll[1]) }
            innerScroll = saved.inner
            iconPNG = saved.icon
            if d["web"] == nil { savedState = saved.state }
        }
        icon = d["icon"] as? NSImage
        iconPNG = icon == nil ? nil : iconPNG
        isUnloaded = d["unloaded"] as? Bool ?? false
        configuration = d["configuration"] as? WKWebViewConfiguration
        store = d["store"] as? WKWebsiteDataStore
        snapshot = d["snapshot"] as? Data
        sessionBlob = d["sessionStorage"] as? Data
        userAgent = d["userAgent"] as? String
        stageSize = (d["stageSize"] as? NSValue)?.sizeValue
        look = (d["look"] as? String).map(NSAppearance.Name.init(rawValue:))
        frames = d["frames"] as? [WKFrameInfo] ?? []
        duskFrames = d["duskFrames"] as? [WKFrameInfo] ?? []
        locationAnswers = d["locations"] as? [String: Bool] ?? [:]
        notificationAnswers = d["notifications"] as? [String: Bool] ?? [:]
        agentNumber = d["number"] as? Int
        muteSaid = d["mute"] as? Bool
        duskNative = d["duskNative"] as? Bool
        if let said = d["language"] as? [String: Any], let documents = said["documents"] as? Int {
            language = (documents, (said["name"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
        offeredSearch = d["offeredSearch"] as? URL
        lastSeen = d["seen"] as? Date ?? lastSeen
        commits = d["commits"] as? Int ?? 0
        hasTypedInput = flags["typed"] ?? false
        pinned = flags["pinned"] ?? false
        isFrozen = flags["frozen"] ?? false
        isTranslated = flags["translated"] ?? false
        openedByPage = flags["openedByPage"] ?? false
        agentOpened = flags["agentOpened"] ?? false
        agentRendered = flags["agentRendered"] ?? false
        youTubeAsSafari = flags["youTubeAsSafari"] ?? false
        javaScriptOff = flags["js"] ?? false
        imagesOff = flags["images"] ?? false
        stylesOff = flags["styles"] ?? false
        crossOriginOff = flags["origin"] ?? false
        localFilesOff = flags["files"] ?? false
        touch = flags["touch"] ?? false
        inPictureInPicture = flags["picture"] ?? false
        dusked = flags["dusked"] ?? false
        if let asked = d["dialog"] as? [String: Any], let kind = asked["kind"] as? String, let message = asked["message"] as? String,
           let alert = asked["alert"] as? NSAlert {
            dialog = Question(kind: kind, message: message, alert: alert, field: asked["field"] as? NSTextField)
            // It comes once: the alert is answered once.
            NotificationCenter.default.watch(forName: Dialogs.answeredElsewhere, object: alert, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.dialog = nil
                    self?.dialogEnded.wake()
                }
            }
        }
        if let web = d["web"] as? PageView {
            adopt(web, playing: flags["playing"] ?? false)
        } else if url != nil {
            // Never loaded yet (opened behind, waiting its turn): it loads in its turn, or when it is shown.
            isUnloaded = true
            if d["waiting"] as? Bool == true { LoadTurns.ask(self) { [weak self] in if let self, let url = self.url, self.webView == nil { _ = self.makeWebView(); self.webView?.load(URLRequest(url: url)) } } }
        }
    }

    /// The page as it runs, this core's from now on: its scripts and handlers put on, its changes watched.
    private func adopt(_ web: PageView, playing: Bool) {
        let configuration = web.configuration
        if !configuration.userContentController.hasOwn { Web.furnish(configuration) }
        web.hooks = PageHooks(web)
        web.navigationDelegate = self
        web.uiDelegate = self
        webView = web
        Dusk.shared.arm(self, for: url)
        MediaDownload.shared.arm(self, for: url)
        YouTubeGuard.shared.arm(self, for: url)
        Viewport.apply(to: self, web)
        let zoomed = zoomedFor
        Develop.apply(to: self, web)
        zoomedFor = web.url?.host() ?? zoomed
        watch(web)
        watchAudio(web)
        PageFullScreen.attach(web)
        // The watch tells of changes only; what stands now is read.
        title = web.title ?? title
        url = web.url ?? url
        isLoading = web.isLoading
        progress = web.estimatedProgress
        canGoBack = web.canGoBack
        canGoForward = web.canGoForward
        camera = web.cameraCaptureState
        microphone = web.microphoneCaptureState
        if camera != .none || microphone != .none { captureChanged(web) }
        isPlayingAudio = playing
        if !isFrozen { refreshAudio() }
    }
}
