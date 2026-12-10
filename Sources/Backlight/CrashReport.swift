import AppKit

// After a crash: the next time Backlight opens, a question, "Send an anonymous report?", with the report itself in it
// for the person to read (and copy, to send some other way). Settings › General can have it sent without asking.
//
// What goes is made from the report macOS wrote (~/Library/Logs/DiagnosticReports/Backlight-….ips) by keeping only
// what is listed here: the versions, the kind of crash, and where in the code each step of the crashing thread was.
// No address, no title, no file name, no user name, no hardware or user identifier; the sender's address is not kept
// by the receiver (reports-worker/worker.js). The number it carries is made up for that one report.
@MainActor
enum CrashReport {
    /// Where reports go; `crash.endpoint` in the defaults replaces them (for trying it out). The first is Backlight's own
    /// server, which passes the report on to the receiver (reports-worker/); the second is the receiver itself, for when
    /// the first does not answer (some networks cannot reach the receiver's address, workers.dev).
    static var endpoints: [URL] {
        if let own = UserDefaults.standard.string(forKey: "crash.endpoint"), let url = URL(string: own) { return [url] }
        return ["https://152-70-191-143.sslip.io/report", "https://backlight-reports.mbahakeskin.workers.dev/report"].compactMap { URL(string: $0) }
    }
    static let autoKey = "crash.autoSend"
    private static let handledKey = "crash.handled"
    /// `crash.folder` in the defaults replaces it (for trying it out).
    private static var folder: URL {
        UserDefaults.standard.string(forKey: "crash.folder").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
    }

    /// Looked for once a launch, a few seconds after the windows are up.
    static func askIfCrashed() {
        guard !Headless.on else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            MainActor.assumeIsolated { look() }
        }
    }

    private static func look() {
        guard let (file, date, report) = newest() else { return }
        guard let text = pretty(report) else { return }
        Debug.log("crash", "report \(file.lastPathComponent) found; asking: \(!UserDefaults.standard.bool(forKey: autoKey))")
        if UserDefaults.standard.bool(forKey: autoKey) {
            send(report) { sent in if sent { UserDefaults.standard.set(date.timeIntervalSince1970, forKey: handledKey) } }
            return
        }
        let alert = NSAlert()
        alert.messageText = "Backlight quit unexpectedly last time"
        alert.informativeText = "Send an anonymous report so it can be fixed? It holds Backlight's and macOS's versions, where in Backlight's code it stopped, and what Backlight did in the minutes before (tabs put to sleep, woken or closed, memory, an agent's calls), as kinds of things and counts. Nothing about the pages you had open, no addresses, no name. This is all of it:"
        alert.addButton(withTitle: "Send Report")
        alert.addButton(withTitle: "Don't Send")
        alert.addButton(withTitle: "Copy Report")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "From now on, send these without asking"
        alert.suppressionButton?.state = .off
        let box = preview(text)
        alert.accessoryView = box
        alert.layout()
        scrollToStart(box)
        NSApp.activate()
        // Once the question is up as well: laid out for the first time, the text had been left part of the way down.
        RunLoop.main.perform(inModes: [.common, .modalPanel]) { MainActor.assumeIsolated { scrollToStart(box) } }
        let answer = alert.runModal()
        // Whatever was answered, this one is not asked about again.
        UserDefaults.standard.set(date.timeIntervalSince1970, forKey: handledKey)
        switch answer {
        case .alertFirstButtonReturn:
            if alert.suppressionButton?.state == .on { UserDefaults.standard.set(true, forKey: autoKey) }
            send(report) { sent in
                Windows.front?.say(sent ? "Report sent. Thank you" : "The report couldn't be sent. It can be copied from the next crash's question")
            }
        case .alertThirdButtonReturn:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            Windows.front?.say("Report copied")
        default:
            break
        }
    }

    private static func scrollToStart(_ box: NSView) {
        guard let scroll = box as? NSScrollView else { return }
        (scroll.documentView as? NSTextView)?.setSelectedRange(NSRange(location: 0, length: 0))
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    private static func preview(_ text: String) -> NSView {
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 460, height: 190)
        scroll.borderType = .bezelBorder
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        view.string = text
        return scroll
    }

    // MARK: - finding it

    /// The newest report of this app's own crash that has not been dealt with, from the last three days.
    private static func newest() -> (URL, Date, [String: Any])? {
        let handled = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: handledKey))
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let recent = files
            .filter { $0.pathExtension == "ips" && $0.lastPathComponent.hasPrefix("Backlight") }
            .compactMap { url -> (URL, Date)? in
                guard let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      date > handled, date.timeIntervalSinceNow > -3 * 86400 else { return nil }
                return (url, date)
            }
            .sorted { $0.1 > $1.1 }
        for (url, date) in recent {
            if let report = sanitized(url) { return (url, date, report) }
        }
        return nil
    }

    /// The report with only what may go.
    private static func sanitized(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8),
              let split = text.firstIndex(of: "\n"),
              let header = (try? JSONSerialization.jsonObject(with: Data(text[..<split].utf8))) as? [String: Any],
              header["bundleID"] as? String == Bundle.main.bundleIdentifier,
              header["bug_type"] as? String == "309",
              let body = (try? JSONSerialization.jsonObject(with: Data(text[split...].utf8))) as? [String: Any]
        else { return nil }

        var out: [String: Any] = ["v": 1, "id": UUID().uuidString]
        for key in ["app_version", "build_version", "os_version", "slice_uuid"] { if let value = header[key] { out[key] = value } }
        if let stamp = header["timestamp"] as? String { out["day"] = String(stamp.prefix(10)) }
        if let model = body["modelCode"] { out["model"] = model }
        if let wake = body["wakeTime"] { out["since_wake"] = wake }
        if let exception = body["exception"] as? [String: Any] {
            out["exception"] = ["type": exception["type"] ?? "", "signal": exception["signal"] ?? "",
                                "subtype": exception["subtype"] ?? "", "codes": exception["codes"] ?? ""]
        }
        if let pressure = (body["memoryStatus"] as? [String: Any])?["memoryPressure"] { out["memory_pressure"] = pressure }
        if let ended = body["termination"] as? [String: Any] {
            out["termination"] = ["namespace": ended["namespace"] ?? "", "code": ended["code"] ?? 0, "indicator": ended["indicator"] ?? ""]
        }
        if let notes = (body["asi"] as? [String: Any])?.values.flatMap({ ($0 as? [String]) ?? [] }), !notes.isEmpty {
            out["notes"] = notes.map { scrub($0) }
        }
        let images = body["usedImages"] as? [[String: Any]] ?? []
        var used = Set<Int>()
        func steps(_ frames: [[String: Any]]) -> [[String: Any]] {
            frames.map { frame in
                var step: [String: Any] = [:]
                if let index = frame["imageIndex"] as? Int { step["image"] = index; used.insert(index) }
                if let offset = frame["imageOffset"] { step["offset"] = offset }
                if let symbol = frame["symbol"] as? String { step["symbol"] = symbol }
                return step
            }
        }
        if let thrown = body["lastExceptionBacktrace"] as? [[String: Any]] { out["exception_frames"] = steps(thrown) }
        let threads = body["threads"] as? [[String: Any]] ?? []
        out["threads"] = threads.count
        if let crashed = threads.first(where: { $0["triggered"] as? Bool == true }) {
            var thread: [String: Any] = ["frames": steps(crashed["frames"] as? [[String: Any]] ?? [])]
            if let queue = crashed["queue"] as? String { thread["queue"] = queue }
            out["crashed_thread"] = thread
            // What the main thread was doing, when it is not the one that crashed.
            if crashed["queue"] as? String != "com.apple.main-thread",
               let main = threads.first(where: { $0["queue"] as? String == "com.apple.main-thread" }) {
                out["main_thread"] = ["frames": steps(Array((main["frames"] as? [[String: Any]] ?? []).prefix(40)))]
            }
        }
        // What Backlight did before (Trail.swift), when the crash is the last run's.
        if let pid = body["pid"] as? Int, let run = Trail.previousRun(pid: pid) {
            var trail: [String: Any] = ["events": run.events]
            if let settings = run.head["settings"] { trail["settings"] = settings }
            if let launched = run.head["launched"] as? Double, let stamp = header["timestamp"] as? String {
                let format = DateFormatter()
                format.locale = Locale(identifier: "en_US_POSIX")
                format.dateFormat = "yyyy-MM-dd HH:mm:ss.SS Z"
                if let crashed = format.date(from: stamp) { trail["crash_at"] = (crashed.timeIntervalSince1970 - launched).rounded() }
            }
            out["trail"] = trail
        }
        out["images"] = used.sorted().compactMap { index -> [String: Any]? in
            guard images.indices.contains(index) else { return nil }
            let image = images[index]
            return ["index": index, "name": image["name"] ?? "", "uuid": image["uuid"] ?? "", "version": image["CFBundleShortVersionString"] ?? ""]
        }
        return out
    }

    /// A user's name in a path, taken out.
    private static func scrub(_ text: String) -> String {
        let cut = String(text.prefix(300))
        return cut.replacingOccurrences(of: "/Users/[^/\\s\"]+", with: "/Users/USER", options: .regularExpression)
    }

    private static func pretty(_ report: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - sending

    /// One POST of the report, no cookies, no account, nothing kept on this side. The next address is tried if one fails.
    private static func send(_ report: [String: Any], done: @escaping @MainActor (Bool) -> Void) {
        guard let body = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) else { return done(false) }
        post(body, to: endpoints[...], done: done)
    }

    private static func post(_ body: Data, to urls: ArraySlice<URL>, done: @escaping @MainActor (Bool) -> Void) {
        guard let url = urls.first else { return done(false) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Backlight/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "")", forHTTPHeaderField: "User-Agent")
        URLSession(configuration: configuration).dataTask(with: request) { _, response, error in
            let sent = error == nil && (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } == true
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    Debug.log("crash", sent ? "report sent" : "report not sent to \(url.host ?? ""): \(error?.localizedDescription ?? "refused")")
                    if sent || urls.count < 2 { done(sent) } else { post(body, to: urls.dropFirst(), done: done) }
                }
            }
        }.resume()
    }
}
