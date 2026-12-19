import Foundation
import WebKit

// Cookies with no expiry ("session cookies") kept across a relaunch, as Chrome and Safari keep them when they bring
// the tabs back. WebKit holds them only in its network process, so they went with it at every quit: the tabs came
// back and the sites that keep a sign-in that way (many banks, school and work sign-ins, some of Google's) were
// signed out (measured: a `sess=1` cookie with no expiry was gone after a relaunch, `keep=1` with Max-Age stayed).
//
// Each profile's session cookies (never a private tab's) are written to session-cookies.plist, readable only by
// this user, a few seconds after they change and at quit, and are put back at launch before any page loads. Clearing
// cookies, a profile's data or a site's empties them here too, since the next write follows the store.
@MainActor
enum SessionCookies {
    private static let file = Store.folder.appendingPathComponent("session-cookies.plist")
    private static var observers: [Watcher] = []
    private static var pending: DispatchWorkItem?

    private final class Watcher: NSObject, WKHTTPCookieStoreObserver {
        func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
            SessionCookies.soon()
        }
    }

    /// The stores to keep, by profile id ("main" for the main one, whose id is made afresh at each launch until
    /// there is a second profile to write down).
    private static func stores() -> [(String, WKWebsiteDataStore)] {
        Profiles.shared.list.map { ($0.isMain ? "main" : $0.id.uuidString, $0.dataStore ?? .default()) }
    }

    /// Puts the saved cookies back, then calls `done`; watches the stores from then on.
    static func restore(then done: @escaping () -> Void) {
        let started = Date()
        let saved = (NSDictionary(contentsOf: file) as? [String: [[String: Any]]]) ?? [:]
        let group = DispatchGroup()
        var count = 0
        for (id, store) in stores() {
            let cookies = (saved[id] ?? []).compactMap { properties -> HTTPCookie? in
                var keys: [HTTPCookiePropertyKey: Any] = [:]
                for (key, value) in properties { keys[HTTPCookiePropertyKey(key)] = value }
                return HTTPCookie(properties: keys)
            }
            guard !cookies.isEmpty else { continue }
            count += cookies.count
            group.enter()
            // One call for a store's cookies (macOS 26's `setCookies`), not one round trip to WebKit's process for each.
            store.httpCookieStore.setCookies(cookies) { group.leave() }
        }
        group.notify(queue: .main) {
            MainActor.assumeIsolated {
                Debug.log("cookies", "put back \(count) session cookies in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                watch()
                done()
            }
        }
    }

    /// For an update (Handover): the cookies are in the stores already; the watching passes from one core to the next.
    static func retire() {
        pending?.cancel()
        pending = nil
        for (_, store) in stores() { observers.forEach { store.httpCookieStore.remove($0) } }
        observers = []
    }

    static func takeOver() {
        watch()
        soon()
    }

    private static func watch() {
        for (_, store) in stores() {
            let watcher = Watcher()
            store.httpCookieStore.add(watcher)
            observers.append(watcher)
        }
    }

    /// A write a few seconds after the last change (sites set cookies in bursts).
    static func soon() {
        pending?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { save {} } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    /// Writes every profile's session cookies, then calls `done`.
    static func save(then done: @escaping () -> Void) {
        pending?.cancel()
        pending = nil
        let all = stores()
        var result: [String: [[String: Any]]] = [:]
        var left = all.count
        guard left > 0 else { return done() }
        for (id, store) in all {
            store.httpCookieStore.getAllCookies { cookies in
                MainActor.assumeIsolated {
                    let kept = cookies.filter(\.isSessionOnly).compactMap { cookie -> [String: Any]? in
                        guard let properties = cookie.properties else { return nil }
                        var plain: [String: Any] = [:]
                        for (key, value) in properties { plain[key.rawValue] = value }
                        return plain
                    }
                    if !kept.isEmpty { result[id] = kept }
                    left -= 1
                    if left == 0 { write(result); done() }
                }
            }
        }
    }

    private static func write(_ result: [String: [[String: Any]]]) {
        if result.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: result, format: .binary, options: 0) else { return }
        try? FileManager.default.createDirectory(at: Store.folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
