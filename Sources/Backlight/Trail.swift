import AppKit
import Darwin

// What Backlight did in the minutes before a crash, for the crash report (CrashReport.swift): a line for each thing
// that matters to how it ends (a tab frozen, woken, unloaded, closed; a page's process gone; the memory limit; an
// agent's call; the window closing, the Mac going to sleep, Backlight quitting), with how long Backlight had been
// running, how much memory it held, and counts (tabs, frozen tabs, windows). Never a site, an address, a title, a
// file or a name: the kinds of things are fixed words in the code, and what WebKit or AppKit says in an exception has
// its addresses and paths taken out.
//
// Written as it happens, one line at a time, to ~/Library/Application Support/Backlight/trail.jsonl, so that what
// was written is there even when Backlight ends the next moment; at launch the last run's file becomes
// trail.previous.jsonl, which the report takes when its crash is that run's (the same process number).
nonisolated enum Trail {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handle: FileHandle?
    nonisolated(unsafe) private static var lines = 0
    nonisolated(unsafe) private static var started = Date()
    /// The last ones, rewritten into a new file when the file has grown long (a run of days).
    nonisolated(unsafe) private static var recent: [String] = []
    private static let keep = 80

    static var file: URL { Store.folder.appendingPathComponent("trail.jsonl") }
    static var previous: URL { Store.folder.appendingPathComponent("trail.previous.jsonl") }

    /// An update's new core goes on writing the same run's lines.
    @MainActor static func resume() {
        handle = try? FileHandle(forWritingTo: file)
        _ = try? handle?.seekToEnd()
        started = Date(timeIntervalSince1970: (try? String(contentsOf: file, encoding: .utf8).split(separator: "\n").first)
            .flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }.flatMap { $0["launched"] as? Double } ?? Date().timeIntervalSince1970)
        lines = 1
        watchTheMac()
        catchReportedExceptions()
        note("update.handover", ["build": Running.build])
    }

    @MainActor static func start() {
        let manager = FileManager.default
        try? manager.createDirectory(at: Store.folder, withIntermediateDirectories: true)
        try? manager.removeItem(at: previous)
        try? manager.moveItem(at: file, to: previous)
        started = Date()
        let defaults = UserDefaults.standard
        let info = Running.info
        let head: [String: Any] = [
            "pid": Int(getpid()),
            // Kept on this Mac: only the time from it to the crash goes in a report.
            "launched": Date().timeIntervalSince1970,
            "version": info["CFBundleShortVersionString"] ?? "",
            "build": info["CFBundleVersion"] ?? "",
            // The settings that change how tabs and pages are handled.
            "settings": [
                "freeze": Freeze.enabled,
                "freeze_after": Int(Sleep.freezeAfter),
                "agent": AgentAccess.enabled,
                "agent_developer": AgentAccess.developer,
                "agent_bypass": AgentAccess.bypass,
                "headless": Headless.on,
                "low_power": ProcessInfo.processInfo.isLowPowerModeEnabled,
                "memory_gb": Int(ProcessInfo.processInfo.physicalMemory >> 30),
                "screens": NSScreen.screens.count,
            ] as [String: Any],
        ]
        manager.createFile(atPath: file.path, contents: line(head))
        handle = try? FileHandle(forWritingTo: file)
        _ = try? handle?.seekToEnd()
        lines = 1
        watchTheMac()
        catchReportedExceptions()
    }

    /// One thing that happened. `what` is a fixed word from the code; `extra` holds numbers or other fixed words.
    static func note(_ what: String, _ extra: [String: Any] = [:]) {
        guard !Retired.now else { return }
        var event: [String: Any] = ["t": tenths(Date().timeIntervalSince(started)), "e": what]
        if let memory = footprint() { event["mb"] = memory }
        for (key, value) in extra { event[key] = value }
        guard let data = line(event) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }
        try? handle.write(contentsOf: data)
        recent.append(String(decoding: data, as: UTF8.self))
        if recent.count > keep { recent.removeFirst(recent.count - keep) }
        lines += 1
        // A long run: the file starts again from its head and the last ones.
        if lines > 4000, let head = try? String(contentsOf: file, encoding: .utf8).split(separator: "\n", maxSplits: 1).first {
            let fresh = String(head) + "\n" + recent.joined()
            if (try? Data(fresh.utf8).write(to: file, options: .atomic)) != nil {
                try? handle.close()
                Trail.handle = try? FileHandle(forWritingTo: file)
                _ = try? Trail.handle?.seekToEnd()
                lines = recent.count + 1
            }
        }
    }

    /// The same, with how many tabs, frozen tabs and windows there are.
    @MainActor static func noteCounted(_ what: String, _ extra: [String: Any] = [:]) {
        let tabs = Windows.all.flatMap(\.shell.allTabs)
        var all = extra
        all["tabs"] = tabs.count
        all["frozen"] = tabs.filter(\.isFrozen).count
        all["unloaded"] = tabs.filter { $0.webView == nil }.count
        all["windows"] = Windows.all.count
        note(what, all)
    }

    /// An exception's words with what could say whose they are taken out: addresses, paths, long numbers.
    static func scrub(_ text: String) -> String {
        var out = String(text.prefix(160))
        for (pattern, with) in [("[A-Za-z][A-Za-z0-9+.-]*://\\S+", "<address>"), ("(/[^/\\s]+){2,}", "<path>"),
                                ("[\\w.+-]+@[\\w-]+\\.[\\w.]+", "<email>"), ("\\b\\d{5,}\\b", "<number>")] {
            out = out.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return out
    }

    /// The last run's lines, when its process was `pid`: its head, and the events (the last `count`).
    static func previousRun(pid: Int, count: Int = 60) -> (head: [String: Any], events: [[String: Any]])? {
        guard let text = try? String(contentsOf: previous, encoding: .utf8) else { return nil }
        let rows = text.split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        guard let head = rows.first, head["pid"] as? Int == pid else { return nil }
        return (head, Array(rows.dropFirst().suffix(count)))
    }

    /// A number of seconds to a tenth, written as such ("7.3", not "7.2999999999999998").
    static func tenths(_ seconds: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.1f", seconds)) }

    private static func line(_ value: [String: Any]) -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return nil }
        data.append(0x0A)
        return data
    }

    /// Backlight's memory as Activity Monitor gives it, in megabytes.
    private static func footprint() -> Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint >> 20) : nil
    }

    // MARK: - what the Mac does

    @MainActor private static func watchTheMac() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.watch(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in note("mac.sleep") }
        workspace.watch(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in note("mac.wake") }
        workspace.watch(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in note("mac.desktop") }
        let center = NotificationCenter.default
        center.watch(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in note("app.front") }
        center.watch(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in note("app.back") }
        center.watch(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            note("mac.screens", ["screens": NSScreen.screens.count])
        }
        center.watch(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { _ in
            note("mac.thermal", ["state": ProcessInfo.processInfo.thermalState.rawValue])
        }
    }

    // MARK: - exceptions AppKit swallows

    /// An exception thrown while AppKit handles an event is caught by AppKit (`-[NSApplication reportException:]`,
    /// which logs it) and the app goes on, often with something half done that ends it later; noted here first.
    @MainActor private static func catchReportedExceptions() {
        typealias Report = @convention(c) (AnyObject, Selector, NSException) -> Void
        let selector = #selector(NSApplication.reportException(_:))
        guard let method = class_getInstanceMethod(NSApplication.self, selector) else { return }
        let original = unsafeBitCast(method_getImplementation(method), to: Report.self)
        let wrapper: @convention(block) (AnyObject, NSException) -> Void = { app, exception in
            note("exception.reported", ["name": scrub(exception.name.rawValue), "reason": scrub(exception.reason ?? "")])
            original(app, selector, exception)
        }
        Hooks.replace(method, with: wrapper)
    }
}
