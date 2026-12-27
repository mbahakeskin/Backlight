import AppKit
import CryptoKit
import Security
import Observation

// Updates. A release is Backlight built with `./build.sh` and put on GitHub as a zip; this checks the latest release and,
// if its version is newer than the one running, downloads it, checks it, and puts it in place of this app (see `install`).
//
// Which is newer is decided by the version number (0.6.0 against 0.5.3, part by part), not by when either was built: a
// build made on this Mac from the source has its own time, and a release has the time it was made on another.
//
// What is trusted: the release is on github.com (https), and the zip must match the SHA-256 that GitHub gives for the
// file; the app in it must have this app's identifier and the version the release says, and its signature must hold
// together. From the first release signed with Developer ID, it must also be signed by Apple's certificate for this
// team (`team`): an app that runs signed so takes no update signed otherwise, so a self-signed one put in a release
// would be refused. A build still self-signed (from before, or made on a Mac without the identity) takes either.
@Observable
final class Updater: NSObject {
    static let shared = Updater()

    static let checkKey = "update.check"
    static let skipKey = "update.skip"
    static let lastKey = "update.last"
    static let installedKey = "update.installed"
    /// The newer version found last, so that the next launch looks at once and says so again.
    static let foundKey = "update.found"
    /// The version the pill was put up for: once for each, the row stays.
    static let toldKey = "update.told"
    static let failingToldKey = "update.failing.told"
    /// Since when no check has been answered.
    static let failingKey = "update.failing"
    private static let day = 20.0 * 3600
    /// Quitting for an update going in: nothing is asked on the way out.
    static var quittingToInstall = false
    /// Where the latest release is asked for. Another address (any http or https one) is for trying the updater.
    static let feedKey = "update.feed"
    static let feed = "https://api.github.com/repos/mbahakeskin/Backlight/releases/latest"
    /// The Apple Developer team whose Developer ID signs releases.
    nonisolated static let team = "SAHKB3XB2W"

    struct Release {
        let version: String
        let notes: String
        let asset: URL
        let size: Int
        let sha256: String
        let page: URL
    }

    enum State {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(String)
        /// Downloaded and checked, going in as soon as nothing is in the way.
        case ready(String)
        case failed(String)
    }

    private(set) var state = State.idle
    /// A version found and not yet put in or skipped: a row at the foot of the sidebar and the Backlight menu say so until
    /// then, whatever is looked for meanwhile.
    private(set) var found: Release?

    var current: String { Running.version }

    var automatic: Bool {
        get { UserDefaults.standard.object(forKey: Updater.checkKey) as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: Updater.checkKey)
            // Not to be told of updates: not of the one found already either.
            if !newValue { forgetFound() }
        }
    }

    /// What Settings says under the version.
    var status: String {
        switch state {
        case .idle: return ""
        case .checking: return "Checking…"
        case .upToDate: return "Backlight is up to date."
        case .available(let release): return "\(release.version) is available."
        case .downloading(let version): return "Downloading \(version)…"
        case .ready(let version): return "\(version) is going in."
        case .failed(let message): return message
        }
    }

    var busy: Bool {
        switch state {
        case .checking, .downloading, .ready: return true
        default: return false
        }
    }

    // MARK: - when

    private var timer: Timer?
    private var tried = Date.distantPast

    /// At launch: a check if one is due (once a day), or if the last one found something that has not gone in.
    func start() {
        let known = UserDefaults.standard.string(forKey: Updater.foundKey)
        lookIfDue(anyway: known.map { Updater.newer($0, than: current) } ?? false)
        timer?.invalidate()
        // A day is the grain: this is not a wait for anything. The timer stands still while the Mac sleeps, so a laptop
        // opened for an hour a day would get to it once a week: coming to the front looks too (applicationDidBecomeActive).
        timer = Timer.kept(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.lookIfDue() }
        }
    }

    /// A check, if the last that was answered is a day old. One that failed (no network yet) is tried again after an hour.
    func lookIfDue(anyway: Bool = false) {
        guard automatic, !busy else { return }
        guard anyway || Updater.since(Updater.lastKey) >= Updater.day, tried.addingTimeInterval(3600) <= Date() else {
            // Found while there was no window to say it in.
            if let found { mention(found) }
            return
        }
        tried = Date()
        Task { await check(manually: false) }
    }

    /// Seconds since what is kept under `key`; without end if it never was.
    private static func since(_ key: String) -> TimeInterval {
        (UserDefaults.standard.object(forKey: key) as? Date).map { Date().timeIntervalSince($0) } ?? .infinity
    }

    /// Once the windows are back (see AppDelegate.extensionsLoaded): the first run after an update says so, and a version
    /// found before there was a window to say it in is mentioned.
    func announceIfUpdated() {
        if let found { mention(found) }
        let defaults = UserDefaults.standard
        guard let installed = defaults.string(forKey: Updater.installedKey) else { return }
        defaults.removeObject(forKey: Updater.installedKey)
        if installed == current { Windows.front?.say("Updated to \(installed)") }
    }

    // MARK: - looking

    /// Asks GitHub for the latest release. A person's own request (Check for Updates…) is answered whatever comes; an
    /// automatic one says something only if there is a version newer than the one running, that the person has not
    /// skipped.
    func check(manually: Bool) async {
        guard !busy else { return }
        state = .checking
        do {
            let release = try await Updater.fetch()
            UserDefaults.standard.set(Date(), forKey: Updater.lastKey)
            UserDefaults.standard.removeObject(forKey: Updater.failingKey)
            guard let release, Updater.newer(release.version, than: current) else {
                state = .upToDate
                forgetFound()
                if manually { Updater.say("Backlight is up to date", "You have \(current), the latest there is.") }
                return
            }
            state = .available(release)
            let skipped = UserDefaults.standard.string(forKey: Updater.skipKey) == release.version
            // Skipped and looked for by hand: shown, and still skipped after.
            guard !skipped else { if manually { offer(release) }; return }
            found = release
            UserDefaults.standard.set(release.version, forKey: Updater.foundKey)
            if manually { offer(release) } else { mention(release) }
        } catch {
            state = .failed("Couldn't look for an update: \((error as? Failure)?.message ?? error.localizedDescription)")
            if !manually { mentionFailing() }
            if manually { Updater.say("Couldn't look for an update", (error as? Failure)?.message ?? error.localizedDescription) }
        }
    }

    struct Failure: Error { let message: String }

    private static func fetch() async throws -> Release? {
        let override = UserDefaults.standard.string(forKey: feedKey)
        guard let url = URL(string: override ?? feed), url.scheme == "https" || override != nil else { throw Failure(message: "the address is wrong.") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Backlight/\(Running.version)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await Net.session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(message: "GitHub answered \((response as? HTTPURLResponse)?.statusCode ?? 0).")
        }
        return try parse(data)
    }

    /// The latest release's JSON as a Release; nil for one with nothing of ours in it.
    static func parse(_ data: Data) throws -> Release? {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = json["tag_name"] as? String else {
            throw Failure(message: "what came back isn't a release.")
        }
        if json["draft"] as? Bool == true || json["prerelease"] as? Bool == true { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let notes = json["body"] as? String ?? ""
        let assets = json["assets"] as? [[String: Any]] ?? []
        guard let asset = assets.first(where: { ($0["name"] as? String).map { $0.hasPrefix("Backlight") && $0.hasSuffix(".zip") } == true }),
              let name = asset["name"] as? String, let link = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        // GitHub gives each file's checksum ("sha256:…"); the release's notes may name it too.
        var sum = (asset["digest"] as? String).flatMap { $0.hasPrefix("sha256:") ? String($0.dropFirst(7)) : nil }
        if sum == nil {
            for line in notes.split(separator: "\n") where line.contains(name) || line.lowercased().contains("sha") {
                if let found = line.range(of: "[0-9a-fA-F]{64}", options: .regularExpression) { sum = String(line[found]); break }
            }
        }
        guard let sum, sum.count == 64 else { throw Failure(message: "the release has no checksum to check the file by.") }
        let page = (json["html_url"] as? String).flatMap(URL.init(string:)) ?? URL(string: "https://github.com/mbahakeskin/Backlight/releases")!
        return Release(version: version, notes: notes, asset: link, size: asset["size"] as? Int ?? 0, sha256: sum.lowercased(), page: page)
    }

    /// 0.6.0 is newer than 0.5.3 and than 0.5.10's neighbour 0.5.9; "0.6" is 0.6.0.
    static func newer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> [Int] { v.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    // MARK: - asking

    /// Found by itself: a pill that stays until it is answered, and takes neither the keyboard nor the page. A dialog came
    /// up here, in front of whatever was being typed; answered in passing or left behind other windows, that was all that
    /// was heard of the version for a day.
    private func mention(_ release: Release) {
        guard UserDefaults.standard.string(forKey: Updater.toldKey) != release.version, let window = Windows.front else { return }
        UserDefaults.standard.set(release.version, forKey: Updater.toldKey)
        window.say("Backlight \(release.version) is available", actions: [
            Toast.Action(title: "Update…", symbol: "arrow.down.circle", help: "What is new, and Update", label: "See the update") { [weak self] in self?.offerFound() },
            Toast.Action(title: "Later", symbol: "clock", help: "It stays at the foot of the sidebar", label: "Later") {}
        ], lasting: true, inPassing: true)
    }

    /// Two weeks of looking and no answer (a network that keeps GitHub out): said, once in as long, since otherwise an old
    /// version looks like the latest.
    private func mentionFailing() {
        let long = 14.0 * 24 * 3600
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Updater.failingKey) == nil { defaults.set(Date(), forKey: Updater.failingKey) }
        guard Updater.since(Updater.failingKey) >= long, Updater.since(Updater.failingToldKey) >= long, let window = Windows.front else { return }
        defaults.set(Date(), forKey: Updater.failingToldKey)
        window.say("Backlight couldn't look for updates for two weeks", actions: [
            Toast.Action(title: "See Releases", symbol: "arrow.up.right.square", help: "The latest version, on GitHub", label: "See the releases") {
                Windows.front?.open(URL(string: "https://github.com/mbahakeskin/Backlight/releases/latest")!, select: true)
            }
        ], lasting: true, inPassing: true)
    }

    /// Not wanted: nothing more is said of this version, by itself; the next one is another.
    private func skip(_ release: Release) {
        UserDefaults.standard.set(release.version, forKey: Updater.skipKey)
        forgetFound()
    }

    /// The cross on the sidebar's row.
    func skipFound() {
        guard let found, !busy else { return }
        skip(found)
        Windows.front?.say("\(found.version) skipped")
    }

    private func forgetFound() {
        // Its pill too: Update on it would have nothing to show.
        if let found {
            for window in Windows.all where window.shell.toast?.text == "Backlight \(found.version) is available" { window.dismissToast() }
        }
        found = nil
        UserDefaults.standard.removeObject(forKey: Updater.foundKey)
    }

    /// The pill, the sidebar's row and the menu: what is new, and Update.
    func offerFound() {
        guard let found, !busy else { return }
        offer(found)
    }

    private func offer(_ release: Release) {
        let alert = NSAlert()
        alert.messageText = "Backlight \(release.version) is available"
        let notes = Updater.excerpt(release.notes)
        alert.informativeText = notes.isEmpty ? "You have \(current)." : notes
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        alert.addButton(withTitle: "Release Notes")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { await install(release) }
        case .alertThirdButtonReturn:
            skip(release)
        case NSApplication.ModalResponse(rawValue: NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3):
            NSWorkspace.shared.open(release.page)
        default:
            break
        }
    }

    /// What the release changed: the heading of each item of its list (the
    /// bold words it opens with, else its first sentence), whole and without
    /// markup; the rest is on the release's page, behind its button.
    private static func excerpt(_ notes: String) -> String {
        let lines = notes.split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") }
            .map { String($0.dropFirst(2)) }
        let items = lines.compactMap { item -> String? in
            var head = item
            if item.hasPrefix("**"), let end = item.dropFirst(2).range(of: "**") {
                head = String(item.dropFirst(2)[..<end.lowerBound])
            } else if let stop = item.range(of: ". ") {
                head = String(item[..<stop.lowerBound])
            }
            head = head.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            return head.isEmpty ? nil : "• " + head
        }
        let shown = items.prefix(5).joined(separator: "\n")
        return items.count > 5 ? shown + "\n…and \(items.count - 5) more" : shown
    }

    static func say(_ message: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail.prefix(1).uppercased() + detail.dropFirst()
        alert.addButton(withTitle: "OK")
        NSApp.activate()
        alert.runModal()
    }

    // MARK: - putting it in place

    /// Downloads the release, checks it, and then quits this app, which a script (waiting for it to be gone) replaces with
    /// the new one and opens. The old one goes to the Trash, so that it can be put back.
    func install(_ release: Release) async {
        Trail.note("update.install")
        state = .downloading(release.version)
        Windows.front?.say("Downloading \(release.version)…")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BacklightUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let (file, response) = try await Net.session.download(from: release.asset)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(message: "the download answered \((response as? HTTPURLResponse)?.statusCode ?? 0).") }
            let zip = folder.appendingPathComponent("update.zip")
            try FileManager.default.moveItem(at: file, to: zip)
            let new = try await Task.detached(priority: .userInitiated) { try Updater.unpack(zip, in: folder, expecting: release) }.value
            if let core = Updater.core(of: new) {
                pending = (new, folder, release.version, core)
                state = .ready(release.version)
                goIn()
            } else if askRestart(release.version) {
                try hand(over: new, folder: folder, version: release.version)
            } else {
                try? FileManager.default.removeItem(at: folder)
                state = .available(release)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            let message = (error as? Failure)?.message ?? error.localizedDescription
            state = .failed("Couldn't update: \(message)")
            Updater.say("Couldn't update", message + "\n\nBacklight has been left as it was.")
        }
    }

    /// The zip checked against its checksum, opened, and the app in it checked.
    nonisolated private static func unpack(_ zip: URL, in folder: URL, expecting release: Release) throws -> URL {
        let data = try Data(contentsOf: zip, options: .mappedIfSafe)
        let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard sum == release.sha256 else { throw Failure(message: "the file is not the one the release names (its checksum differs).") }
        let out = folder.appendingPathComponent("unpacked", isDirectory: true)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path], failure: "the file couldn't be opened.")
        guard let app = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
              let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { throw Failure(message: "there is no app in the file.") }
        guard info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else { throw Failure(message: "the app in it is not Backlight.") }
        guard info["CFBundleShortVersionString"] as? String == release.version else { throw Failure(message: "the app in it is not version \(release.version).") }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], failure: "the app in it has been changed since it was signed.")
        if !signedByTeam(app) && signedByTeam(Bundle.main.bundleURL) {
            throw Failure(message: "the app in it is not signed by Backlight's developer.")
        }
        return app
    }

    /// Whether the app at `url` is signed with a certificate Apple gave to `team`, and holds together.
    nonisolated private static func signedByTeam(_ url: URL) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"" as CFString
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement) == errSecSuccess
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String], failure: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure(message: failure) }
    }

    // MARK: - without a restart

    private var pending: (app: URL, folder: URL, version: String, core: String)?
    private var waiting: CFRunLoopObserver?
    private var waitedFor: String?
    private var placesAsked = false

    /// The core of the app at `app`, if it can be loaded into this one: built round the same shell, taking what this
    /// one passes on in the same form, and not the one already loaded.
    private static func core(of app: URL) -> String? {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let shell = info["BacklightShell"] as? String, shell == Running.info["BacklightShell"] as? String,
              info["BacklightHandover"] as? Int == Handover.format,
              let core = info["BacklightCore"] as? String, core != Running.info["BacklightCore"] as? String,
              FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/Frameworks/\(core)").path)
        else { return nil }
        return core
    }

    private func askRestart(_ version: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Backlight \(version) needs a restart"
        alert.informativeText = "This one can't go in while Backlight is running. Your tabs come back."
        alert.addButton(withTitle: "Restart Now")
        alert.addButton(withTitle: "Later")
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Puts the downloaded app in place and passes this one to its core, as soon as nothing is in the way (a page
    /// full screen, a field being typed in, an agent at work: Handover.busy).
    private func goIn() {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.tryGoingIn() } }
    }

    private func tryGoingIn() {
        guard let pending else { return }
        if let why = Handover.busy {
            // Only an agent's calls in the way: those under way end, and no more are begun until the next core has them.
            AgentAccess.shared.hold(why == Handover.agentAtWork)
            if why != waitedFor { Debug.log("update", "\(pending.version) waits: \(why)") }
            waitedFor = why
            watchForQuiet()
            return
        }
        // A reader is closed and made again across it: where it was read to is asked first (it answers later).
        let readers = Windows.all.flatMap { $0.shell.allTabs }.compactMap(\.readerState.view)
        if !readers.isEmpty, !placesAsked {
            placesAsked = true
            var left = readers.count
            for reader in readers {
                reader.askPlace {
                    left -= 1
                    if left == 0 { self.tryGoingIn() }
                }
            }
            return
        }
        placesAsked = false
        stopWatching()
        AgentAccess.shared.hold(true)
        defer { if !Retired.now { AgentAccess.shared.hold(false) } }
        self.pending = nil
        let bundle = Bundle.main.bundleURL, files = FileManager.default
        do {
            guard files.isWritableFile(atPath: bundle.deletingLastPathComponent().path) else {
                NSWorkspace.shared.activateFileViewerSelecting([pending.app])
                throw Failure(message: "Backlight can't replace itself where it is (\(bundle.deletingLastPathComponent().path)). The new one is open in Finder: move it over the old one yourself.")
            }
            try? Updater.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", pending.app.path], failure: "")
            var trashed: NSURL?
            try files.trashItem(at: bundle, resultingItemURL: &trashed)
            do { try files.moveItem(at: pending.app, to: bundle) } catch {
                if let trashed { try? files.moveItem(at: trashed as URL, to: bundle) }
                throw error
            }
            try? files.removeItem(at: pending.folder)
        } catch {
            state = .failed("Couldn't update: \((error as? Failure)?.message ?? error.localizedDescription)")
            Updater.say("Couldn't update", ((error as? Failure)?.message ?? error.localizedDescription) + "\n\nBacklight has been left as it was.")
            return
        }
        UserDefaults.standard.set(pending.version, forKey: Updater.installedKey)
        // Nothing of this core's runs after a handover that went through.
        if Handover.hand(to: bundle.appendingPathComponent("Contents/Frameworks/\(pending.core)")) { return }
        // The new one is in place and couldn't be loaded here: opened anew instead.
        relaunch()
    }

    /// Looked at again each time the main run loop has dealt with what it had, while an update waits and only then:
    /// whatever ends the wait (a panel closed, a page out of full screen, an agent done) is something it dealt with.
    private func watchForQuiet() {
        guard waiting == nil else { return }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
            MainActor.assumeIsolated {
                let why = Handover.busy
                AgentAccess.shared.hold(why == Handover.agentAtWork || why == nil)
                guard why == nil else { return }
                self?.stopWatching()
                self?.goIn()
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        waiting = observer
    }

    private func stopWatching() {
        if let waiting { CFRunLoopObserverInvalidate(waiting) }
        waiting = nil
    }

    /// Quits, and opens what is where this app was once it has gone.
    private func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; sleep 1; open -n \"$2\"", "sh",
                             String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        Updater.quittingToInstall = true
        NSApp.terminate(nil)
    }

    /// Leaves the swap to a script, which waits until this app's process is gone (nothing tells a child that its parent has
    /// quit, so it looks for the process: the one place here that does), puts the old app in the Trash, the new one where it
    /// was, and opens it; if it can't, the old one is put back.
    private func hand(over new: URL, folder: URL, version: String) throws {
        let old = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: old.deletingLastPathComponent().path) else {
            NSWorkspace.shared.activateFileViewerSelecting([new])
            throw Failure(message: "Backlight can't replace itself where it is (\(old.deletingLastPathComponent().path)). The new one is open in Finder: move it over the old one yourself.")
        }
        let script = folder.appendingPathComponent("swap.sh")
        let text = """
        #!/bin/sh
        PID="$1"; OLD="$2"; NEW="$3"; WORK="$4"
        while kill -0 "$PID" 2>/dev/null; do sleep 0.2; done
        BACK="$HOME/.Trash/Backlight-before-update-$(date +%Y%m%d%H%M%S).app"
        if mv "$OLD" "$BACK"; then
          if mv "$NEW" "$OLD"; then
            xattr -dr com.apple.quarantine "$OLD" 2>/dev/null
            rm -rf "$WORK"
          else
            mv "$BACK" "$OLD"
          fi
        fi
        # Launch Services can still count the app that has just quit as running, and then opening the path does
        # nothing: wait a moment, and open again until the new one is there.
        sleep 1
        open "$OLD"
        for TRY in 1 2 3 4 5 6 7 8; do
          sleep 1
          pgrep -f "$OLD/Contents/MacOS/Backlight\\$" >/dev/null && break
          open -n "$OLD"
        done
        """
        try text.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), old.path, new.path, folder.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        UserDefaults.standard.set(version, forKey: Updater.installedKey)
        Updater.quittingToInstall = true
        NSApp.terminate(nil)
    }
}

