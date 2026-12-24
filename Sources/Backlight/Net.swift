import Foundation
import Network

/// What Backlight fetches itself (an icon, a picture to copy, a playlist, a translation, an extension): through the proxy
/// of Settings › Privacy when there is one, as pages go. Each place had a session of its own, and all but the icons'
/// went out past the proxy. No cookies are kept or sent but those a request carries by itself.
enum Net {
    private static var made: (session: URLSession, proxy: String)?

    static var session: URLSession {
        let key = Proxy.key
        if let made, made.proxy == key { return made.session }
        // What is under way through the last one ends first.
        made?.session.finishTasksAndInvalidate()
        let session = session { _ in }
        made = (session, key)
        return session
    }

    /// One of its own, for what needs other settings; made again by its owner when `Proxy.key` has changed.
    static func session(cookies: Bool = false, queue: OperationQueue? = nil, _ change: (URLSessionConfiguration) -> Void) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        if !cookies {
            configuration.httpShouldSetCookies = false
            configuration.httpCookieAcceptPolicy = .never
            configuration.httpCookieStorage = nil
        }
        configuration.proxyConfigurations = Proxy.configurations
        change(configuration)
        return URLSession(configuration: configuration, delegate: nil, delegateQueue: queue)
    }
}
