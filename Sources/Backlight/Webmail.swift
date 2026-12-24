import Foundation

/// Email links written in a webmail (Settings › General › Email links open in): a mailto: link clicked in a page opens
/// that webmail's new message in a tab, the address, subject and text filled in, instead of the Mac's mail app (Search's
/// Webmail). The Mac's app unless another is chosen.
enum Webmail {
    static let key = "mail.webmail"
    enum Kind: String { case app, gmail, outlook }

    static func compose(_ mailto: URL) -> URL? {
        let kind = Kind(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .app
        guard kind != .app, let parts = URLComponents(url: mailto, resolvingAgainstBaseURL: false) else { return nil }
        let fields = Dictionary((parts.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        let to = parts.path
        switch kind {
        case .gmail:
            var out = URLComponents(string: "https://mail.google.com/mail/")!
            out.ask([URLQueryItem(name: "view", value: "cm"), URLQueryItem(name: "fs", value: "1"), URLQueryItem(name: "to", value: to)]
                + ["su": fields["subject"], "body": fields["body"], "cc": fields["cc"], "bcc": fields["bcc"]].compactMap { key, value in
                    value.map { URLQueryItem(name: key, value: $0) }
                })
            return out.url
        case .outlook:
            var out = URLComponents(string: "https://outlook.live.com/mail/0/deeplink/compose")!
            out.ask([URLQueryItem(name: "to", value: to)]
                + ["subject": fields["subject"], "body": fields["body"], "cc": fields["cc"], "bcc": fields["bcc"]].compactMap { key, value in
                    value.map { URLQueryItem(name: key, value: $0) }
                })
            return out.url
        case .app:
            return nil
        }
    }
}
