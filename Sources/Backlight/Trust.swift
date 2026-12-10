import AppKit
import CryptoKit
import SecurityInterface
import WebKit

// What a server asks of the browser before it answers: who you are, and whether its certificate will do.
//
// Backlight answered none of it, so WebKit's defaults stood: a router's or a staging server's own sign-in (HTTP
// Basic or Digest) was a 401 page with no way in, a server that wants a certificate from you (a company's or an
// office's sign-in) got none, and a page with a certificate the Mac doesn't trust (a NAS's own, a server you set up)
// could not be opened at all.
//
// - A sign-in is asked for in a sheet over the page; it is kept for this run, or, with "Remember", in the keychain by
//   WebKit's own credential storage.
// - A certificate of yours is picked in macOS's own panel from the identities in the keychain, and the pick is kept
//   for that server for this run.
// - A certificate the Mac doesn't trust leaves the error page, which now says why and offers "Visit Anyway…". That
//   shows the certificate and, on a yes, trusts exactly it, for exactly that host and port, for 30 days: another
//   certificate there (a renewal, or someone in between) is asked about again, and the pardon runs out rather than
//   living for good (yab's CertificateExceptions). An agent working with nothing asked is never offered it.
enum Trust {
    struct Exception: Codable {
        var place: String
        var sha256: String
        var until: Date
    }

    private static let key = "certificates.exceptions"
    private static let lasting: TimeInterval = 30 * 24 * 3600

    private static var exceptions: [Exception] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key),
                  let list = try? JSONDecoder().decode([Exception].self, from: data) else { return [] }
            return list.filter { $0.until > Date() }
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    /// The last certificate seen at each place (the latest 64 places), for the error page's "Visit Anyway…" to
    /// show and pardon when WebKit refused it.
    @MainActor static var refused: [String: SecTrust] = [:]
    @MainActor private static var order: [String] = []

    @MainActor private static func keep(_ trust: SecTrust, for place: String) {
        if refused.updateValue(trust, forKey: place) == nil {
            order.append(place)
            if order.count > 64 { refused[order.removeFirst()] = nil }
        }
    }
    /// Identities picked for a server, for this run.
    @MainActor private static var picked: [String: SecIdentity] = [:]

    static func place(_ space: URLProtectionSpace) -> String { "\(space.host.lowercased()):\(space.port)" }
    static func place(_ url: URL) -> String { "\(url.host()?.lowercased() ?? ""):\(url.port ?? (url.scheme == "http" ? 80 : 443))" }

    static func leaf(_ trust: SecTrust) -> SecCertificate? {
        (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
    }

    static func fingerprint(_ certificate: SecCertificate) -> String {
        SHA256.hash(data: SecCertificateCopyData(certificate) as Data).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// The answer to a challenge, given to `completion`.
    @MainActor
    static func answer(_ challenge: URLAuthenticationChallenge, in tab: Tab, web: WKWebView,
                       completion: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            // No evaluation here: WebKit's network process evaluates the certificate itself on default handling, and
            // this runs on the main thread for every connection a page opens (3 ms each, up to 240 ms when the check
            // reaches the network; measured on 47 connections to 25 sites). Only a pardoned certificate is looked
            // at, by its fingerprint (microseconds), and each place's last certificate is kept for "Visit Anyway…".
            guard let trust = space.serverTrust else { return completion(.performDefaultHandling, nil) }
            let where_ = place(space)
            let pardons = exceptions.filter { $0.place == where_ }
            if !pardons.isEmpty, let leaf = leaf(trust), pardons.contains(where: { $0.sha256 == fingerprint(leaf) }) {
                return completion(.useCredential, URLCredential(trust: trust))
            }
            keep(trust, for: where_)
            completion(.performDefaultHandling, nil)
        case NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM:
            if challenge.previousFailureCount == 0, let known = challenge.proposedCredential, known.hasPassword {
                return completion(.useCredential, known)
            }
            if tab.agentUnasked { return completion(.cancelAuthenticationChallenge, nil) }
            askSignIn(challenge, over: web, completion: completion)
        case NSURLAuthenticationMethodClientCertificate:
            if tab.agentUnasked { return completion(.performDefaultHandling, nil) }
            pickIdentity(challenge, over: web, completion: completion)
        default:
            completion(.performDefaultHandling, nil)
        }
    }

    @MainActor
    private static func askSignIn(_ challenge: URLAuthenticationChallenge, over web: WKWebView,
                                  completion: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let alert = NSAlert()
        alert.messageText = "Sign in to \(space.host)"
        var said = space.realm.map { "The server says: “\($0)”." } ?? ""
        if challenge.previousFailureCount > 0 { said = "That name or password didn't work. " + said }
        if !space.receivesCredentialSecurely { said += (said.isEmpty ? "" : "\n") + "This connection isn't private: what you type can be read on the way." }
        alert.informativeText = said
        let name = NSTextField(frame: NSRect(x: 0, y: 56, width: 260, height: 24))
        name.placeholderString = "Name"
        name.stringValue = challenge.proposedCredential?.user ?? ""
        let password = NSSecureTextField(frame: NSRect(x: 0, y: 26, width: 260, height: 24))
        password.placeholderString = "Password"
        let remember = NSButton(checkboxWithTitle: "Remember in my keychain", target: nil, action: nil)
        remember.frame = NSRect(x: 0, y: 0, width: 260, height: 20)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 82))
        [name, password, remember].forEach(box.addSubview)
        alert.accessoryView = box
        alert.addButton(withTitle: "Sign In")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name.stringValue.isEmpty ? name : password
        Dialogs.show(alert, over: web) { answer in
            guard answer == .alertFirstButtonReturn else { return completion(.cancelAuthenticationChallenge, nil) }
            let credential = URLCredential(user: name.stringValue, password: password.stringValue,
                                           persistence: remember.state == .on ? .permanent : .forSession)
            completion(.useCredential, credential)
        }
    }

    @MainActor
    private static func pickIdentity(_ challenge: URLAuthenticationChallenge, over web: WKWebView,
                                     completion: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let where_ = place(challenge.protectionSpace)
        if let identity = picked[where_] {
            return completion(.useCredential, URLCredential(identity: identity, certificates: nil, persistence: .forSession))
        }
        let query: [String: Any] = [kSecClass as String: kSecClassIdentity, kSecMatchLimit as String: kSecMatchLimitAll,
                                    kSecReturnRef as String: true]
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
              let identities = found as? [SecIdentity], !identities.isEmpty,
              web.window != nil else { return completion(.performDefaultHandling, nil) }
        // macOS's own chooser, after this delegate call has returned.
        DispatchQueue.main.async {
            let panel = SFChooseIdentityPanel.shared()!
            panel.setAlternateButtonTitle("Cancel")
            let answer = panel.runModal(forIdentities: identities, message: "\(challenge.protectionSpace.host) asks which certificate is yours.")
            guard answer == NSApplication.ModalResponse.OK.rawValue, let identity = panel.identity()?.takeUnretainedValue() else {
                return completion(.performDefaultHandling, nil)
            }
            picked[where_] = identity
            completion(.useCredential, URLCredential(identity: identity, certificates: nil, persistence: .forSession))
        }
    }

    /// "Visit Anyway…" on the error page of a refused certificate: the certificate shown, and on a yes, trusted for
    /// this place for 30 days and the page loaded again.
    @MainActor
    static func offer(_ url: URL, in tab: Tab, web: WKWebView) {
        guard !tab.agentUnasked, let trust = refused[place(url)], let leaf = leaf(trust) else { return }
        var error: CFError?
        _ = SecTrustEvaluateWithError(trust, &error)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Visit \(url.host() ?? "this site") anyway?"
        let summary = SecCertificateCopySubjectSummary(leaf) as String? ?? "?"
        alert.informativeText = """
        The Mac doesn't trust this site's certificate\(error.map { ": " + (CFErrorCopyDescription($0) as String) } ?? ".")

        Someone between you and the site could be reading or changing what is sent. Go on only for a device or server you know, such as your router or your own server.

        Certificate: \(summary)
        SHA-256: \(fingerprint(leaf))

        Backlight will trust exactly this certificate at \(place(url)) for 30 days.
        """
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Visit Anyway")
        Dialogs.show(alert, over: web) { answer in
            guard answer == .alertSecondButtonReturn else { return }
            var list = exceptions.filter { $0.place != place(url) }
            list.append(Exception(place: place(url), sha256: fingerprint(leaf), until: Date().addingTimeInterval(lasting)))
            exceptions = list
            refused[place(url)] = nil
            order.removeAll { $0 == place(url) }
            web.load(URLRequest(url: url))
        }
    }

    /// Whether the error is a certificate the Mac doesn't trust.
    static func isCertificate(_ error: NSError) -> Bool {
        error.domain == NSURLErrorDomain && [NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
                                             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid].contains(error.code)
    }

    /// The scheme of the error page's "Visit Anyway…" link.
    static let visitScheme = "backlight-visit-anyway"
}
