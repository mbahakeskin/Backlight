import AppKit
import Darwin
import WebKit

// What pages and the app keep that nobody uses, given back; and the main thread watched for stalls.

/// What pages left behind, collected while nobody is using the Mac.
///
/// JavaScriptCore collects when a page allocates. A page out of sight allocates next to nothing, so whatever it
/// dropped stays: what a web app let go of before it was hidden, the documents a tab moved on from. WebKit collects on
/// its own only when macOS says memory is short. yab measured one collection over 30 real sites giving back 7 to 11% of
/// all their memory (Garbage.swift there). So, at most every 15 minutes, when pages have moved on since, once nobody
/// has touched the Mac for a minute or Backlight has been in the background for one, and no tab is making sound, every
/// page process collects once: a pause of a few tens of milliseconds where nobody is looking.
@MainActor
enum Garbage {
    private static let selector = NSSelectorFromString("_garbageCollectJavaScriptObjectsForTesting")
    private static let every: TimeInterval = 15 * 60
    private static let idle: TimeInterval = 60
    private static var last = Date()
    private static var seen = 0
    /// Main-frame documents committed, counted by Tab.didCommit.
    static var commits = 0
    private static var awaySince: Date?
    private static var timer: Timer?

    static func start() {
        guard timer == nil else { return }
        awaySince = NSApp.isActive ? nil : Date()
        let center = NotificationCenter.default
        center.watch(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { awaySince = Date() }
        }
        center.watch(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { awaySince = nil }
        }
        timer = Timer.kept(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { consider() }
        }
        timer?.tolerance = 30
    }

    @diagnose(DeprecatedDeclaration, as: ignored, reason: "the pool is only where WebKit answers its private selector; it has no public replacement")
    private static func consider() {
        guard Date().timeIntervalSince(last) >= every, commits != seen else { return }
        let quiet = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let elsewhere = awaySince.map { Date().timeIntervalSince($0) } ?? 0
        guard quiet >= idle || elsewhere >= idle else { return }
        let tabs = Windows.all.flatMap { $0.shell.allTabs }
        guard !tabs.contains(where: { $0.isPlayingAudio }),
              let pool = tabs.lazy.compactMap({ $0.webView?.configuration.processPool }).first,
              pool.responds(to: selector) else { return }
        seen = commits
        last = Date()
        pool.perform(selector)
        Debug.log("memory", "pages collected their garbage")
        // What the collection freed in this process too.
        Trim.now(because: "pages collected")
    }
}

/// Memory the app has finished with, handed back to the Mac.
///
/// uBlock's rules are compiled by WebKit inside this process, all of them every time they change: the app grows by
/// hundreds of megabytes for a moment, and frees it, but malloc keeps the pages it freed, dirty and counted against
/// Backlight (Activity Monitor, and macOS when it decides what to squeeze). Measured on the person's Backlight after a
/// day: 49 MB in use in malloc, 32 MB more freed and kept, 14 MB of empty large blocks, a footprint of 190 MB
/// (peak 336). So when the app goes to the background, and after pages collected, the footprint is read (one call)
/// and, when it has grown by a good margin since the last look, malloc is asked to give back what it holds empty, off
/// the main thread. Nothing runs on a timer of its own (Search, Trim.swift).
nonisolated enum Trim {
    private static let queue = DispatchQueue(label: "backlight.trim", qos: .utility)
    nonisolated(unsafe) private static var lastFootprint: UInt64 = 0
    private static let margin: UInt64 = 24 << 20

    @MainActor static func start() {
        NotificationCenter.default.watch(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            Trim.now(because: "the app went to the background")
        }
    }

    nonisolated static func now(because reason: String) {
        queue.async {
            let before = footprint()
            guard before > lastFootprint + margin else { return }
            malloc_zone_pressure_relief(nil, 0)
            let after = footprint()
            lastFootprint = after
            let mb = { (bytes: UInt64) in bytes >> 20 }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { Debug.log("memory", "\(reason): footprint \(mb(before)) MB → \(mb(after)) MB") }
            }
        }
    }

    /// This process's footprint, as Activity Monitor counts it.
    nonisolated static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}

/// The last word on a page's memory, said off the main thread.
///
/// A page that leaks, or one an agent drives for long, can grow by gigabytes a minute: in yab one reached 39 GB and froze
/// the Mac. WebKit ends only pages out of sight past its own limit, and the agent's pages count as seen. So every 15
/// seconds (every 4 while the agent works), from a queue of its own, each page process's footprint is read (one system
/// call each, waking no page), and a page past the ceiling, a quarter of the Mac's memory and 2 GB at least, is ended;
/// its tab says why and offers to load it again.
@MainActor
enum MemoryCeiling {
    private static let pidSelector = NSSelectorFromString("_webProcessIdentifier")
    private static let queue = DispatchQueue(label: "backlight.memory-ceiling", qos: .utility)
    /// `memory.ceilingMB` in the defaults sets another, for a test.
    static let ceiling: UInt64 = {
        let set = UserDefaults.standard.integer(forKey: "memory.ceilingMB")
        return set > 0 ? UInt64(set) << 20 : max(2 << 30, ProcessInfo.processInfo.physicalMemory / 4)
    }()
    private static var timer: Timer?
    private static var looked: [(pid: pid_t, tab: Weak<Tab>)] = []

    final class Weak<T: AnyObject> { weak var value: T?; init(_ value: T) { self.value = value } }

    static func start() {
        schedule()
    }

    private static func schedule() {
        let every: TimeInterval = AgentAccess.shared.held.isEmpty ? 15 : 4
        timer = Timer.kept(withTimeInterval: every, repeats: false) { _ in
            MainActor.assumeIsolated { look() }
        }
        timer?.tolerance = every / 3
    }

    private static func look() {
        var pages: [(pid: pid_t, tab: Tab)] = []
        for tab in Windows.all.flatMap({ $0.shell.allTabs }) {
            guard let web = tab.webView, web.responds(to: pidSelector) else { continue }
            typealias Pid = @convention(c) (AnyObject, Selector) -> pid_t
            let pid = unsafeBitCast(web.method(for: pidSelector), to: Pid.self)(web, pidSelector)
            if pid > 0 { pages.append((pid, tab)) }
        }
        let pids = pages.map(\.pid)
        looked = pages.map { ($0.pid, Weak($0.tab)) }
        let limit = ceiling
        queue.async {
            var over: [pid_t: UInt64] = [:]
            var made: [pid_t: String] = [:]
            // What was said of a process that has ended is dropped: macOS gives its number to a later one.
            described = described.filter { pids.contains($0.key) }
            for pid in Set(pids) {
                var usage = rusage_info_v4()
                let result = withUnsafeMutablePointer(to: &usage) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
                }
                if result == 0, usage.ri_phys_footprint > limit {
                    over[pid] = usage.ri_phys_footprint
                    made[pid] = breakdown(pid)
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for (pid, bytes) in over {
                        for page in looked where page.pid == pid {
                            guard let tab = page.tab.value else { continue }
                            // A video playing or the page in front gets twice the room: YouTube in full screen was
                            // measured at a 1.7 GB peak, and a page someone is watching is not a runaway one.
                            let watched = tab.isPlayingAudio || (tab.host as? BrowserWindow)?.shell.selected === tab
                            if watched, bytes < ceiling * 2 { continue }
                            stop(tab, bytes: bytes, made: made[pid] ?? "")
                        }
                    }
                    schedule()
                }
            }
        }
    }

    /// What each page past the ceiling was made of (the JavaScript heap, WebKit's own, graphics), by macOS's `footprint`,
    /// asked once per process: a page ended for its memory otherwise leaves only a number to go on.
    nonisolated(unsafe) private static var described: [pid_t: String] = [:]

    /// Called on `queue` alone.
    nonisolated private static func breakdown(_ pid: pid_t) -> String {
        if let known = described[pid] { return known }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/footprint")
        process.arguments = ["-p", "\(pid)"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let running = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 6) { if running.isRunning { running.terminate() } }
        let said = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile().prefix(12_000), as: UTF8.self)
        described[pid] = said
        return said
    }

    /// memory-report.txt beside the session, newest first, kept under 100 KB. On this Mac only.
    private static func report(_ tab: Tab, _ web: WKWebView, _ bytes: UInt64, _ made: String) {
        let file = Store.folder.appendingPathComponent("memory-report.txt")
        let head = "\(ISO8601DateFormatter().string(from: Date())) \(web.url?.host ?? "?"): \(bytes >> 20) MB, the agent watching: \(tab.agentWatched), on screen: \(tab.isOnScreen)\n"
        let old = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try? String((head + made + "\n" + old).prefix(100_000)).write(to: file, atomically: true, encoding: .utf8)
    }

    private static func stop(_ tab: Tab, bytes: UInt64, made: String) {
        guard let web = tab.webView else { return }
        report(tab, web, bytes, made)
        Trail.noteCounted("memory.stop", ["page_mb": Int(bytes >> 20), "frozen_tab": tab.isFrozen, "shown": tab.isOnScreen])
        if tab.isFrozen {
            Debug.log("memory", "\(tab.name): \(bytes >> 20) MB, past the ceiling of \(ceiling >> 20) MB; frozen page unloaded")
            tab.lostWhileFrozen()
            return
        }
        let kill = NSSelectorFromString("_killWebContentProcessAndResetState")
        guard web.responds(to: kill) else { return }
        Debug.log("memory", "\(tab.name): \(bytes >> 20) MB, past the ceiling of \(ceiling >> 20) MB; its page ended")
        tab.stoppedForMemory = bytes
        web.perform(kill)
    }
}

/// Where the main thread stopped for a second or more, written down in stalls.log beside the session, in every build:
/// "it froze" becomes a time and a length to look for (yab, Watchdog.swift). A timer on a queue of its own asks the
/// main thread for a moment twice a second, and only while Backlight is the app in front, where a stall is felt.
nonisolated enum Watchdog {
    private static let queue = DispatchQueue(label: "backlight.watchdog", qos: .utility)
    nonisolated(unsafe) private static var timer: (any DispatchSourceTimer)?
    nonisolated(unsafe) private static var asked: Date?
    nonisolated(unsafe) private static var stalledSince: Date?
    private static let file = Store.folder.appendingPathComponent("stalls.log")

    @MainActor static func start() {
        let center = NotificationCenter.default
        center.watch(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            queue.async { run(true) }
        }
        center.watch(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            queue.async { run(false) }
        }
        if NSApp.isActive { queue.async { run(true) } }
    }

    private static func run(_ on: Bool) {
        if let old = timer { old.cancel(); Hooks.release(old) }
        timer = nil
        asked = nil
        stalledSince = nil
        guard on else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + 0.5, repeating: 0.5, leeway: .milliseconds(100))
        source.setEventHandler { tick() }
        source.resume()
        Hooks.keep(source)
        timer = source
    }

    private static func tick() {
        let now = Date()
        if let asked {
            // Still not answered: stalled since it was asked.
            if stalledSince == nil, now.timeIntervalSince(asked) >= 1 { stalledSince = asked }
            return
        }
        asked = now
        DispatchQueue.main.async {
            let answered = Date()
            queue.async {
                if let since = stalledSince { write(since, answered.timeIntervalSince(since)) }
                stalledSince = nil
                Watchdog.asked = nil
            }
        }
    }

    private static func write(_ since: Date, _ seconds: TimeInterval) {
        Trail.note("stall", ["s": Trail.tenths(seconds)])
        let line = "\(ISO8601DateFormatter().string(from: since)) the main thread stopped for \(String(format: "%.1f", seconds)) s\n"
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            if (try? handle.seekToEnd()) ?? 0 > 1 << 20 { return }
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: file)
        }
    }
}

/// Pages out of sight load a few at a time.
///
/// A page loading runs its scripts on a processor of its own, and links opened behind the one you read (⌘-click a run
/// of search results) had each page wanting a whole processor, more than the Mac has: the window's own thread then
/// waited its turn with them (Search measured a step of 35 ms taking 280 ms, LoadTurns.swift there). So a page opened
/// behind starts loading only while fewer than half as many as the Mac has processors are; the rest wait, in the order
/// they were asked for. A page in sight never waits, and one brought into sight while waiting starts at once. A turn
/// ends as its page stops loading, or after two seconds if it never started, or twenty whatever it is doing.
@MainActor
enum LoadTurns {
    static let at = max(2, ProcessInfo.processInfo.activeProcessorCount / 2)
    private static var running = 0
    private static var waiting: [(tab: () -> Tab?, start: () -> Void)] = []

    static func ask(_ tab: Tab, _ start: @escaping () -> Void) {
        if running < at { return run(tab, start) }
        tab.waitingTurn = start
        waiting.append(({ [weak tab] in tab }, start))
    }

    /// The tab is being shown: if it waits its turn, it goes now.
    static func now(_ tab: Tab) {
        guard let start = tab.waitingTurn else { return }
        tab.waitingTurn = nil
        waiting.removeAll { $0.tab() === tab }
        start()
    }

    private static func run(_ tab: Tab, _ start: @escaping () -> Void) {
        running += 1
        start()
        Task { [weak tab] in
            await tab?.beginning(atMost: 2)
            await tab?.settled(atMost: 20)
            running -= 1
            next()
        }
    }

    private static func next() {
        while running < at, !waiting.isEmpty {
            let (tab, start) = waiting.removeFirst()
            guard let tab = tab(), tab.waitingTurn != nil else { continue }
            tab.waitingTurn = nil
            run(tab, start)
        }
    }
}
