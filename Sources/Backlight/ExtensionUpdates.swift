import AppKit
import WebKit

// Extensions from the Chrome Web Store, kept current. Chrome does this by itself and nothing else did: a password
// manager stayed at the version it was added with.
//
// Once a day the store is asked what it has. A newer one is downloaded, its signature checked against the extension's
// id (Crx), and set down beside the one running. It goes in when that costs nothing: at launch, or when the screen
// locks or sleeps, since starting an extension again has a password manager ask for its password. A version that asks
// for more than the one it replaces waits until the person has said yes. Those from apps (Safari) come with their apps,
// and those from a folder are the person's own.

extension Extensions {
    struct Ready: Equatable {
        var version: String
        /// What it asks for that the one running doesn't.
        var asks: [String]
    }

    private static let checkedKey = "extensions.update.last"
    /// Another address for the store's update check, for trying this.
    private static let urlKey = "extensions.update.url"

    private static func staged(_ id: String) -> URL { folder.appendingPathComponent(".update-\(id)", isDirectory: true) }

    private static func manifest(in folder: URL) -> [String: Any] {
        (try? Data(contentsOf: folder.appendingPathComponent("manifest.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.json5Allowed]) as? [String: Any] } ?? [:]
    }

    static func asks(_ new: [String: Any], beyond old: [String: Any]) -> [String] {
        func permissions(_ m: [String: Any]) -> Set<String> { Set(m["permissions"] as? [String] ?? []) }
        func sites(_ m: [String: Any]) -> Set<String> {
            let scripts = (m["content_scripts"] as? [[String: Any]] ?? []).flatMap { $0["matches"] as? [String] ?? [] }
            return Set((m["host_permissions"] as? [String] ?? []) + scripts)
        }
        let had = sites(old)
        let everywhere = had.contains("<all_urls>") || had.contains("*://*/*") || (had.contains("http://*/*") && had.contains("https://*/*"))
        return permissions(new).subtracting(permissions(old)).sorted() + (everywhere ? [] : sites(new).subtracting(had).sorted())
    }

    // MARK: - when

    /// At launch and after an update in place: what was downloaded before, the daily look, and the moments to put it in.
    func watchForUpdates() {
        for item in installed where item.source == "store" {
            let staged = Extensions.staged(item.id)
            guard let version = Extensions.manifest(in: staged)["version"] as? String else { continue }
            let current = Extensions.manifest(in: Extensions.folder(for: item.id))
            guard Updater.newer(version, than: current["version"] as? String ?? "0") else {
                try? FileManager.default.removeItem(at: staged)
                continue
            }
            ready[item.id] = Ready(version: version, asks: Extensions.asks(Extensions.manifest(in: staged), beyond: current))
        }
        checkIfDue()
        // A day is the grain, as for Backlight's own check.
        _ = Timer.kept(withTimeInterval: 6 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { Extensions.shared.checkIfDue() }
        }
        let away: [(NotificationCenter, Notification.Name)] = [
            (DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.screensDidSleepNotification),
        ]
        for (center, name) in away {
            center.watch(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Extensions.shared.applyWaiting() }
            }
        }
    }

    private func checkIfDue() {
        let last = UserDefaults.standard.object(forKey: Extensions.checkedKey) as? Date ?? .distantPast
        guard Updater.shared.automatic, last.addingTimeInterval(20 * 3600) <= Date() else { return }
        Task {
            do { try await checkForUpdates() }
            catch { Debug.log("extension", "couldn't look for updates: \(error.localizedDescription)") }
        }
    }

    /// Puts in what needs no one's yes.
    private func applyWaiting() {
        let ids = ready.filter { $0.value.asks.isEmpty }.map(\.key)
        guard !ids.isEmpty else { return }
        Task {
            for id in ids {
                do { try await applyUpdate(id) }
                catch { Debug.log("extension", "\(id) wasn't updated: \(error.localizedDescription)") }
            }
        }
    }

    // MARK: - looking

    /// Asks the store which version each one added from it has, and downloads the newer ones.
    func checkForUpdates() async throws {
        let ids = installed.filter { $0.source == "store" }.map(\.id)
        guard !ids.isEmpty, !checkingUpdates else { return }
        checkingUpdates = true
        defer { checkingUpdates = false }
        UserDefaults.standard.set(Date(), forKey: Extensions.checkedKey)

        let override = UserDefaults.standard.string(forKey: Extensions.urlKey)
        var parts = URLComponents(string: override ?? "https://clients2.google.com/service/update2/crx")!
        // As a new install would ask (v=0): the version the store has now.
        parts.queryItems = [
            URLQueryItem(name: "response", value: "updatecheck"),
            URLQueryItem(name: "prodversion", value: Crx.chromeVersion),
            URLQueryItem(name: "acceptformat", value: "crx3"),
        ] + ids.map { URLQueryItem(name: "x", value: "id=\($0)&v=0&uc") }
        func fetch(_ url: URL) async throws -> Data {
            let (data, response) = try await Net.session.data(for: URLRequest(url: url, timeoutInterval: 60))
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw Crx.Refused.download(http.statusCode) }
            return data
        }
        let answer = try XMLDocument(data: try await fetch(parts.url!))

        for app in try answer.nodes(forXPath: "//*[local-name()='app']").compactMap({ $0 as? XMLElement }) {
            guard !Retired.now, let id = app.attribute(forName: "appid")?.stringValue, ids.contains(id),
                  let check = app.elements(forName: "updatecheck").first,
                  let version = check.attribute(forName: "version")?.stringValue,
                  let link = check.attribute(forName: "codebase")?.stringValue.flatMap(URL.init(string:)),
                  link.scheme == "https" || override != nil,
                  let current = Extensions.manifest(in: Extensions.folder(for: id))["version"] as? String,
                  Updater.newer(version, than: current), ready[id]?.version != version
            else { continue }
            let crx = try await fetch(link)
            guard !Retired.now else { return }
            let staged = Extensions.staged(id)
            // Checked and opened off the main thread: a third of a second for a password manager's package, the window still meanwhile.
            try await Task.detached(priority: .utility) { try Crx.unpack(try Crx.verifiedZip(crx, id: id), into: staged) }.value
            let new = Extensions.manifest(in: staged)
            guard let got = new["version"] as? String, Updater.newer(got, than: current) else {
                try? FileManager.default.removeItem(at: staged)
                continue
            }
            let asks = Extensions.asks(new, beyond: Extensions.manifest(in: Extensions.folder(for: id)))
            ready[id] = Ready(version: got, asks: asks)
            Debug.log("extension", "\(id): \(got) downloaded (has \(current))\(asks.isEmpty ? "" : ", asks for \(asks.joined(separator: ", "))")")
        }
    }

    // MARK: - putting it in

    /// The downloaded version takes the place of the one there, and is started. What it stored stays: that is kept
    /// under its id. One that won't load is put back as it was.
    func applyUpdate(_ id: String) async throws {
        guard !Retired.now, let update = ready[id] else { return }
        ready[id] = nil
        let files = FileManager.default
        let folder = Extensions.folder(for: id), staged = Extensions.staged(id)
        let old = Extensions.folder.appendingPathComponent(".old-\(id)", isDirectory: true)
        let at = contexts.firstIndex { $0.uniqueIdentifier == id }
        if let at {
            let running = contexts[at]
            // Its own pages go with it, as in Chrome: they are made for the one that stops.
            for window in Windows.all {
                if window.shell.popout?.tab.url?.host() == id { window.closePopout() }
                for tab in window.shell.tabs where tab.url?.scheme == Extensions.scheme && tab.url?.host() == id { window.close(tab) }
            }
            endHelpers(of: id)
            unload(running)
            // The old version's worker may still be up, with the new one waiting behind it.
            terminateServiceWorkers(of: running)
        }
        try? files.removeItem(at: old)
        try files.moveItem(at: folder, to: old)
        do {
            try files.moveItem(at: staged, to: folder)
            try await load(id)
        } catch {
            try? files.removeItem(at: folder)
            try? files.moveItem(at: old, to: folder)
            try? await load(id)
            throw error
        }
        try? files.removeItem(at: old)
        if let at {
            place(id, at: at)
            expectWorker(id)
        }
        Debug.log("extension", "\(id) updated to \(update.version)")
    }

    /// The person asked: look, and put everything in now, asking about one that wants more.
    func updateNow() async -> String {
        do { try await checkForUpdates() }
        catch { return "Couldn't look for updates: \(error.localizedDescription)" }
        var done: [String] = [], failed: [String] = [], left = 0
        for (id, update) in ready {
            let name = contexts.first { $0.uniqueIdentifier == id }?.webExtension.displayName ?? "An extension"
            if !update.asks.isEmpty, !allows(name, update) { left += 1; continue }
            do {
                try await applyUpdate(id)
                done.append("\(name) \(update.version)")
            } catch { failed.append("\(name): \(error.localizedDescription)") }
        }
        if !failed.isEmpty { return "Couldn't update " + failed.joined(separator: "; ") }
        if !done.isEmpty { return "Updated " + done.joined(separator: ", ") }
        return left > 0 ? "Left as it was" : "All are up to date"
    }

    func allows(_ name: String, _ update: Ready) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Update “\(name)” to \(update.version)?"
        alert.informativeText = "This version asks for more: " + update.asks.joined(separator: ", ")
        alert.addButton(withTitle: "Update")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
