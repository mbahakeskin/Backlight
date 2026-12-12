import AppKit
import WebKit

// A tab's icon: the page's own <link rel=icon>, else /favicon.ico. Fetched
// without cookies, kept in memory by address (the last 512).
//
// The page's links are tried best first until one gives a picture with
// something in it. SVGs come last: AppKit draws a page's SVG icon blank when
// it leans on the page's own styles (chatgpt.com's, measured: 32 × 32 pixels,
// every one transparent), and a PNG beside it is always better than that.
//
// Only asking the page for its links and handing the tab its icon happen on
// the main thread. Fetching, decoding, measuring and drawing happen away from
// it, and the icon kept is a bitmap at twice the size shown: decoded and
// measured on the main thread, and kept as the vector an SVG is, it was drawn
// again by CoreSVG at every redraw of the sidebar (7,266 SVG attributes and
// 5,793 path commands held, 2026-11-28).
enum Favicons {
    /// Kept icons, the most recently used last.
    private static var cache: [URL: NSImage] = [:]
    static func forget() { cache = [:] }
    private static var used: [URL] = []
    private static let limit = 512
    private nonisolated static let session = URLSession(configuration: .ephemeral)
    /// The same, through the proxy of Settings › Privacy when there is one.
    private static var proxied: (URLSession, String)?
    private static func currentSession() -> URLSession {
        guard let dictionary = Proxy.dictionary else { return session }
        let key = "\(dictionary)"
        if let (made, was) = proxied, was == key { return made }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = dictionary
        let made = URLSession(configuration: configuration)
        proxied = (made, key)
        return made
    }
    /// The pixels kept: twice the 32 points the sidebar shows them at.
    private nonisolated static let side = 64

    private static let find = """
    (() => {
      const links = [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')];
      const vector = l => /svg/.test(l.type || '') || /\\.svg(\\?|$)/.test(l.href);
      const score = l => { const s = parseInt((l.sizes && l.sizes.value || '').split('x')[0]) || 16; return Math.abs(s - 32) + (vector(l) ? 1000 : 0); };
      links.sort((a, b) => score(a) - score(b));
      const search = document.querySelector('link[rel="search"][type="application/opensearchdescription+xml"]');
      return { icons: links.map(l => l.href).filter(h => h.startsWith('http')), search: search ? search.href : null };
    })()
    """

    static func fetch(for tab: Tab) {
        guard !tab.isFrozen, let web = tab.webView, let page = web.url, ["http", "https"].contains(page.scheme) else { return }
        web.evaluateJavaScript(find) { result, _ in
            let answer = result as? [String: Any]
            // The site's own search, if it says where it is (OpenSearch): offered in Tab › Add This Site's Search.
            tab.offeredSearch = (answer?["search"] as? String).flatMap(URL.init(string:))
            let found = (answer?["icons"] as? [String])?.compactMap(URL.init(string:)) ?? []
            let candidates = found + [URL(string: "/favicon.ico", relativeTo: page)?.absoluteURL].compactMap { $0 }
            if let address = candidates.first(where: { cache[$0] != nil }), let known = cache[address] {
                touch(address)
                tab.icon = known
                return
            }
            // Read here: the appearance is the main thread's to ask.
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let session = currentSession()
            Task {
                for address in candidates {
                    guard let picture = await Task.detached(priority: .utility, operation: { await prepared(from: address, dark: dark, session: session) }).value
                    else { continue }
                    let shown = NSImage(cgImage: picture, size: NSSize(width: 32, height: 32))
                    keep(shown, for: address)
                    if tab.url?.host() == page.host() { tab.icon = shown }
                    return
                }
            }
        }
    }

    private static func keep(_ image: NSImage, for address: URL) {
        cache[address] = image
        touch(address)
        if used.count > limit {
            for gone in used.prefix(used.count - limit) { cache[gone] = nil }
            used.removeFirst(used.count - limit)
        }
    }

    private static func touch(_ address: URL) {
        if let at = used.lastIndex(of: address) { used.remove(at: at) }
        used.append(address)
    }

    /// The icon at `address`, fetched, drawn into a bitmap, and put on a plate if it wouldn't show on the sidebar;
    /// nil when there is none, or nothing in it.
    private nonisolated static func prepared(from address: URL, dark: Bool, session: URLSession) async -> CGImage? {
        guard let (data, response) = try? await session.data(from: address),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let image = NSImage(data: data), image.isValid,
              let drawn = bitmap(image)
        else { return nil }
        let seen = measure(drawn)
        guard seen.covered >= 0.01 else { return nil }
        // An icon that draws dark on a dark sidebar (or light on a light one) and leaves its background clear is put
        // on a plate of the other kind.
        guard seen.covered < 0.9, dark ? seen.light < 0.3 : seen.light > 0.8 else { return drawn }
        return plated(drawn, dark: dark)
    }

    private nonisolated static func context() -> CGContext? {
        CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// The image drawn once into pixels (an SVG included).
    private nonisolated static func bitmap(_ image: NSImage) -> CGImage? {
        guard let context = context() else { return nil }
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            context.interpolationQuality = .high
            context.draw(cgImage, in: rect)
        } else {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
        }
        return context.makeImage()
    }

    /// How much of the picture has anything in it, and how light what it draws is.
    private nonisolated static func measure(_ image: CGImage) -> (covered: Double, light: Double) {
        guard let context = context(), let data = context.data else { return (1, 0.5) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var covered = 0.0, light = 0.0, weight = 0.0
        for index in 0..<side * side {
            let alpha = Double(bytes[index * 4 + 3]) / 255
            guard alpha > 0.05 else { continue }
            covered += 1
            // Premultiplied: undo it to read the colour the icon draws.
            let red = Double(bytes[index * 4]) / 255 / alpha, green = Double(bytes[index * 4 + 1]) / 255 / alpha, blue = Double(bytes[index * 4 + 2]) / 255 / alpha
            light += (0.299 * red + 0.587 * green + 0.114 * blue) * alpha
            weight += alpha
        }
        return (covered / Double(side * side), weight > 0 ? light / weight : 0)
    }

    private nonisolated static func plated(_ image: CGImage, dark: Bool) -> CGImage? {
        guard let context = context() else { return image }
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        context.setFillColor(dark ? CGColor(gray: 0.92, alpha: 1) : CGColor(gray: 0.12, alpha: 1))
        context.addPath(CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil))
        context.fillPath()
        context.interpolationQuality = .high
        context.draw(image, in: rect.insetBy(dx: 8, dy: 8))
        return context.makeImage()
    }

    /// Whether an icon (one kept in a saved session, say) has nothing in it.
    static func isBlank(_ image: NSImage) -> Bool {
        guard let drawn = bitmap(image) else { return false }
        return measure(drawn).covered < 0.01
    }
}
