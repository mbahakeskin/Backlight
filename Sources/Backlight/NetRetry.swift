import Foundation
import Network
import WebKit

// A page that couldn't be reached, tried again without being asked.
//
// - A name with no address of its own whose www. name has one (portaldasfinancas.gov.pt, in yab's register): the
//   www. name, once, as Chrome does.
// - A device on this network that answers only https (a router's page, a NAS's): an address typed without a scheme
//   goes to http when it is local (Address.url), and when nothing answers there, https is tried once.
// - The network gone or not yet back (a page opened as the Wi-Fi joins, a name that didn't resolve for a moment):
//   tried again 1, 3 and 8 seconds after the error page shows, and again as soon as the Mac's network comes back,
//   while the tab still shows that page's error (yab's DNSRetry and Search's).
enum NetRetry {
    /// Codes that a moment later may well go another way.
    private static let passing: Set<Int> = [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost,
                                            NSURLErrorCannotFindHost, NSURLErrorTimedOut, NSURLErrorDNSLookupFailed,
                                            NSURLErrorCannotConnectToHost, NSURLErrorDataNotAllowed]
    private static let waits: [Double] = [1, 3, 8]

    /// The address the error page is for: the one asked for, when what was tried instead of it failed too.
    static func asked(_ tab: Tab, failing: URL) -> URL {
        guard let tried = tab.insteadTried, tried == failing, let original = tab.triedInstead else { return failing }
        tab.insteadTried = nil
        return original
    }

    /// Before the error page: true when another address was tried instead.
    static func instead(_ tab: Tab, _ web: WKWebView, failing: URL, _ error: NSError) -> Bool {
        guard error.domain == NSURLErrorDomain, let host = failing.host()?.lowercased(),
              var parts = URLComponents(url: failing, resolvingAgainstBaseURL: false) else { return false }
        if error.code == NSURLErrorCannotFindHost, !host.hasPrefix("www."), !isLocal(host), !isAddress(host),
           host.split(separator: ".").count >= 2, tab.triedInstead != failing {
            parts.host = "www." + host
            guard let www = parts.url else { return false }
            tab.triedInstead = failing
            tab.insteadTried = www
            Debug.log("tab", "\(tab.name): \(host) has no address; trying www.\(host)")
            web.load(URLRequest(url: www))
            return true
        }
        if [NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost].contains(error.code),
           failing.scheme?.lowercased() == "http", isLocal(host) || isAddress(host), tab.triedInstead != failing {
            parts.scheme = "https"
            if parts.port == 80 { parts.port = nil }
            guard let secure = parts.url else { return false }
            tab.triedInstead = failing
            tab.insteadTried = secure
            Debug.log("tab", "\(tab.name): nothing at http://\(host); trying https")
            web.load(URLRequest(url: secure))
            return true
        }
        return false
    }

    /// After the error page: tried again in a moment, a few times, while the tab still shows it.
    static func later(_ tab: Tab, failing: URL, _ error: NSError) {
        guard error.domain == NSURLErrorDomain, passing.contains(error.code) else { tab.retrying = nil; return }
        start()
        let attempt = tab.retrying?.url == failing ? tab.retrying!.attempt + 1 : 0
        guard attempt < waits.count else { return }
        tab.retrying = (failing, attempt)
        DispatchQueue.main.asyncAfter(deadline: .now() + waits[attempt]) { [weak tab] in
            guard let tab, tab.retrying?.url == failing, tab.retrying?.attempt == attempt else { return }
            again(tab)
        }
    }

    static func again(_ tab: Tab) {
        guard let (url, _) = tab.retrying, let web = tab.webView, !tab.isFrozen, !web.isLoading, web.url == url else { return }
        Debug.log("tab", "\(tab.name): trying \(url.host() ?? "it") again")
        web.load(URLRequest(url: url))
    }

    private static var monitor: NWPathMonitor?
    private static var wasUp = true

    private static func start() {
        guard monitor == nil else { return }
        let watch = NWPathMonitor()
        Hooks.onRetire { watch.cancel() }
        watch.pathUpdateHandler = { path in
            let up = path.status == .satisfied
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    defer { wasUp = up }
                    guard up, !wasUp else { return }
                    for tab in Windows.all.flatMap({ $0.shell.allTabs }) where tab.retrying != nil { again(tab) }
                }
            }
        }
        watch.start(queue: DispatchQueue(label: "backlight.network-path"))
        monitor = watch
    }

    static func isLocal(_ host: String) -> Bool {
        host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".test")
            || host.hasSuffix(".lan") || host.hasSuffix(".home.arpa")
    }

    /// An IPv4 address on a private network (or this Mac's).
    static func isAddress(_ host: String) -> Bool {
        // Four numbers and nothing else: "10.0.0.1.example.com" has four too, and is anyone's.
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let parts = labels.compactMap { UInt8($0) }
        guard labels.count == 4, parts.count == 4 else { return false }
        return parts[0] == 10 || parts[0] == 127 || (parts[0] == 192 && parts[1] == 168)
            || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 169 && parts[1] == 254)
    }
}
