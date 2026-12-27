import AppKit
import Carbon.HIToolbox
import QuartzCore
import WebKit

// What a core ties itself to the app with, written down as it is tied: an update takes the core out of service while
// the app runs (Handover.swift), and whatever still called into it would go on acting beside the new one. So every
// observer, event monitor, timer, dispatch source, display link and replaced method is made through here, and
// `retire` undoes them all. A new one made any other way is one too many.

/// Set once this core has handed over: nothing of it writes to disk from then on.
enum Retired {
    nonisolated(unsafe) static var now = false
}

@MainActor
enum Hooks {
    private static var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    private static var monitors: [ObjectIdentifier: Any] = [:]
    private static let timers = NSHashTable<Timer>.weakObjects()
    private static let links = NSHashTable<CADisplayLink>.weakObjects()
    nonisolated(unsafe) private static var sources: [any DispatchSourceProtocol] = []
    /// `sources` is added to from the watchdog's own queue and the main thread alike.
    private nonisolated static let sourcesLock = NSLock()
    private static var undo: [() -> Void] = []

    static func observer(_ token: any NSObjectProtocol, on center: NotificationCenter) {
        observers.append((center, token))
    }

    /// An observer taken off by whoever made it: no longer written down, so a popover opened a thousand times does
    /// not leave a thousand closures here until the core retires.
    static func forget(_ token: any NSObjectProtocol) {
        if let at = observers.firstIndex(where: { $0.token === token }) {
            observers[at].center.removeObserver(token)
            observers.remove(at: at)
        } else {
            NotificationCenter.default.removeObserver(token)
        }
    }

    static func monitor(_ token: Any?) -> Any? {
        if let token { monitors[ObjectIdentifier(token as AnyObject)] = token }
        return token
    }

    /// Taken off once only: AppKit does not bear a monitor removed twice.
    static func unmonitor(_ token: Any) {
        if monitors.removeValue(forKey: ObjectIdentifier(token as AnyObject)) != nil { NSEvent.removeMonitor(token) }
    }

    @discardableResult
    static func keep(_ timer: Timer) -> Timer {
        timers.add(timer)
        return timer
    }

    @discardableResult
    static func keep(_ link: CADisplayLink) -> CADisplayLink {
        links.add(link)
        return link
    }

    /// Made and kept on the main thread, from code that is not marked so (Watchdog).
    nonisolated static func keep(_ source: any DispatchSourceProtocol) {
        sourcesLock.lock(); defer { sourcesLock.unlock() }
        sources.append(source)
    }

    /// A source cancelled by whoever made it: not kept for a retirement that has nothing left to cancel.
    nonisolated static func release(_ source: any DispatchSourceProtocol) {
        sourcesLock.lock(); defer { sourcesLock.unlock() }
        sources.removeAll { $0 === source }
    }

    /// Anything else: run when the core is retired, the last added first.
    static func onRetire(_ block: @escaping () -> Void) { undo.append(block) }

    /// A method's body replaced, and put back when the core is retired: the next core wraps WebKit's own, not this
    /// core's wrapper of it.
    static func replace(_ method: Method, with block: Any) {
        let original = method_setImplementation(method, imp_implementationWithBlock(block))
        onRetire { method_setImplementation(method, original) }
    }

    static func retire() {
        for block in undo.reversed() { block() }
        undo = []
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        for token in monitors.values { NSEvent.removeMonitor(token) }
        monitors = [:]
        for timer in timers.allObjects { timer.invalidate() }
        for link in links.allObjects { link.invalidate() }
        sourcesLock.lock()
        let all = sources
        sources = []
        sourcesLock.unlock()
        for source in all { source.cancel() }
    }
}

extension NotificationCenter {
    /// Takes off an observer made with `watch`, and forgets it in Hooks.
    func unwatch(_ token: any NSObjectProtocol) {
        if Thread.isMainThread { MainActor.assumeIsolated { Hooks.forget(token) } } else { removeObserver(token) }
    }

    /// `addObserver(forName:…)`, written down (Hooks).
    @discardableResult
    func watch(forName name: NSNotification.Name?, object: Any?, queue: OperationQueue?,
               using block: @escaping @Sendable (Notification) -> Void) -> any NSObjectProtocol {
        let token = addObserver(forName: name, object: object, queue: queue, using: block)
        nonisolated(unsafe) let made = token
        let center = self
        if Thread.isMainThread { MainActor.assumeIsolated { Hooks.observer(made, on: center) } }
        return token
    }
}

extension NSEvent {
    static func watchLocal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) -> Any? {
        Hooks.monitor(addLocalMonitorForEvents(matching: mask, handler: handler))
    }

    static func watchGlobal(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> Void) -> Any? {
        Hooks.monitor(addGlobalMonitorForEvents(matching: mask, handler: handler))
    }
}

extension Timer {
    static func kept(withTimeInterval interval: TimeInterval, repeats: Bool, block: @escaping @Sendable (Timer) -> Void) -> Timer {
        let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: repeats, block: block)
        if Thread.isMainThread { MainActor.assumeIsolated { _ = Hooks.keep(timer) } }
        return timer
    }

    /// Runs `block` later, also while the app waits to quit. The main queue does not: where the quit was asked for from it
    /// (an update going in), it stands still until the quit is answered, and a page that hung held that up for as long.
    @MainActor static func once(after seconds: TimeInterval, _ block: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(block) }
        RunLoop.main.add(Hooks.keep(timer), forMode: .common)
    }
}

extension NSWindow {
    func keptLink(target: Any, selector: Selector) -> CADisplayLink { Hooks.keep(displayLink(target: target, selector: selector)) }
}

extension NSView {
    func keptLink(target: Any, selector: Selector) -> CADisplayLink { Hooks.keep(displayLink(target: target, selector: selector)) }
}

extension NSScreen {
    func keptLink(target: Any, selector: Selector) -> CADisplayLink { Hooks.keep(displayLink(target: target, selector: selector)) }
}

extension WKUserContentController {
    nonisolated(unsafe) private static var ownKey: UInt8 = 0

    /// A script of Backlight's, written down on the controller: an update takes this core's out and leaves an
    /// extension's where they are (WebKit's scripts for them are in the same list).
    func addOwn(_ script: WKUserScript) {
        let own = objc_getAssociatedObject(self, &Self.ownKey) as? NSMutableArray ?? NSMutableArray()
        own.add(script)
        objc_setAssociatedObject(self, &Self.ownKey, own, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        addUserScript(script)
    }

    var hasOwn: Bool { objc_getAssociatedObject(self, &Self.ownKey) != nil }

    /// One of its own taken out, and out of the list too: a script that is not in the page's way any more must not be
    /// held (with its source, kilobytes of it) for as long as the tab lives.
    func removeOwn(_ script: WKUserScript) {
        let remove = NSSelectorFromString("_removeUserScript:")
        if responds(to: remove) { _ = perform(remove, with: script) }
        (objc_getAssociatedObject(self, &Self.ownKey) as? NSMutableArray)?.remove(script)
    }

    /// After a whole world's scripts were taken out: what is no longer on the controller is no longer held.
    func forgetRemovedOwn() {
        guard let own = objc_getAssociatedObject(self, &Self.ownKey) as? NSMutableArray, own.count > 0 else { return }
        let there = Set(userScripts.map(ObjectIdentifier.init))
        own.filter { !there.contains(ObjectIdentifier($0 as AnyObject)) }.forEach { own.remove($0) }
    }

    /// Everything this core put on it: its scripts and message handlers (an extension has no handlers there).
    /// Pages that are up keep what was already run in them, and reach the next core's handlers by the same names.
    func removeOwn() {
        let remove = NSSelectorFromString("_removeUserScript:")
        if let own = objc_getAssociatedObject(self, &Self.ownKey) as? NSMutableArray, responds(to: remove) {
            let there = Set(userScripts.map(ObjectIdentifier.init))
            for case let script as WKUserScript in own where there.contains(ObjectIdentifier(script)) { _ = perform(remove, with: script) }
        }
        objc_setAssociatedObject(self, &Self.ownKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        removeAllScriptMessageHandlers()
    }
}
