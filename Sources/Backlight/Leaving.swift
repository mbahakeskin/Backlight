import AppKit
import WebKit

// Quitting, closing a window and closing a group ask the pages first, as closing one tab does (BrowserWindow.closeAsking):
// each page's beforeunload is asked, all of them at once, and those that hold something not saved are named in one
// question. Before, only a link, a reload or closing the one tab asked, and ⌘Q took a half-written form without a word.
//
// A page with nothing to say costs nothing: WebKit's `_tryClose` answers at once for one with no beforeunload. A frozen
// page can't answer; it is woken and asked only if something was typed in it (known from before it was frozen).
@MainActor
enum Leaving {
    /// How long the pages have.
    private static let patience = 1.2

    /// One asking, from the pages to the person's answer.
    private final class Request {
        var waiting: Set<ObjectIdentifier> = []
        var unsaved: [Tab] = []
        var then: (([Tab]) -> Void)?
        /// Its question, up over a window.
        var question: (alert: NSAlert, host: NSWindow)?

        func settle(_ tab: Tab) {
            waiting.remove(ObjectIdentifier(tab))
            if waiting.isEmpty { finish() }
        }

        /// Every page has answered, or the time is up.
        func finish() {
            guard let then else { return }
            self.then = nil
            then(unsaved)
        }
    }
    private static var request: Request?

    /// Pages asked that have not got through their beforeunload yet, by the asking they were last in: what they answer is
    /// for here, also when it comes after the time was up.
    private static let asked = NSMapTable<Tab, NSNumber>.weakToStrongObjects()
    private static var round = 0

    /// Asks `tabs`, and tells which have something not saved. At once, before this returns, if none has to be waited for.
    private static func ask(_ tabs: [Tab], then: @escaping ([Tab]) -> Void) -> Request {
        let tryClose = NSSelectorFromString("_tryClose")
        typealias Try = @convention(c) (AnyObject, Selector) -> Bool
        let new = Request()
        request = new
        round += 1
        for tab in tabs {
            // Its question is up already.
            if tab.leaveAsked == .asking { new.unsaved.append(tab); continue }
            tab.leaveAsked = nil
            guard let web = tab.webView, !tab.isUnloaded, web.responds(to: tryClose), !(tab.isFrozen && !tab.hasTypedInput) else { continue }
            if tab.isFrozen { Freeze.thaw(tab) }
            // Gone while it was frozen: there is no page to ask.
            guard tab.webView === web, !tab.isFrozen else { continue }
            asked.setObject(NSNumber(value: round), forKey: tab)
            new.waiting.insert(ObjectIdentifier(tab))
            if unsafeBitCast(web.method(for: tryClose), to: Try.self)(web, tryClose) {
                asked.removeObject(forKey: tab)
                new.waiting.remove(ObjectIdentifier(tab))
            }
        }
        guard !new.waiting.isEmpty else { then(new.unsaved); return new }
        new.then = then
        Timer.once(after: patience) { new.finish() }
        return new
    }

    /// Decided, or given up for another one.
    private static func end(_ one: Request) {
        one.then = nil
        one.unsaved = []
        if request === one { request = nil }
    }

    /// The page asked to stay (Tab, as WebKit's delegate); false if nobody here was asking it.
    static func refused(_ tab: Tab) -> Bool {
        guard asked.object(forKey: tab) != nil else { return false }
        asked.removeObject(forKey: tab)
        guard let request, request.waiting.contains(ObjectIdentifier(tab)) else { return true }
        request.unsaved.append(tab)
        request.settle(tab)
        return true
    }

    /// WebKit says the page may go; false if nobody here was asking it.
    static func agreed(_ tab: Tab) -> Bool {
        guard let which = asked.object(forKey: tab) else { return false }
        let one = request
        heardOut(tab) {
            guard asked.object(forKey: tab) == which else { return }
            asked.removeObject(forKey: tab)
            one?.settle(tab)
        }
        return true
    }

    /// Runs `then` once the page has got through its beforeunload. WebKit gives a page 50 ms and then says it may go, so a
    /// busy one was taken for one with nothing to say, and its question came after it was gone. A script sent after the
    /// question is run after it.
    static func heardOut(_ tab: Tab, then: @escaping () -> Void) {
        guard let web = tab.webView, !tab.isFrozen else { return then() }
        web.evaluateJavaScript("0", in: nil, in: .defaultClient) { _ in MainActor.assumeIsolated(then) }
    }

    // MARK: - the three that ask

    /// Whether the app may quit: `answer` is called once, now or later.
    static func quit(_ answer: @escaping (Bool) -> Void) {
        // A window or a group was being closed: that is given up, its question with it, and all the pages are asked.
        if let old = request {
            end(old)
            if let question = old.question { question.host.endSheet(question.alert.window, returnCode: .cancel) }
        }
        _ = ask(Windows.all.flatMap { $0.shell.allTabs }) { unsaved in
            guard let one = request else { return answer(true) }
            guard !unsaved.isEmpty else { end(one); return answer(true) }
            Trail.noteCounted("quit.unsaved", ["pages": unsaved.count])
            let alert = question("Quit Backlight?", unsaved, leave: "Quit Anyway")
            NSApp.activate()
            let leave = alert.runModal() == .alertSecondButtonReturn
            end(one)
            if !leave { show(unsaved) }
            answer(leave)
        }
    }

    /// Whether `window` may close now. False when its pages have to be waited for or the person asked: it is closed later,
    /// if they say so.
    static func mayClose(_ window: BrowserWindow) -> Bool {
        close(window.shell.allTabs, in: window, asking: "Close this window?") { window.window?.close() }
    }

    /// Runs `close` once the pages of `tabs` have nothing to say or the person says so. True, and it was not run, if that
    /// is already so.
    static func close(_ tabs: [Tab], in window: BrowserWindow, asking: String, _ close: @escaping () -> Void) -> Bool {
        // Being asked already (pressed twice), or a question of its own is up.
        guard request == nil, let host = window.window, host.attachedSheet == nil else { return false }
        var atOnce = true, may = false
        _ = ask(tabs) { unsaved in
            guard let one = request else { return }
            guard !unsaved.isEmpty else {
                end(one)
                if atOnce { may = true } else { close() }
                return
            }
            let alert = question(asking, unsaved, leave: "Close Anyway")
            one.question = (alert, host)
            alert.beginSheetModal(for: host) { response in
                guard request === one else { return }
                end(one)
                if response == .alertSecondButtonReturn { close() } else { show(unsaved) }
            }
        }
        atOnce = false
        return may
    }

    private static func question(_ title: String, _ tabs: [Tab], leave: String) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = words(tabs.map { $0.url?.host() ?? $0.name })
        // Stay is the default: Return keeps what was typed.
        alert.addButton(withTitle: "Stay")
        alert.addButton(withTitle: leave)
        return alert
    }

    private static func words(_ sites: [String]) -> String {
        let named = NSOrderedSet(array: sites).array.compactMap { $0 as? String }
        let some = named.prefix(3).joined(separator: ", ") + (named.count > 3 ? " and \(named.count - 3) more" : "")
        return sites.count == 1 ? "\(some) may not have saved what you changed."
            : "\(sites.count) pages may not have saved what you changed: \(some)."
    }

    /// Stayed: the first page that holds something is put in front.
    private static func show(_ tabs: [Tab]) {
        guard let tab = tabs.first, let window = tab.host as? BrowserWindow, !window.shows(tab) else { return }
        window.show(tab)
    }
}
