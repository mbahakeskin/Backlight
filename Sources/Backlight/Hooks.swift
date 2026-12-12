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
    private static var undo: [() -> Void] = []

    static func observer(_ token: any NSObjectProtocol, on center: NotificationCenter) {
        observers.append((center, token))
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
    nonisolated static func keep(_ source: any DispatchSourceProtocol) { sources.append(source) }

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
        for source in sources { source.cancel() }
        sources = []
    }
}

extension NotificationCenter {
    /// `addObserver(forName:…)`, written down (Hooks).
    @discardableResult
    func watch(forName name: NSNotification.Name?, object: Any?, queue: OperationQueue?,
               using block: @escaping @Sendable (Notification) -> Void) -> any NSObjectProtocol {
        let token = addObserver(forName: name, object: object, queue: queue, using: block)
        nonisolated(unsafe) let made = token
        nonisolated(unsafe) let center = self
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
