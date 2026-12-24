import AppKit
import Observation
import WebKit

// The agent, in this browser.
//
// Anthropic's own extension, Claude in Chrome, drives pages through Chrome's
// debugger, which WebKit's extensions don't have. So Backlight offers the
// same things itself, as tools Claude Code and the Claude app can call (the
// Model Context Protocol): the tabs, a page's text and what is on it, a
// picture of it, clicks and typing, and a few things an extension can't
// have, such as the history and a page's own dialogs.
//
// How it reaches the browser: the agent starts Backlight's own program with
// `--mcp` (AgentBridge), which speaks the protocol on its standard input
// and output and passes each call, a line of JSON, over a socket in
// Backlight's folder to the running app (AgentListener, here), where it is
// carried out (AgentTools).
//
// What keeps it yours (AgentAccess):
// - Off unless turned on in Settings › Agents.
// - A private tab is never listed, read or touched.
// - Each site is asked about, once to read it and once to click and type
//   there; an answer can be kept, and is then in Settings.
// - What is in a password or card field is never given, and nothing is
//   typed into one.
// - A tab the agent works in is marked in the sidebar, and framed while it is
//   the one shown, with a button that stops everything.
// - The socket is the user's alone (its mode, and the caller's user id).
//
// Settings › Agents can turn the asking off ("Bypass permissions"), for work
// you are watching: every site is then open to it and files go unasked,
// except the sites you said no to; the rest above stays as it is.

/// What the agent may do beyond reading and clicking on the sites it is let
/// into: each its own switch in Settings › Agents, each off until turned on,
/// and all of them on while "Bypass permissions" is.
enum AgentPower: String, CaseIterable, Identifiable {
    case tabs, history, clipboard, extensions, developer, bodies, storage, features

    var id: String { rawValue }

    /// The UserDefaults key (the first two are older than this list).
    var key: String {
        switch self {
        case .history: AgentAccess.historyKey
        case .developer: AgentAccess.developerKey
        default: "agent.\(rawValue)"
        }
    }

    /// The power it is part of: it is on only while that one is.
    var parent: AgentPower? { self == .bodies || self == .storage || self == .features ? .developer : nil }

    var isOn: Bool { AgentAccess.bypass || (UserDefaults.standard.bool(forKey: key) && (parent?.isOn ?? true)) }

    var title: String {
        switch self {
        case .tabs: "Arrange my tabs"
        case .history: "History, bookmarks and downloads"
        case .clipboard: "The clipboard"
        case .extensions: "Extensions"
        case .developer: "Developer tools"
        case .bodies: "Request and response bodies"
        case .storage: "Cookies and site storage"
        case .features: "WebKit features"
        }
    }

    var detail: String {
        switch self {
        case .tabs: "Pin and unpin tabs, make a copy of one, put one to sleep, move one to another place or a new window. Nothing on a page is read for this."
        case .history: "Search the pages you have visited and your bookmarks, and see what was downloaded this session. To find a page you were on, or a file you saved."
        case .clipboard: "Read what you last copied, and put text on it. What you copied may be a password from a password manager, so it is off until you say."
        case .extensions: "List the extensions installed in Backlight, see the problems WebKit reports for them (and, with Developer tools on, what their background pages write to the console), and reload one that has got stuck. It can't add, remove or change them."
        case .developer: "A page's console and network requests, scripts of the agent's own in a page, a look at an element's styles, load timings, blocking some requests, a network speed limit, delay or offline mode, a tab with JavaScript, images or styles switched off, a page's source as the site sent it, and the page's own requests repeated, with the asking for one that changes something (the api tool). A script reaches everything on the page, password fields too. The tabs the agent works in are watched, each from when it starts working in it."
        case .bodies: "With the network requests, what was sent and what came back, for the page's own fetch and XHR calls. Passwords, tokens, keys and cookies in them are replaced by [hidden]. Pages opened from now on."
        case .storage: "List a site's cookies, local and session storage and databases, and clear them (you are asked first). A cookie's value is shown only when the agent asks for values, never an HttpOnly one's, and tokens and passwords stay hidden."
        case .features: "List WebKit's experimental and debugging features and switch them, to try a page with one on or off. A change lasts only while the agent is connected, and what touches privacy or security (tracking prevention, cookies, sandboxing, camera and microphone) stays yours, in the Develop and Debug menus."
        }
    }

    var tools: [String] {
        switch self {
        case .tabs: ["arrange"]
        case .history: ["history", "bookmarks", "downloads"]
        case .clipboard: ["clipboard"]
        case .extensions: ["extensions"]
        case .developer: ["console", "network", "evaluate", "inspect", "performance", "block", "throttle", "render", "source", "api"]
        case .bodies: ["network"]
        case .storage: ["storage"]
        case .features: ["features"]
        }
    }
}

/// What the person may say about a site, as Settings shows it.
enum AgentSitePolicy: String, CaseIterable, Identifiable {
    case ask, readAsk, readOnly, readAct, never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: "Ask each time"
        case .readAsk: "Read; ask before clicking"
        case .readOnly: "Read only"
        case .readAct: "Read, click and type"
        case .never: "Never"
        }
    }
}

/// One thing the agent did, for the list in Settings.
struct AgentActivity: Identifiable {
    let id = UUID()
    let date: Date
    let client: String
    let tool: String
    let site: String?
    let failed: Bool
    /// How long the call took, in milliseconds.
    var took = 0
    /// What the agent said the call was for, when it said (the `summary` argument).
    var summary: String?
}

/// Who may, and what is going on.
@Observable
final class AgentAccess {
    static let shared = AgentAccess()

    static let enabledKey = "agent.enabled"
    static let historyKey = "agent.history"
    static let developerKey = "agent.developer"
    static let bypassKey = "agent.bypass"

    static var enabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }
    /// The history, the bookmarks and the downloads may be searched.
    static var history: Bool { AgentPower.history.isOn }
    /// The console, the network and scripts of the agent's own in a page.
    static var developer: Bool { AgentPower.developer.isOn }
    /// What the network log keeps of a request: bodies too.
    static var bodies: Bool { AgentPower.bodies.isOn }
    /// Nothing is asked: every site but those refused for good is open.
    static var bypass: Bool { UserDefaults.standard.bool(forKey: bypassKey) }

    /// Where the pages the agent opens go: left to the agent, task by task (the default: the profile shown, with the
    /// person's sign-ins, unless it asks for a profile of its own with none), or always one or the other (Settings › Agents).
    /// Either way the person can ask for a tab of their own to be looked at.
    static let profileKey = "agent.profile"
    static let ownProfileName = "Agent"
    /// "choose" (the default): the agent says, per task, with `open`'s `profile`; left out, the profile shown.
    /// "shown": always the profile shown. "own": always its own.
    static var profileMode: String { UserDefaults.standard.string(forKey: profileKey) ?? "choose" }
    static var ownProfile: Bool { profileMode == "own" }

    /// The line around a tab an agent works in: the system's own accent, so
    /// it looks like the Mac, not like any agent.
    static var color: NSColor { .controlAccentColor }

    /// What an earlier version kept under "claude." is kept under "agent.":
    /// copied once, the old left where it is.
    static func migrateSettings() {
        let defaults = UserDefaults.standard
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix("claude.") {
            let renamed = "agent." + key.dropFirst("claude.".count)
            if defaults.object(forKey: renamed) == nil { defaults.set(value, forKey: renamed) }
        }
        if defaults.string(forKey: "settings.tab") == "claude" { defaults.set("agent", forKey: "settings.tab") }
        // The socket an earlier version listened on.
        unlink(Store.folder.appendingPathComponent("claude.sock").path)
    }

    /// The socket, in Backlight's own folder, so a test copy has its own.
    static var socket: String { Store.folder.appendingPathComponent("agent.sock").path }

    enum Kind: String { case read, act }

    /// Site to what was answered for good: "read" and "act", each allowed or not.
    private(set) var sites: [String: [String: Bool]] = UserDefaults.standard.dictionary(forKey: "agent.sites") as? [String: [String: Bool]] ?? [:]
    /// Answers given without "Remember", until the agent goes or is stopped.
    @ObservationIgnored private var once: [String: [String: Bool]] = [:]
    /// The tabs the agent works in.
    private(set) var held: Set<UUID> = []
    /// What the person is shown of the agent in a tab: at work, or (for a moment, once it has been
    /// quiet) finished. Not the same as being held: a tab is held, so that it isn't put to sleep
    /// under the agent, for longer than it is shown.
    enum Presence { case working, finished }
    private(set) var presence: [UUID: Presence] = [:]
    /// Calls on a tab that have begun and not ended: it is not finished while one is.
    @ObservationIgnored private var calls: [UUID: Int] = [:]
    /// The tab's three moments to come, each one timer set when the last call ended (and none polling):
    /// shown finished, no longer shown, let go.
    @ObservationIgnored private var due: [UUID: [DispatchWorkItem]] = [:]
    /// Quiet for this long after a call, the agent looks to be done (a model thinks for seconds between calls).
    static let quietFor: TimeInterval = 10
    /// How long "finished" stays up.
    static let finishedShown: TimeInterval = 3
    /// A tab no call has touched for this long is let go (it may then sleep as any other).
    static let letGoAfter: TimeInterval = 120
    /// Who is connected, by the name each gave.
    private(set) var clients: [String] = []
    /// Stopped from the page's frame: nothing more until the person says so.
    private(set) var stopped = false
    @ObservationIgnored private var askedToResume = Date.distantPast
    @ObservationIgnored private var asking: [String: Task<Bool, Never>] = [:]
    @ObservationIgnored private var listener: AgentListener?

    /// What every `file:` address is, to the asking: one site, so that the
    /// person says once whether the agent may open files on this Mac.
    static let filesSite = "files on this Mac"

    static func site(_ url: URL?) -> String? {
        if let url, url.isFileURL { return filesSite }
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host()?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // MARK: - on and off

    /// At launch, and when the switch in Settings changes.
    func start() {
        guard AgentAccess.enabled else { return stop(listening: true) }
        guard listener == nil else { return }
        try? FileManager.default.createDirectory(at: Store.folder, withIntermediateDirectories: true)
        listener = AgentListener(path: AgentAccess.socket) { data, connection in
            DispatchQueue.main.async { MainActor.assumeIsolated { AgentAccess.shared.received(data, from: connection) } }
        } closed: { connection in
            DispatchQueue.main.async { MainActor.assumeIsolated { AgentAccess.shared.gone(connection) } }
        }
        if listener == nil { Debug.log("agent", "couldn't listen at \(AgentAccess.socket)") }
    }

    private func stop(listening: Bool, announce: Bool = false) {
        // WebKit's features the agent switched go back, whenever it is let go.
        Features.clearTransient()
        if listening {
            listener?.close()
            listener = nil
            connections = [:]
            clients = []
        }
        once = [:]
        for id in held { release(id, announce: announce) }
    }

    /// The button on the page's frame: everything let go, and nothing more
    /// done until the person lets it carry on.
    func stopNow() {
        stopped = true
        askedToResume = Date()
        stop(listening: false)
        Windows.front?.say("Agent stopped")
        Debug.log("agent", "stopped by the person")
    }

    func resume() { stopped = false }

    // MARK: - an update (Handover)

    /// A call is under way somewhere, its answer not yet written back.
    var working: Bool { underway > 0 || calls.values.contains { $0 > 0 } }
    @ObservationIgnored private var underway = 0
    /// Calls kept back while an update waits for those under way to end.
    @ObservationIgnored private var kept: [(Data, AgentConnection)]?

    /// No new call is begun while `on`; off again (something else came up to wait for), those kept are run.
    func hold(_ on: Bool) {
        if on {
            if kept == nil { kept = [] }
        } else if let waiting = kept {
            kept = nil
            for (data, connection) in waiting { received(data, from: connection) }
        }
    }

    /// What the person said stands. The listening goes on until the next core listens in its place, and only then is
    /// what is connected let go of: it connects there, and asks again what was kept here unrun.
    func carried() -> NSDictionary {
        let old = listener
        listener = nil
        stop(listening: true)
        // Whatever comes from here on is kept too, and told unrun once the next core listens.
        if kept == nil { kept = [] }
        let close: @convention(block) () -> Void = {
            MainActor.assumeIsolated { self.sayUnrun() }
            old?.close(leavingPath: true)
        }
        return ["stopped": stopped, "close": unsafeBitCast(close, to: AnyObject.self)]
    }

    /// The calls kept and never begun: their agents are told so, and send them again to the next core. Without that word an
    /// agent's bridge can't tell a call that was lost from one that was done, and sends again only what looks.
    private func sayUnrun() {
        for (data, connection) in kept ?? [] {
            guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], message["resends"] as? Bool == true,
                  let id = message["id"], let line = try? JSONSerialization.data(withJSONObject: ["id": id, "unrun": true]) else { continue }
            connection.send(line)
        }
        kept = []
    }

    func takeOver(_ d: NSDictionary) {
        stopped = d["stopped"] as? Bool ?? false
        start()
        if let close = d["close"] { unsafeBitCast(close as AnyObject, to: (@convention(block) () -> Void).self)() }
    }

    // MARK: - connections

    @ObservationIgnored private var connections: [ObjectIdentifier: String] = [:]
    /// The calls under way for each connection, by the number it gave them.
    @ObservationIgnored private var callers: [ObjectIdentifier: [Int: AgentCaller]] = [:]

    private func received(_ data: Data, from connection: AgentConnection) {
        guard let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let key = ObjectIdentifier(connection)
        let client = message["client"] as? String ?? connections[key] ?? "An agent"
        if connections[key] != client {
            connections[key] = client
            clients = connections.values.sorted()
            Debug.log("agent", "\(client) connected")
            Trail.note("agent.connect", ["clients": connections.count])
        }
        // The agent doesn't want it any more: what of it isn't done is not done.
        if let back = message["cancel"] as? Int {
            callers[key]?[back]?.leave()
            kept?.removeAll { data, from in
                from === connection && ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["id"] as? Int == back
            }
            return
        }
        guard let id = message["id"], let tool = message["tool"] as? String else { return }
        if kept != nil {
            kept?.append((data, connection))
            return
        }
        let arguments = message["args"] as? [String: Any] ?? [:]
        underway += 1
        let caller = AgentCaller(session: client == "Backlight --call" ? client : message["session"] as? String ?? client)
        let number = id as? Int
        if let number { callers[key, default: [:]][number] = caller }
        Task {
            // Turned off while it was connected: nothing more.
            let reply = AgentAccess.enabled ? await AgentCaller.$now.withValue(caller) { await AgentTools.run(tool, arguments, for: client) }
                : .failure("The agent was turned off in Backlight's Settings › Agents. Tell the person; don't try another way.")
            if let number { callers[key]?[number] = nil }
            // Written down and sent on another thread: a picture is hundreds of kilobytes of text,
            // and the main thread is the person's.
            let answer = AgentAnswer(value: ["id": id, "content": reply.parts, "error": reply.failed, "missed": reply.missed])
            DispatchQueue.global(qos: .utility).async {
                if let data = try? JSONSerialization.data(withJSONObject: answer.value) { connection.send(data) }
                DispatchQueue.main.async { MainActor.assumeIsolated { AgentAccess.shared.underway -= 1 } }
            }
        }
    }

    private func gone(_ connection: AgentConnection) {
        callers.removeValue(forKey: ObjectIdentifier(connection))?.values.forEach { $0.leave() }
        guard let client = connections.removeValue(forKey: ObjectIdentifier(connection)) else { return }
        clients = connections.values.sorted()
        Debug.log("agent", "\(client) disconnected")
        Trail.note("agent.disconnect", ["clients": connections.count])
        if connections.isEmpty {
            // No network limit stays on a tab once the agent that put it there is gone.
            InspectorWatch.liftAll()
            if client == "Backlight --call" {
                // A shell's `--call` ends with each call, and the next one comes in a moment: its tabs are not let go (and their
                // console and network not unwatched, which lost what a page logged between two calls) until they have been quiet
                // for as long as any agent's are (`letGoAfter`).
                Features.clearTransient()
                once = [:]
            } else {
                stop(listening: false, announce: true)
            }
        }
    }

    // MARK: - the tabs it works in

    func holds(_ tab: Tab) -> Bool { held.contains(tab.id) }

    /// A tab opened for one job and closed after it: no longer held.
    func forget(_ tab: Tab) {
        AgentPage.watch(tab, false)
        InspectorWatch.lift(tab)
        held.remove(tab.id)
        cancelDue(tab.id)
        calls[tab.id] = nil
        showing(nil, tab.id)
    }

    /// The tab's page kept going, in its window, for the agent to work in; and shown so.
    /// How many of the agents' pages are kept awake at once: a quarter of the Mac's memory in GB, between 6 and 16.
    /// Every `open` is a tab of its own, held awake off screen until it has been quiet for two minutes, and an agent
    /// opening one page after another (three subagents, say) left dozens awake: in yab 138 tabs and 13.8 GB in four
    /// minutes. Past the count, the one untouched longest that no call is working in is let go to rest as any tab
    /// does; it comes back where it was the next time a call reaches it (yab's AgentPagesAwake).
    static let awakeAtMost = min(16, max(6, Int(ProcessInfo.processInfo.physicalMemory >> 30) / 4))
    @ObservationIgnored private var touched: [UUID: Date] = [:]

    func hold(_ tab: Tab) {
        tab.lastSeen = Date()
        touched[tab.id] = Date()
        (tab.host as? BrowserWindow)?.keepRunning(tab)
        let first = held.insert(tab.id).inserted
        if first, held.count > AgentAccess.awakeAtMost,
           let oldest = held.filter({ $0 != tab.id && (calls[$0] ?? 0) == 0 }).min(by: { (touched[$0] ?? .distantPast) < (touched[$1] ?? .distantPast) }) {
            Debug.log("agent", "more than \(AgentAccess.awakeAtMost) of the agent's pages awake: the one untouched longest goes to rest")
            release(oldest)
        }
        if first { AgentPage.watch(tab, true) }
        showing(.working, tab.id)
        if first { Windows.all.forEach { $0.agentChanged() } }
        // Between calls the clock runs; while one is on it doesn't.
        if (calls[tab.id] ?? 0) == 0 { setClock(tab.id) }
    }

    /// A call on the tab begins: it is not finished meanwhile.
    func began(_ tab: Tab) {
        calls[tab.id, default: 0] += 1
        cancelDue(tab.id)
    }

    /// The call is over: from now on the tab is quiet, and goes from working to finished to let go.
    func ended(_ tab: Tab) {
        calls[tab.id] = max(0, (calls[tab.id] ?? 1) - 1)
        if held.contains(tab.id), (calls[tab.id] ?? 0) == 0 { setClock(tab.id) }
    }

    private func showing(_ state: Presence?, _ id: UUID) {
        guard presence[id] != state else { return }
        presence[id] = state
        Windows.all.forEach { $0.agentChanged() }
    }

    private func cancelDue(_ id: UUID) {
        due.removeValue(forKey: id)?.forEach { $0.cancel() }
    }

    private func setClock(_ id: UUID) {
        cancelDue(id)
        func later(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) -> DispatchWorkItem {
            let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
            return item
        }
        due[id] = [
            later(AgentAccess.quietFor) { [weak self] in self?.showing(.finished, id) },
            later(AgentAccess.quietFor + AgentAccess.finishedShown) { [weak self] in self?.showing(nil, id) },
            later(AgentAccess.letGoAfter) { [weak self] in self?.release(id) },
        ]
    }

    /// `announce`: the agent has gone of itself (its program ended): "finished" is shown for a moment
    /// first. Stopped by the person, or switched off, it is gone at once.
    private func release(_ id: UUID, announce: Bool = false) {
        held.remove(id)
        touched[id] = nil
        cancelDue(id)
        calls[id] = nil
        if announce, presence[id] == .working {
            showing(.finished, id)
            let item = DispatchWorkItem { MainActor.assumeIsolated { [weak self] in self?.showing(nil, id) } }
            due[id] = [item]
            DispatchQueue.main.asyncAfter(deadline: .now() + AgentAccess.finishedShown, execute: item)
        } else {
            presence[id] = nil
        }
        for window in Windows.all {
            if let tab = window.shell.allTabs.first(where: { $0.id == id }) {
                AgentPage.watch(tab, false)
                AgentRecorder.stop(tab)
                // Whatever it switched off to look at the page is back on.
                if tab.agentRendered { tab.agentRendered = false; Develop.restoreRendering(tab) }
                window.letRest(tab)
            }
            window.agentChanged()
        }
    }


    // MARK: - asking

    struct Refusal: Error { let message: String }

    /// Whether the agent may, in this tab as it is now: throws what to tell it
    /// when it may not.
    func permit(_ kind: Kind, in tab: Tab, for client: String) async throws {
        guard !tab.isPrivate else { throw Refusal(message: "That is a private tab, which Backlight keeps from the agent.") }
        guard let site = AgentAccess.site(tab.url) else {
            throw Refusal(message: "Backlight lets the agent into web pages (http and https) and files on this Mac (file) only; this tab shows \(tab.url?.scheme ?? "nothing").")
        }
        // A site is allowed per profile (another profile may be signed in as someone else); "Never" on the site holds for all of them.
        try await permit(kind, site: AgentAccess.site(site, in: tab.profile), for: client, over: (tab.host as? BrowserWindow)?.window)
    }

    /// How a site is known to the agent's permissions in a profile: by its name in the main one, with the profile's after it elsewhere.
    static func site(_ site: String, in profile: Profile) -> String { profile.isMain ? site : "\(site) (\(profile.name))" }

    /// The site without the profile it was asked about in.
    static func baseSite(_ key: String) -> String {
        guard key.hasSuffix(")"), let open = key.range(of: " (", options: .backwards) else { return key }
        return String(key[..<open.lowerBound])
    }

    func permit(_ kind: Kind, site: String, for client: String, over window: NSWindow?) async throws {
        try await carryOn(over: window)
        let plain = AgentAccess.baseSite(site)
        if plain != site, answer(kind, plain) == false { throw Refusal(message: denied(kind, plain)) }
        switch answer(kind, site) {
        case true?: return
        case false?: throw Refusal(message: denied(kind, site))
        case nil: if AgentAccess.bypass { return }
        }
        let key = "\(kind.rawValue) \(site)"
        // Asked for whoever waits for it, not for this call alone: others may be waiting for the same answer.
        let task = asking[key] ?? AgentCaller.$now.withValue(nil) { Task { await self.ask(kind, site: site, for: client, over: window) } }
        asking[key] = task
        let allowed = await task.value
        asking[key] = nil
        if AgentCaller.isGone { throw Refusal(message: AgentCaller.farewell) }
        if !allowed { throw Refusal(message: denied(kind, site)) }
    }

    /// Whether the agent may read this tab as it is now, by what the person has said already: nothing is asked.
    func mayRead(_ tab: Tab) -> Bool {
        guard !tab.isPrivate, let plain = AgentAccess.site(tab.url) else { return false }
        if answer(.read, plain) == false { return false }
        return answer(.read, AgentAccess.site(plain, in: tab.profile)) ?? AgentAccess.bypass
    }

    private func denied(_ kind: Kind, _ site: String) -> String {
        "The person hasn't allowed the agent to \(kind == .read ? "read" : "click and type on") \(site) in Backlight. Don't try another way in; tell them, and carry on only if they change it (Settings › Agents)."
    }

    /// What is already known: allowed to act is allowed to read, and not
    /// allowed to read is not allowed to act.
    private func answer(_ kind: Kind, _ site: String) -> Bool? {
        let known = { (kind: Kind) in self.once[site]?[kind.rawValue] ?? self.sites[site]?[kind.rawValue] }
        switch kind {
        case .read: return known(.act) == true ? true : known(.read)
        case .act: return known(.read) == false ? false : known(.act)
        }
    }

    private func ask(_ kind: Kind, site: String, for client: String, over window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        switch kind {
        case .read where site == AgentAccess.filesSite:
            alert.messageText = "Let an agent open files on this Mac?"
            alert.informativeText = "\(client) is asking. It would open any file on this Mac that it names (a page, a text file, a PDF, a picture) in a tab and see it as you do. Whatever it opens is shown to the agent."
        case .act where site == AgentAccess.filesSite:
            alert.messageText = "Let an agent click and type in files on this Mac?"
            alert.informativeText = "\(client) is asking. It would click, type and fill in forms in pages that are files on this Mac, and read them."
        case .read:
            alert.messageText = "Let an agent read \(site)?"
            alert.informativeText = "\(client) is asking. It would see this site's pages as you do, signed in as you: their text, what is on them and how they look."
        case .act:
            alert.messageText = "Let an agent click and type on \(site)?"
            alert.informativeText = "\(client) is asking. It would click, type, scroll and fill in forms there as you, and read the pages. It can't see or fill password and card fields."
        }
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Remember for this site"
        // Ticked unless you untick it: an answer not kept was asked again
        // at every new chat.
        alert.suppressionButton?.state = .on
        Debug.log("agent", "\(site): asking you whether \(client) may \(kind.rawValue)")
        let response = await AgentAccess.show(alert, over: window)
        // Not answered in time: not allowed now, asked again next time.
        guard let response else { return false }
        let allowed = response == .alertFirstButtonReturn
        Debug.log("agent", "\(site): you said \(allowed ? "allow" : "don't allow") (\(kind.rawValue))")
        if alert.suppressionButton?.state == .on {
            set(site, kind, allowed)
        } else {
            once[site, default: [:]][kind.rawValue] = allowed
        }
        return allowed
    }

    /// Stopped: asked once whether it may carry on, then not again for a minute.
    func carryOn(over window: NSWindow?) async throws {
        guard stopped else { return }
        let refusal = Refusal(message: "The person stopped the agent in Backlight. Don't retry; tell them, and wait until they ask you to go on.")
        guard Date().timeIntervalSince(askedToResume) > 5 else { throw refusal }
        askedToResume = Date().addingTimeInterval(55)
        let alert = NSAlert()
        alert.messageText = "Let an agent carry on?"
        alert.informativeText = "You stopped it; it is asking to use this browser again."
        alert.addButton(withTitle: "Carry On")
        alert.addButton(withTitle: "Keep It Stopped")
        guard await AgentAccess.show(alert, over: window) == .alertFirstButtonReturn else { throw refusal }
        stopped = false
    }

    /// A question as a sheet on the window, the Dock icon bouncing if
    /// Backlight isn't in front; nil when a minute and a half passes
    /// unanswered.
    static func show(_ alert: NSAlert, over window: NSWindow?) async -> NSApplication.ModalResponse? {
        guard let window = window ?? Windows.front?.window else { return nil }
        let caller = AgentCaller.now
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        return await withCheckedContinuation { continuation in
            var answered = false
            alert.beginSheetModal(for: window) { response in
                guard !answered else { return }
                answered = true
                // Said yes to an agent that has left since: to nobody.
                continuation.resume(returning: response == .abort || caller?.gone == true ? nil : response)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
                guard !answered else { return }
                // Answered here, not only through the sheet's end: a sheet waiting behind another (or one whose window went)
                // never ends by itself, and this call would wait for ever with the tab held.
                answered = true
                continuation.resume(returning: nil)
                window.endSheet(alert.window, returnCode: .abort)
            }
        }
    }

    // MARK: - what was answered for good (Settings › Agents)

    func set(_ site: String, _ kind: Kind, _ allowed: Bool?) {
        var answers = sites[site] ?? [:]
        answers[kind.rawValue] = allowed
        sites[site] = answers.isEmpty ? nil : answers
        once[site]?[kind.rawValue] = nil
        UserDefaults.standard.set(sites, forKey: "agent.sites")
    }

    func forget(_ site: String) {
        sites[site] = nil
        once[site] = nil
        UserDefaults.standard.set(sites, forKey: "agent.sites")
    }

    func policy(for site: String) -> AgentSitePolicy {
        let answers = sites[site] ?? [:]
        if answers["read"] == false { return .never }
        if answers["act"] == true { return .readAct }
        if answers["act"] == false { return .readOnly }
        return answers["read"] == true ? .readAsk : .ask
    }

    func setPolicy(_ policy: AgentSitePolicy, for site: String) {
        once[site] = nil
        switch policy {
        case .ask: sites[site] = nil
        case .readAsk: sites[site] = ["read": true]
        case .readOnly: sites[site] = ["read": true, "act": false]
        case .readAct: sites[site] = ["read": true, "act": true]
        case .never: sites[site] = ["read": false]
        }
        UserDefaults.standard.set(sites, forKey: "agent.sites")
    }

    // MARK: - what it did

    /// The last of what the agent did, newest first, for Settings. Kept in
    /// memory only, and gone when Backlight quits.
    private(set) var activity: [AgentActivity] = []

    func note(_ tool: String, site: String?, client: String, failed: Bool, took: Int = 0, summary: String? = nil) {
        activity.insert(AgentActivity(date: Date(), client: client, tool: tool, site: site, failed: failed, took: took, summary: (summary?.isEmpty ?? true) ? nil : String(summary!.prefix(120))), at: 0)
        if activity.count > 100 { activity.removeLast(activity.count - 100) }
    }

    func clearActivity() { activity = [] }

    // MARK: - the powers

    /// Throws what to tell the agent when the person hasn't turned this on.
    static func need(_ power: AgentPower) throws {
        if let parent = power.parent, !parent.isOn {
            throw Refusal(message: "\(parent.title) are off: the person turns them on in Backlight's Settings › Agents. Tell them; don't try another way.")
        }
        guard power.isOn else {
            throw Refusal(message: "\(power.title) is kept from the agent: the person turns it on in Backlight's Settings › Agents. Tell them; don't try another way.")
        }
    }
}

// MARK: - WebKit's features, as the agent switches them

extension Features {
    /// Switched for as long as the agent is let in; what each was before is
    /// kept to put back.
    private static var before: [String: Bool] = [:]

    static func setTransient(_ on: Bool, _ feature: NSObject) {
        let name = key(of: feature)
        if before[name] == nil { before[name] = isOn(feature) }
        transient[name] = on
        forEachPage { write(on, feature, in: $0) }
    }

    /// Everything the agent switched, as it was.
    static func clearTransient() {
        guard !transient.isEmpty else { return }
        let was = before
        let kept = saved
        transient = [:]
        before = [:]
        forEachPage { preferences in
            for (name, value) in was {
                if let feature = feature(name) { write(kept[name] ?? value, feature, in: preferences) }
            }
        }
    }
}

// MARK: - the socket

/// Lines of JSON between the program the agent starts and the running app.
nonisolated enum AgentWire {
    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let room = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < room else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() { buffer[index] = byte }
        }
        return address
    }

    /// A socket that doesn't end the program when the other end has gone.
    static func socket() -> Int32 {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        widen(fd)
        return fd
    }

    /// A buffer of a megabyte each way, where the default is a few kilobytes: an answer with a
    /// picture in it goes in a few writes and reads, not in hundreds that each wait for the other end.
    static func widen(_ fd: Int32) {
        var size: Int32 = 1 << 20
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &size, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &size, socklen_t(MemoryLayout<Int32>.size))
    }

    static func write(_ data: Data, to fd: Int32) -> Bool {
        var line = data
        line.append(0x0A)
        return line.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress! + sent, buffer.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    /// The next line, waiting for it; nil once the other end has gone.
    static func line(from fd: Int32, pending: inout Data) -> Data? {
        while true {
            if let end = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex..<end]
                pending = Data(pending[(end + 1)...])
                return Data(line)
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { return nil }
            pending.append(chunk, count: n)
        }
    }
}

/// An answer on its way to the socket: nobody changes it meanwhile.
nonisolated struct AgentAnswer: @unchecked Sendable { let value: [String: Any] }

nonisolated final class AgentConnection: @unchecked Sendable {
    fileprivate let fd: Int32
    private let lock = NSLock()
    nonisolated(unsafe) private var closed = false

    fileprivate init(fd: Int32) { self.fd = fd }

    /// Nothing once it is closed: its number is given to the next connection at once, and an answer written to the number
    /// went to whoever connected next (a call begun by an agent that had left: three times of three).
    func send(_ data: Data) {
        lock.lock()
        if !closed { _ = AgentWire.write(data, to: fd) }
        lock.unlock()
    }

    fileprivate func close() {
        // First shut, so that an answer being written to an agent that doesn't read ends instead of holding this up.
        shutdown(fd, SHUT_RDWR)
        lock.lock()
        if !closed {
            closed = true
            Darwin.close(fd)
        }
        lock.unlock()
    }
}

nonisolated final class AgentListener: @unchecked Sendable {
    private let fd: Int32
    private let path: String
    private let lock: NSLock
    nonisolated(unsafe) private var open = Set<Int32>()

    init?(path: String, received: @escaping @Sendable (Data, AgentConnection) -> Void, closed: @escaping @Sendable (AgentConnection) -> Void) {
        guard var address = AgentWire.address(path) else { return nil }
        unlink(path)
        let fd = AgentWire.socket()
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        // The user's alone.
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            Darwin.close(fd)
            return nil
        }
        self.fd = fd
        self.path = path
        let lock = NSLock()
        self.lock = lock
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                var user: uid_t = 0, group: gid_t = 0
                guard getpeereid(client, &user, &group) == 0, user == getuid() else {
                    Darwin.close(client)
                    continue
                }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                AgentWire.widen(client)
                let connection = AgentConnection(fd: client)
                lock.lock()
                self?.open.insert(client)
                lock.unlock()
                Thread.detachNewThread { [weak self] in
                    var pending = Data()
                    while let line = AgentWire.line(from: client, pending: &pending) { received(line, connection) }
                    closed(connection)
                    lock.lock()
                    self?.open.remove(client)
                    lock.unlock()
                    connection.close()
                }
            }
        }
    }

    /// `leavingPath`: another listener stands at the path by now (Handover), which is not to be taken from it.
    func close(leavingPath: Bool = false) {
        // The ones connected, too: shut, their reads end and the bridge connects again at its next call.
        lock.lock()
        for client in open { shutdown(client, SHUT_RDWR) }
        lock.unlock()
        Darwin.close(fd)
        if !leavingPath { unlink(path) }
    }
}

/// Backlight woken by an agent while it wasn't running (`--mcp` opened it): it comes up with no window on screen and
/// no Dock icon, the agent working in its tabs off screen as always, so a script watching a page or an agent in a
/// terminal doesn't throw a browser window in front of the person. It becomes the browser anyone would see once a
/// person asks for it (opening it again, a link), and, left alone with no agent call for half an hour, it quits
/// (yab's Headless). Started by the person, Backlight is as ever.
@MainActor
enum Headless {
    static let flag = "--woken-by-agent"
    private(set) static var on = CommandLine.arguments.contains(flag)
    private static var lastCall = Date()
    private static var timer: Timer?

    /// At launch, before windows: no Dock icon.
    static func start() {
        guard on else { return }
        NSApp.setActivationPolicy(.accessory)
        timer = Timer.kept(withTimeInterval: 300, repeats: true) { _ in
            MainActor.assumeIsolated { idleQuit() }
        }
        timer?.tolerance = 60
    }

    /// The windows the session brought back, put out of sight.
    static func hideWindows() {
        guard on else { return }
        for window in Windows.all { window.window?.orderOut(nil) }
    }

    static func touch() { lastCall = Date() }

    /// A person wants the browser: the Dock icon, the windows, the app in front.
    static func reveal() {
        guard on else { return }
        on = false
        timer?.invalidate()
        timer = nil
        NSApp.setActivationPolicy(.regular)
        if Windows.all.isEmpty { Windows.open() }
        for window in Windows.all { window.window?.makeKeyAndOrderFront(nil) }
        NSApp.activate()
    }

    private static func idleQuit() {
        guard on, Date().timeIntervalSince(lastCall) > 30 * 60, AgentAccess.shared.held.isEmpty else { return }
        Debug.log("agent", "woken by an agent and unused for half an hour: quitting")
        NSApp.terminate(nil)
    }
}
