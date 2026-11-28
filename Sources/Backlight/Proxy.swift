import Network
import SwiftUI
import WebKit

// Settings › Privacy › Proxy, off unless turned on: an HTTP CONNECT or SOCKS5 proxy that the pages of every profile go
// through (a company's or a school's, one of your own server's, or to leave from another country with only the
// browser), and Backlight's own fetches of icons. The rest of the Mac is untouched (after Search's Proxy).
@MainActor
enum Proxy {
    static let kindKey = "proxy.kind", hostKey = "proxy.host", portKey = "proxy.port"
    enum Kind: String { case off, http, socks }

    private static let stores = NSHashTable<WKWebsiteDataStore>.weakObjects()

    static var configurations: [ProxyConfiguration] {
        let defaults = UserDefaults.standard
        guard let kind = Kind(rawValue: defaults.string(forKey: kindKey) ?? ""), kind != .off,
              let host = defaults.string(forKey: hostKey)?.trimmingCharacters(in: .whitespaces), !host.isEmpty,
              let port = NWEndpoint.Port(rawValue: UInt16(clamping: defaults.integer(forKey: portKey))), port.rawValue > 0
        else { return [] }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        return [kind == .socks ? ProxyConfiguration(socksv5Proxy: endpoint) : ProxyConfiguration(httpCONNECTProxy: endpoint)]
    }

    /// A store pages are made with: given the proxy, and kept up to date with it.
    static func apply(to store: WKWebsiteDataStore) {
        stores.add(store)
        let wanted = configurations
        // An empty list set on a store starts the network process early (Search measured it): only when there is one.
        if !wanted.isEmpty || !store.proxyConfigurations.isEmpty { store.proxyConfigurations = wanted }
    }

    static func changed() {
        for store in stores.allObjects { store.proxyConfigurations = configurations }
    }

    /// For URLSession: the same proxy, as Foundation's dictionary.
    static var dictionary: [AnyHashable: Any]? {
        let defaults = UserDefaults.standard
        guard let kind = Kind(rawValue: defaults.string(forKey: kindKey) ?? ""), kind != .off,
              let host = defaults.string(forKey: hostKey), !host.isEmpty, defaults.integer(forKey: portKey) > 0 else { return nil }
        let port = defaults.integer(forKey: portKey)
        return kind == .socks
            ? [kCFNetworkProxiesSOCKSEnable: 1, kCFNetworkProxiesSOCKSProxy: host, kCFNetworkProxiesSOCKSPort: port]
            : [kCFNetworkProxiesHTTPSEnable: 1, kCFNetworkProxiesHTTPSProxy: host, kCFNetworkProxiesHTTPSPort: port,
               kCFNetworkProxiesHTTPEnable: 1, kCFNetworkProxiesHTTPProxy: host, kCFNetworkProxiesHTTPPort: port]
    }
}

struct ProxySettings: View {
    @AppStorage(Proxy.kindKey) private var kind = Proxy.Kind.off.rawValue
    @AppStorage(Proxy.hostKey) private var host = ""
    @AppStorage(Proxy.portKey) private var port = 0

    var body: some View {
        Section {
            Picker("Proxy", selection: $kind) {
                Text("None").tag(Proxy.Kind.off.rawValue)
                Text("HTTP (CONNECT)").tag(Proxy.Kind.http.rawValue)
                Text("SOCKS5").tag(Proxy.Kind.socks.rawValue)
            }
            if kind != Proxy.Kind.off.rawValue {
                TextField("Server", text: $host, prompt: Text("proxy.example.com"))
                TextField("Port", value: $port, format: .number.grouping(.never), prompt: Text("1080"))
            }
        } footer: {
            Text("Every page goes through it, and the address of every site you open with it: use one you trust. The rest of the Mac is left as it is.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: kind) { _, _ in Proxy.changed() }
        .onChange(of: host) { _, _ in Proxy.changed() }
        .onChange(of: port) { _, _ in Proxy.changed() }
    }
}
