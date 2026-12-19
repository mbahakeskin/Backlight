import AppKit
import CommonCrypto
import SQLite3
import Observation
import SwiftUI
import UniformTypeIdentifiers

// Bookmarks, history and a file of passwords from the browsers already on this
// Mac: Chrome and the ones built on it (Brave, Edge, Arc, Vivaldi, Opera,
// Chromium), Safari and Firefox. Settings › Import. Read-only: the other
// browser's files are copied to a temporary folder first (they are locked
// while it runs) and never written to.
//
// Bookmark folders come over as folders (the bar and the menu are roots, not folders). All of the history is taken (History keeps up to 100,000 pages).
// Cookies are not moved. Passwords go into a plain CSV file the person
// chooses a place for, in the shape Chrome writes (name,url,username,
// password,note), which password managers read; there is no vault here.

struct ImportSource: Identifiable, Hashable {
    enum Kind: Hashable { case chromium(Vendor), safari, firefox }

    struct Vendor: Hashable {
        let name: String
        /// Under ~/Library/Application Support.
        let folder: String
        /// The Keychain item that holds the key to the stored passwords.
        let keychain: String
    }

    let id: String
    let name: String
    let kind: Kind
    let folder: URL

    nonisolated static let vendors = [
        Vendor(name: "Chrome", folder: "Google/Chrome", keychain: "Chrome"),
        Vendor(name: "Brave", folder: "BraveSoftware/Brave-Browser", keychain: "Brave"),
        Vendor(name: "Edge", folder: "Microsoft Edge", keychain: "Microsoft Edge"),
        Vendor(name: "Arc", folder: "Arc/User Data", keychain: "Arc"),
        Vendor(name: "Vivaldi", folder: "Vivaldi", keychain: "Vivaldi"),
        Vendor(name: "Opera", folder: "com.operasoftware.Opera", keychain: "Opera"),
        Vendor(name: "Chromium", folder: "Chromium", keychain: "Chromium"),
    ]

    /// Every browser profile that is here to read.
    nonisolated static func found() -> [ImportSource] {
        let fileManager = FileManager.default
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var sources: [ImportSource] = []
        for vendor in vendors {
            let root = support.appendingPathComponent(vendor.folder, isDirectory: true)
            guard let names = try? fileManager.contentsOfDirectory(atPath: root.path) else { continue }
            let shownNames = profileNames(in: root)
            for name in names.sorted() where name == "Default" || name.hasPrefix("Profile ") || name == "Guest Profile" {
                let folder = root.appendingPathComponent(name, isDirectory: true)
                guard fileManager.fileExists(atPath: folder.appendingPathComponent("Bookmarks").path)
                        || fileManager.fileExists(atPath: folder.appendingPathComponent("History").path) else { continue }
                let shown = shownNames[name].map { $0 == vendor.name ? $0 : "\(vendor.name): \($0)" } ?? "\(vendor.name): \(name)"
                sources.append(ImportSource(id: "\(vendor.name)/\(name)", name: shown, kind: .chromium(vendor), folder: folder))
            }
            // Opera keeps one profile in the folder itself.
            if names.contains("Bookmarks") || names.contains("History") {
                sources.append(ImportSource(id: "\(vendor.name)/.", name: vendor.name, kind: .chromium(vendor), folder: root))
            }
        }
        let safari = fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Safari", isDirectory: true)
        if fileManager.fileExists(atPath: safari.appendingPathComponent("Bookmarks.plist").path) {
            sources.append(ImportSource(id: "Safari", name: "Safari", kind: .safari, folder: safari))
        }
        let firefox = support.appendingPathComponent("Firefox/Profiles", isDirectory: true)
        for name in ((try? fileManager.contentsOfDirectory(atPath: firefox.path)) ?? []).sorted() {
            let folder = firefox.appendingPathComponent(name, isDirectory: true)
            guard fileManager.fileExists(atPath: folder.appendingPathComponent("places.sqlite").path) else { continue }
            let label = name.split(separator: ".", maxSplits: 1).last.map(String.init) ?? name
            sources.append(ImportSource(id: "Firefox/\(name)", name: "Firefox: \(label)", kind: .firefox, folder: folder))
        }
        return sources
    }

    /// The names people gave their Chrome profiles, from its "Local State".
    private nonisolated static func profileNames(in root: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("Local State")),
              let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let cache = (state["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]]
        else { return [:] }
        return cache.compactMapValues { $0["name"] as? String }
    }
}

struct Imported {
    var bookmarks: [Importer.Found] = []
    var visits: [(url: URL, title: String, date: Date)] = []
}

enum Importer {
    struct Failure: LocalizedError {
        let message: String
        /// Safari's files, which macOS keeps from an app without Full Disk Access.
        var diskAccess = false
        var errorDescription: String? { message }
    }

    // MARK: - reading

    /// A bookmark of another browser's, with the folders it is in from the top down.
    typealias Found = (folders: [String], title: String, url: URL)

    nonisolated static func read(_ source: ImportSource, bookmarks: Bool, history: Bool) throws -> Imported {
        var result = Imported()
        switch source.kind {
        case .chromium:
            if bookmarks { result.bookmarks = try chromiumBookmarks(source.folder) }
            if history { result.visits = try chromiumHistory(source.folder) }
        case .safari:
            if bookmarks { result.bookmarks = try safariBookmarks(source.folder) }
            if history { result.visits = try safariHistory(source.folder) }
        case .firefox:
            if bookmarks { result.bookmarks = try firefoxBookmarks(source.folder) }
            if history { result.visits = try firefoxHistory(source.folder) }
        }
        return result
    }

    private nonisolated static func web(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), ["http", "https"].contains(url.scheme ?? "") else { return nil }
        return url
    }

    
    // Chrome and the browsers built on it.

    private nonisolated static func chromiumBookmarks(_ folder: URL) throws -> [Found] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("Bookmarks")),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let roots = root["roots"] as? [String: Any]
        else { return [] }
        var found: [Found] = []
        // Each root (bookmark bar, other, mobile) is a folder whose name isn't kept.
        for key in ["bookmark_bar", "other", "synced"] {
            guard let node = roots[key] as? [String: Any] else { continue }
            for child in node["children"] as? [[String: Any]] ?? [] { visit(child, [], &found) }
        }
        return found
    }

    private nonisolated static func visit(_ node: [String: Any], _ path: [String], _ found: inout [Found]) {
        if node["type"] as? String == "url" {
            guard let url = web(node["url"] as? String) else { return }
            let name = (node["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (url.host() ?? url.absoluteString)
            found.append((folders: path, title: name, url: url))
        } else if node["type"] as? String == "folder" {
            let name = node["name"] as? String ?? ""
            for child in node["children"] as? [[String: Any]] ?? [] { visit(child, name.isEmpty ? path : path + [name], &found) }
        }
    }

    private nonisolated static func chromiumHistory(_ folder: URL) throws -> [(url: URL, title: String, date: Date)] {
        let file = folder.appendingPathComponent("History")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let rows = try SQLite.rows(of: file, "SELECT url, title, last_visit_time FROM urls WHERE last_visit_time > 0 ORDER BY last_visit_time DESC")
        return rows.compactMap { row in
            guard let url = web(row[0] as? String), let time = row[2] as? Int64 else { return nil }
            return (url, row[1] as? String ?? "", Date(timeIntervalSince1970: Double(time) / 1_000_000 - 11_644_473_600))
        }
    }

    // Safari. Its folder is closed to apps without Full Disk Access.

    private nonisolated static func safariBookmarks(_ folder: URL) throws -> [Found] {
        let file = folder.appendingPathComponent("Bookmarks.plist")
        guard let data = try? Data(contentsOf: file) else { throw Failure(message: SQLite.safariClosed, diskAccess: true) }
        guard let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return [] }
        var found: [Found] = []
        func walk(_ node: [String: Any], _ path: [String]) {
            let type = node["WebBookmarkType"] as? String
            if type == "WebBookmarkTypeLeaf" {
                guard let url = web(node["URLString"] as? String) else { return }
                let title = ((node["URIDictionary"] as? [String: Any])?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (url.host() ?? url.absoluteString)
                found.append((folders: path, title: title, url: url))
            } else if type == "WebBookmarkTypeList" {
                let title = node["Title"] as? String ?? ""
                // Reading List is not bookmarks; the bar and the menu are roots, not folders.
                if title == "com.apple.ReadingList" { return }
                let root = ["BookmarksBar", "BookmarksMenu"].contains(title)
                for child in node["Children"] as? [[String: Any]] ?? [] { walk(child, root || title.isEmpty ? path : path + [title]) }
            }
        }
        walk(root, [])
        return found
    }

    private nonisolated static func safariHistory(_ folder: URL) throws -> [(url: URL, title: String, date: Date)] {
        let file = folder.appendingPathComponent("History.db")
        guard FileManager.default.isReadableFile(atPath: file.path) else { throw Failure(message: SQLite.safariClosed, diskAccess: true) }
        let rows: [[Any?]]
        do { rows = try SQLite.rows(of: file, """
            SELECT i.url, v.title, MAX(v.visit_time) FROM history_items i JOIN history_visits v ON v.history_item = i.id
            GROUP BY i.id ORDER BY MAX(v.visit_time) DESC
            """) } catch { throw Failure(message: SQLite.safariClosed, diskAccess: true) }
        return rows.compactMap { row in
            guard let url = web(row[0] as? String), let time = (row[2] as? Double) ?? (row[2] as? Int64).map(Double.init) else { return nil }
            return (url, row[1] as? String ?? "", Date(timeIntervalSinceReferenceDate: time))
        }
    }

    // Firefox.

    private nonisolated static func firefoxBookmarks(_ folder: URL) throws -> [Found] {
        let file = folder.appendingPathComponent("places.sqlite")
        let folders = try SQLite.rows(of: file, "SELECT id, parent, title FROM moz_bookmarks WHERE type = 2")
        var names: [Int64: (parent: Int64, title: String)] = [:]
        for row in folders { if let id = row[0] as? Int64, let parent = row[1] as? Int64 { names[id] = (parent, row[2] as? String ?? "") } }
        func path(of parent: Int64) -> [String] {
            var parts: [String] = []
            var current = parent
            // The places root and its four folders (menu, toolbar, unfiled, mobile) aren't kept.
            while let node = names[current], node.parent != 0, node.parent != 1 {
                if !node.title.isEmpty { parts.insert(node.title, at: 0) }
                current = node.parent
            }
            return parts
        }
        let rows = try SQLite.rows(of: file, """
            SELECT b.parent, b.title, p.url, p.title FROM moz_bookmarks b JOIN moz_places p ON b.fk = p.id WHERE b.type = 1
            """)
        return rows.compactMap { row in
            guard let parent = row[0] as? Int64, let url = web(row[2] as? String) else { return nil }
            let name = [row[1] as? String, row[3] as? String].compactMap { $0 }.first { !$0.isEmpty } ?? (url.host() ?? url.absoluteString)
            return (folders: path(of: parent), title: name, url: url)
        }
    }

    private nonisolated static func firefoxHistory(_ folder: URL) throws -> [(url: URL, title: String, date: Date)] {
        let rows = try SQLite.rows(of: folder.appendingPathComponent("places.sqlite"),
                                   "SELECT url, title, last_visit_date FROM moz_places WHERE last_visit_date > 0 ORDER BY last_visit_date DESC")
        return rows.compactMap { row in
            guard let url = web(row[0] as? String), let time = row[2] as? Int64 else { return nil }
            return (url, row[1] as? String ?? "", Date(timeIntervalSince1970: Double(time) / 1_000_000))
        }
    }

    // MARK: - passwords

    /// What Chrome and its kin saved, as the CSV they themselves would write.
    /// Asks the Keychain for the browser's key, which macOS makes the person
    /// allow.
    nonisolated static func passwordsCSV(_ source: ImportSource) throws -> (csv: String, count: Int) {
        guard case .chromium(let vendor) = source.kind else { throw Failure(message: "Passwords can only be read from Chrome and the browsers built on it.") }
        let key = try chromiumKey(vendor)
        let file = source.folder.appendingPathComponent("Login Data")
        guard FileManager.default.fileExists(atPath: file.path) else { throw Failure(message: "\(source.name) has no saved passwords here.") }
        let rows = try SQLite.rows(of: file, "SELECT origin_url, username_value, password_value FROM logins WHERE blacklisted_by_user = 0")
        var lines = ["name,url,username,password,note"]
        for row in rows {
            guard let address = row[0] as? String, let user = row[1] as? String, let blob = row[2] as? Data,
                  let password = decrypt(blob, key: key), !password.isEmpty
            else { continue }
            let host = URL(string: address)?.host() ?? address
            lines.append([host, address, user, password, ""].map(quote).joined(separator: ","))
        }
        return (lines.joined(separator: "\n") + "\n", lines.count - 1)
    }

    /// The sign-ins: a Chromium browser's cookies, decrypted on this Mac with its key from the Keychain (macOS asks the
    /// person first), expired ones left out. Read from a copy; the other browser is never written to. Since Chrome's
    /// cookie database version 24 each value starts with 32 bytes of the site's hash, taken off.
    nonisolated static func chromiumCookies(_ source: ImportSource) throws -> [HTTPCookie] {
        guard case .chromium(let vendor) = source.kind else { throw Failure(message: "Sign-ins can only be brought from Chrome and the browsers built on it.") }
        let file = [source.folder.appendingPathComponent("Network/Cookies"), source.folder.appendingPathComponent("Cookies")]
            .first { FileManager.default.fileExists(atPath: $0.path) }
        guard let file else { throw Failure(message: "\(source.name) has no cookies here.") }
        let key = try chromiumKey(vendor)
        let version = (try? SQLite.rows(of: file, "SELECT value FROM meta WHERE key = 'version'"))?.first?.first
            .flatMap { ($0 as? String).flatMap(Int.init) ?? ($0 as? Int64).map(Int.init) } ?? 0
        let rows = try SQLite.rows(of: file, "SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly, samesite FROM cookies")
        let now = Date()
        var cookies: [HTTPCookie] = []
        for row in rows {
            guard let host = row[0] as? String, let name = row[1] as? String else { continue }
            var value = row[2] as? String ?? ""
            if value.isEmpty, let blob = row[3] as? Data, let bytes = decryptBytes(blob, key: key) {
                let plain = version >= 24 && bytes.count >= 32 ? bytes.dropFirst(32) : bytes[...]
                guard let text = String(data: Data(plain), encoding: .utf8) else { continue }
                value = text
            }
            guard !value.isEmpty else { continue }
            var properties: [HTTPCookiePropertyKey: Any] = [.domain: host, .path: row[4] as? String ?? "/", .name: name, .value: value]
            if let micro = row[5] as? Int64, micro > 0 {
                let expires = Date(timeIntervalSince1970: Double(micro) / 1_000_000 - 11_644_473_600)
                guard expires > now else { continue }
                properties[.expires] = expires
            }
            if (row[6] as? Int64) == 1 { properties[.secure] = "TRUE" }
            if (row[7] as? Int64) == 1 { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            switch row[8] as? Int64 {
            case 1: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax
            case 2: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
            default: break
            }
            if let cookie = HTTPCookie(properties: properties) { cookies.append(cookie) }
        }
        return cookies
    }

    /// Safari's sign-ins: its cookie file (Cookies.binarycookies, in Safari's container, which macOS keeps closed to
    /// apps without Full Disk Access), expired ones left out. Read only; Safari is never written to.
    nonisolated static func safariCookies() throws -> [HTTPCookie] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let files = [home.appendingPathComponent("Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies"),
                     home.appendingPathComponent("Library/Cookies/Cookies.binarycookies")]
        var denied = false
        for file in files {
            do { return try binaryCookies(try Data(contentsOf: file)) }
            catch let error as CocoaError where error.code == .fileReadNoPermission { denied = true }
            catch let failure as Failure { throw failure }
            catch {}
        }
        if denied { throw Failure(message: "macOS keeps Safari's sign-ins closed to Backlight.", diskAccess: true) }
        throw Failure(message: "Safari has no sign-ins here.")
    }

    /// Apple's cookie file: "cook", a count of pages and their sizes (big-endian), then pages of cookies (little-endian):
    /// each with its flags (1 secure, 4 HTTP only), the places of its domain, name, path and value (C strings, from the
    /// cookie's start) and its expiry (seconds from 2001).
    nonisolated static func binaryCookies(_ data: Data) throws -> [HTTPCookie] {
        let b = [UInt8](data)
        let shape = Failure(message: "Safari's cookie file is not in a shape Backlight knows.")
        guard b.count >= 8, Array(b[0..<4]) == Array("cook".utf8) else { throw shape }
        func be32(_ o: Int) -> Int { Int(b[o]) << 24 | Int(b[o + 1]) << 16 | Int(b[o + 2]) << 8 | Int(b[o + 3]) }
        func le32(_ o: Int) -> Int { Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24 }
        func double(_ o: Int) -> Double {
            var bits: UInt64 = 0
            for i in 0..<8 { bits |= UInt64(b[o + i]) << (8 * UInt64(i)) }
            return Double(bitPattern: bits)
        }
        func text(_ o: Int, _ end: Int) -> String? {
            guard o >= 0, o < end else { return nil }
            var e = o
            while e < end, b[e] != 0 { e += 1 }
            return String(decoding: b[o..<e], as: UTF8.self)
        }
        let pages = be32(4)
        guard pages >= 0, 8 + pages * 4 <= b.count else { throw shape }
        var at = 8 + pages * 4
        let now = Date()
        var cookies: [HTTPCookie] = []
        for index in 0..<pages {
            let size = be32(8 + index * 4), page = at
            at += size
            guard size >= 12, page + size <= b.count else { break }
            let count = le32(page + 4)
            guard count >= 0, page + 8 + count * 4 <= page + size else { continue }
            for i in 0..<count {
                let start = page + le32(page + 8 + i * 4)
                guard start + 56 <= page + size else { continue }
                let end = min(start + le32(start), page + size)
                let flags = le32(start + 8)
                guard let domain = text(start + le32(start + 16), end), let name = text(start + le32(start + 20), end),
                      let path = text(start + le32(start + 24), end), let value = text(start + le32(start + 28), end),
                      !domain.isEmpty, !name.isEmpty else { continue }
                let expires = Date(timeIntervalSinceReferenceDate: double(start + 40))
                guard expires > now else { continue }
                var properties: [HTTPCookiePropertyKey: Any] = [.domain: domain, .path: path.isEmpty ? "/" : path, .name: name,
                                                                .value: value, .expires: expires]
                if flags & 1 != 0 { properties[.secure] = "TRUE" }
                if flags & 4 != 0 { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
                if let cookie = HTTPCookie(properties: properties) { cookies.append(cookie) }
            }
        }
        return cookies
    }

    private nonisolated static func decryptBytes(_ blob: Data, key: [UInt8]) -> [UInt8]? {
        guard blob.count > 3, blob.prefix(3) == Data("v10".utf8) else { return nil }
        let payload = [UInt8](blob.dropFirst(3))
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var out = [UInt8](repeating: 0, count: payload.count + kCCBlockSizeAES128)
        var written = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                             key, key.count, iv, payload, payload.count, &out, out.count, &written)
        return status == kCCSuccess ? Array(out.prefix(written)) : nil
    }

    // MARK: Arc's sidebar

    struct ArcItem: Sendable { var title: String; var url: URL; var folder: String? }
    struct ArcSpace: Sendable { var name: String; var pinned: [ArcItem]; var open: [ArcItem] }

    nonisolated static var arcFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Arc/StorableSidebar.json")
    }

    /// Arc's sidebar, read from the plain JSON it keeps beside its profiles (no key, nothing signed in): its favourites,
    /// and each space's pinned tabs (their folders kept by name) and open tabs (after Search's ImportArc).
    nonisolated static func arcSidebar() throws -> (favorites: [ArcItem], spaces: [ArcSpace]) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: arcFile.path))?[.size] as? NSNumber, size.intValue <= 32 << 20,
              let data = try? Data(contentsOf: arcFile),
              let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let containers = (top["sidebar"] as? [String: Any])?["containers"] as? [Any],
              let main = containers.compactMap({ $0 as? [String: Any] }).first(where: { $0["spaces"] != nil })
        else { throw Failure(message: "Arc's sidebar isn't on this Mac.") }
        var items: [String: [String: Any]] = [:]
        for case let item as [String: Any] in (main["items"] as? [Any]) ?? [] { if let id = item["id"] as? String { items[id] = item } }
        var taken = Set<String>()
        func named(_ text: String?) -> String? { text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
        func under(_ id: String, folder: String?, depth: Int) -> [ArcItem] {
            guard depth < 32, let children = items[id]?["childrenIds"] as? [Any] else { return [] }
            return children.flatMap { child -> [ArcItem] in
                guard let childID = child as? String, taken.insert(childID).inserted, let item = items[childID],
                      let data = item["data"] as? [String: Any] else { return [] }
                if let tab = data["tab"] as? [String: Any] {
                    guard let url = (tab["savedURL"] as? String).flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme ?? "") else { return [] }
                    return [ArcItem(title: named(item["title"] as? String) ?? named(tab["savedTitle"] as? String) ?? url.host() ?? url.absoluteString, url: url, folder: folder)]
                }
                if data["list"] != nil { return under(childID, folder: named(item["title"] as? String) ?? "Folder", depth: depth + 1) }
                return []
            }
        }
        func container(_ label: String, in list: [Any]?) -> String? {
            guard let list else { return nil }
            for (index, entry) in list.enumerated() where index + 1 < list.count {
                if (entry as? String) == label || (entry as? [String: Any])?[label] != nil, let id = list[index + 1] as? String { return id }
            }
            return nil
        }
        var spaces: [ArcSpace] = []
        for case let space as [String: Any] in (main["spaces"] as? [Any]) ?? [] {
            let ids = (space["newContainerIDs"] as? [Any]) ?? (space["containerIDs"] as? [Any])
            spaces.append(ArcSpace(name: named(space["title"] as? String) ?? "Space",
                                   pinned: container("pinned", in: ids).map { under($0, folder: nil, depth: 0) } ?? [],
                                   open: container("unpinned", in: ids).map { under($0, folder: nil, depth: 0) } ?? []))
        }
        var favorites: [ArcItem] = []
        let tops = (main["topAppsContainerIDs"] as? [Any]) ?? []
        for (index, entry) in tops.enumerated() where !(entry is String) && index + 1 < tops.count {
            if let id = tops[index + 1] as? String { favorites += under(id, folder: nil, depth: 0) }
        }
        return (favorites, spaces)
    }

    private nonisolated static func quote(_ field: String) -> String {
        field.contains(where: { ",\"\n\r".contains($0) }) ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : field
    }

    private nonisolated static func chromiumKey(_ vendor: ImportSource.Vendor) throws -> [UInt8] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-w", "-s", "\(vendor.keychain) Safe Storage", "-a", vendor.keychain]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure(message: "The Keychain couldn't be asked.") }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let secret = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, !secret.isEmpty else {
            throw Failure(message: "The Keychain didn't give \(vendor.name)'s key (allow it when macOS asks).")
        }
        var key = [UInt8](repeating: 0, count: kCCKeySizeAES128)
        let salt = Array("saltysalt".utf8)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), secret, secret.utf8.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003, &key, key.count)
        guard status == kCCSuccess else { throw Failure(message: "The key couldn't be made.") }
        return key
    }

    private nonisolated static func decrypt(_ blob: Data, key: [UInt8]) -> String? {
        guard blob.count > 3, blob.prefix(3) == Data("v10".utf8) else { return nil }
        let payload = [UInt8](blob.dropFirst(3))
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var out = [UInt8](repeating: 0, count: payload.count + kCCBlockSizeAES128)
        var written = 0
        let status = CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                             key, key.count, iv, payload, payload.count, &out, out.count, &written)
        guard status == kCCSuccess else { return nil }
        let plain = Data(out.prefix(written))
        if let text = String(data: plain, encoding: .utf8) { return text }
        // Newer versions put a 32-byte hash of the site in front.
        return String(data: plain.dropFirst(32), encoding: .utf8)
    }
}

/// A just-in-time read of someone else's SQLite file: copied (with its
/// journal) beside nothing else, opened read-only.
enum SQLite {
    nonisolated static let safariClosed = "Safari's files need Full Disk Access for Backlight."

    nonisolated static func rows(of file: URL, _ sql: String) throws -> [[Any?]] {
        let fileManager = FileManager.default
        let folder = fileManager.temporaryDirectory.appendingPathComponent("backlight-import-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("copy.sqlite")
        do { try fileManager.copyItem(at: file, to: copy) } catch { throw Importer.Failure(message: "\(file.lastPathComponent) couldn't be read.") }
        for suffix in ["-wal", "-shm"] {
            try? fileManager.copyItem(at: URL(fileURLWithPath: file.path + suffix), to: URL(fileURLWithPath: copy.path + suffix))
        }
        var database: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let database else {
            throw Importer.Failure(message: "\(file.lastPathComponent) isn't a database Backlight can open.")
        }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Importer.Failure(message: "\(file.lastPathComponent) isn't laid out as expected.")
        }
        defer { sqlite3_finalize(statement) }
        var rows: [[Any?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            var row: [Any?] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: row.append(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: row.append(sqlite3_column_double(statement, column))
                case SQLITE_TEXT: row.append(String(cString: sqlite3_column_text(statement, column)))
                case SQLITE_BLOB:
                    let count = Int(sqlite3_column_bytes(statement, column))
                    row.append(sqlite3_column_blob(statement, column).map { Data(bytes: $0, count: count) } ?? Data())
                default: row.append(nil)
                }
            }
            rows.append(row)
        }
        return rows
    }
}

// MARK: - what is added

extension Bookmarks {
    /// Bookmarks from another browser, in folders as they were there; addresses already kept are skipped.
    @discardableResult
    func add(_ found: [Importer.Found]) -> Int {
        var known = Set(marks.map(\.url))
        var added = 0
        for item in found where known.insert(item.url).inserted {
            appendImported(Mark(url: item.url, title: item.title, folder: folder(at: item.folders)))
            added += 1
        }
        saveImported()
        return added
    }
}

extension History {
    /// Visits from another browser, merged in by date; a page already visited
    /// at the same moment (or imported before) isn't added twice.
    @discardableResult
    func add(_ found: [(url: URL, title: String, date: Date)]) -> Int {
        var seen = Set(visits.map { "\($0.url.absoluteString)|\(Int($0.date.timeIntervalSince1970 / 60))" })
        var fresh: [Visit] = []
        for item in found where seen.insert("\(item.url.absoluteString)|\(Int(item.date.timeIntervalSince1970 / 60))").inserted {
            fresh.append(Visit(url: item.url, title: item.title, date: item.date))
        }
        mergeImported(fresh)
        return fresh.count
    }
}

// MARK: - Settings › Import

/// What the Import pane shows and is doing, kept here so it outlives the view.
@Observable
final class ImportModel {
    static let shared = ImportModel()

    var sources: [ImportSource] = []
    var chosen = ""
    var bookmarks = true
    var history = true
    /// The sign-ins (cookies), off unless asked: macOS asks for the other browser's key first.
    var cookies = false
    /// The tabs it has open, brought as tabs here (unloaded until opened).
    var tabs = false
    var hasArc = FileManager.default.fileExists(atPath: Importer.arcFile.path)
    var status = ""
    var working = false

    var current: ImportSource? { sources.first { $0.id == chosen } }

    func load() async {
        sources = await Task.detached { ImportSource.found() }.value
        if current == nil { chosen = sources.first?.id ?? "" }
    }

    /// Which profile it goes into: "" the one shown, a profile's id, or "own" a profile named after the other
    /// browser's (made when there is none).
    var target = ""

    /// The other browser's own name for the profile ("Work" of "Chrome: Work"); nil for its first one ("Default"),
    /// which goes into the main profile when every profile is brought.
    static func ownName(_ source: ImportSource) -> String? {
        if source.folder.lastPathComponent == "Default" || source.kind == .safari { return nil }
        if let range = source.name.range(of: ": ") { return String(source.name[range.upperBound...]) }
        return source.name
    }

    /// The profile `source` goes into, as `target` says; made if it is to be one of its own name and there is none.
    private func profile(for source: ImportSource, target: String) -> Profile {
        if target == "own" {
            guard let name = Self.ownName(source) else { return Profiles.main }
            return Profiles.shared.list.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? Profiles.shared.add(name: name)
        }
        if let profile = Profiles.shared.list.first(where: { $0.id.uuidString == target }) { return profile }
        return Profiles.active
    }

    func run() {
        guard let source = current else { return }
        let profile = profile(for: source, target: target)
        working = true
        status = ""
        Task {
            status = await bring(source, into: profile)
            working = false
        }
    }

    /// Every profile of the chosen browser, each into a profile of its own name here (its first into the main one):
    /// as the other browser has them apart, they stay apart (asked for).
    func runAll() {
        guard let source = current else { return }
        let family = sources.filter { $0.kind == source.kind }
        working = true
        status = ""
        Task {
            var lines: [String] = []
            for each in family {
                lines.append(await bring(each, into: profile(for: each, target: "own")))
            }
            status = lines.joined(separator: "\n")
            working = false
        }
    }

    /// What was asked for, from `source` into `profile`; what was added, as a line to show.
    private func bring(_ source: ImportSource, into profile: Profile) async -> String {
        let wantBookmarks = bookmarks, wantHistory = history, wantCookies = cookies, wantTabs = tabs
        let outcome = await Task.detached { Result { try Importer.read(source, bookmarks: wantBookmarks, history: wantHistory) } }.value
        switch outcome {
        case .success(let found):
            let marks = profile.bookmarks.add(found.bookmarks)
            let visits = profile.history.add(found.visits)
            var parts: [String] = []
            if wantBookmarks { parts.append("\(marks) bookmarks") }
            if wantHistory { parts.append("\(visits) pages of history") }
            if wantTabs, source.kind != .safari {
                let brought = await Task.detached { Result { try Importer.openTabs(source) } }.value
                switch brought {
                case .success(let found):
                    let window = Windows.front ?? Windows.open(empty: true)
                    for item in found {
                        let tab = Tab(privately: false)
                        tab.restore(url: item.url, title: item.title, state: nil)
                        tab.pinned = item.pinned
                        window.insert(tab, after: nil, select: false)
                    }
                    Session.touch()
                    parts.append("\(found.count) open tabs")
                case .failure(let error):
                    parts.append("no open tabs (\(error.localizedDescription))")
                }
            }
            if wantCookies, source.kind != .firefox {
                let brought: Result<[HTTPCookie], any Error>
                if source.kind == .safari {
                    brought = await Task.detached { Result { try Importer.safariCookies() } }.value
                } else {
                    brought = await Task.detached { Result { try Importer.chromiumCookies(source) } }.value
                }
                switch brought {
                case .success(let found):
                    // Into WebKit's store a few hundred at a time, so the window never waits on thousands.
                    let store = profile.dataStore ?? .default()
                    for (index, cookie) in found.enumerated() {
                        await store.httpCookieStore.setCookie(cookie)
                        if index % 200 == 199 { await Task.yield() }
                    }
                    parts.append("\(found.count) sign-in cookies")
                case .failure(let error):
                    parts.append("no sign-ins (\(error.localizedDescription))")
                    if (error as? Importer.Failure)?.diskAccess == true { askForDiskAccess() }
                }
            }
            return "Added \(parts.joined(separator: " and ")) from \(source.name)\(Profiles.shared.list.count > 1 ? " to the profile \"\(profile.name)\"" : "")."
        case .failure(let error):
            if (error as? Importer.Failure)?.diskAccess == true { askForDiskAccess() }
            return error.localizedDescription
        }
    }

    /// Safari's files are closed to apps without Full Disk Access, which only
    /// the person can give in System Settings: say so, and take them there.
    private func askForDiskAccess() {
        let alert = NSAlert()
        alert.messageText = "Safari's data needs Full Disk Access"
        alert.informativeText = "macOS keeps Safari's bookmarks and history closed to apps. In System Settings › Privacy & Security › Full Disk Access, add Backlight and turn it on; then quit and reopen Backlight and import again."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Show Backlight in Finder")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
        case .alertSecondButtonReturn:
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
        default: break
        }
    }

    /// Arc's sidebar into the front window: favourites as pinned tabs, each space a group (its folders groups of their
    /// own), every tab unloaded until opened.
    func importArc() {
        working = true
        status = ""
        Task {
            let outcome = await Task.detached { Result { try Importer.arcSidebar() } }.value
            working = false
            switch outcome {
            case .failure(let error): status = error.localizedDescription
            case .success(let arc):
                let window = Windows.front ?? Windows.open(empty: true)
                var count = 0
                @MainActor func add(_ item: Importer.ArcItem, pinned: Bool, group: TabGroup?) {
                    let tab = Tab(privately: false)
                    tab.restore(url: item.url, title: item.title, state: nil)
                    tab.pinned = pinned
                    tab.group = group
                    window.insert(tab, after: nil, select: false)
                    count += 1
                }
                for item in arc.favorites { add(item, pinned: true, group: nil) }
                for (index, space) in arc.spaces.enumerated() {
                    var groups: [String: TabGroup] = [:]
                    @MainActor func group(_ folder: String?) -> TabGroup {
                        let name = folder.map { "\(space.name) › \($0)" } ?? space.name
                        if let made = groups[name] { return made }
                        let made = TabGroup(name: name, color: index % 8, collapsed: true)
                        groups[name] = made
                        return made
                    }
                    for item in space.pinned + space.open { add(item, pinned: false, group: group(item.folder)) }
                }
                Session.touch()
                status = "Brought \(count) tabs from Arc: \(arc.favorites.count) favourites pinned, \(arc.spaces.count) spaces as groups."
            }
        }
    }

    func exportPasswords() {
        guard let source = current else { return }
        let alert = NSAlert()
        alert.messageText = "Save \(source.name)'s passwords as a file?"
        alert.informativeText = "The file holds every password in plain text. Anyone who can open it can read them. Import it into your password manager, then delete it."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        working = true
        status = ""
        Task {
            let outcome = await Task.detached { Result { try Importer.passwordsCSV(source) } }.value
            working = false
            switch outcome {
            case .failure(let error): status = error.localizedDescription
            case .success(let made):
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "Passwords.csv"
                panel.allowedContentTypes = [.commaSeparatedText]
                panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                panel.message = "Plain text, with every password in it."
                guard panel.runModal() == .OK, let url = panel.url else { status = "Not saved."; return }
                do {
                    // Made readable by its owner alone from the start, not tightened after.
                    try? FileManager.default.removeItem(at: url)
                    guard FileManager.default.createFile(atPath: url.path, contents: Data(made.csv.utf8), attributes: [.posixPermissions: 0o600]) else {
                        throw Importer.Failure(message: "The file couldn't be made.")
                    }
                    status = "Saved \(made.count) passwords to \(url.lastPathComponent). Delete it after importing."
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } catch {
                    status = "The file couldn't be written: \(error.localizedDescription)"
                }
            }
        }
    }
}

struct ImportSettings: View {
    @Bindable private var model = ImportModel.shared

    var body: some View {
        Form {
            Section {
                if model.sources.isEmpty {
                    Text("No other browser found on this Mac.").foregroundStyle(.secondary)
                } else {
                    Picker("From", selection: $model.chosen) {
                        ForEach(model.sources) { Text($0.name).tag($0.id) }
                    }
                    Picker("Into the profile", selection: $model.target) {
                        Text("The one shown (\(Profiles.active.name))").tag("")
                        ForEach(Profiles.shared.list) { Text($0.name).tag($0.id.uuidString) }
                        if let source = model.current, let own = ImportModel.ownName(source),
                           !Profiles.shared.list.contains(where: { $0.name.caseInsensitiveCompare(own) == .orderedSame }) {
                            Text("A new one named “\(own)”").tag("own")
                        }
                    }
                    Toggle("Bookmarks", isOn: $model.bookmarks)
                    Toggle("History", isOn: $model.history)
                    if model.current?.kind != .safari {
                        Toggle(isOn: $model.tabs) {
                            Text("Open tabs")
                            Text("The tabs it has open now, as tabs here that load when you open them.")
                        }
                    }
                    if let source = model.current, source.kind != .firefox {
                        Toggle(isOn: $model.cookies) {
                            Text("Sign-ins")
                            if source.kind == .safari {
                                Text("Its cookies, so the sites you are signed in to there stay signed in here. Safari's are read with Full Disk Access; nothing leaves this Mac.")
                            } else {
                                Text("Its cookies, so the sites you are signed in to there stay signed in here. macOS asks for \(source.name)'s key first; nothing leaves this Mac.")
                            }
                        }
                    }
                    HStack {
                        let nothing = !model.bookmarks && !model.history && !model.cookies && !model.tabs
                        Button("Import") { model.run() }.disabled(model.working || nothing)
                        if let source = model.current, model.sources.filter({ $0.kind == source.kind }).count > 1 {
                            Button("Import Every Profile") { model.runAll() }
                                .disabled(model.working || nothing)
                                .help("Each of its profiles into a profile of the same name here, made if there is none; its first into the main one.")
                        }
                        if model.working { ProgressView().controlSize(.small) }
                    }
                }
            } header: {
                Text("Bookmarks and history")
            } footer: {
                Text("From Chrome, Brave, Edge, Arc, Vivaldi, Opera, Chromium, Safari or Firefox. Nothing changes in the other browser.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.hasArc {
                Section {
                    Button("Bring Arc's Sidebar") { model.importArc() }.disabled(model.working)
                } header: {
                    Text("Arc's spaces and pins")
                } footer: {
                    Text("Favourites become pinned tabs; each space's pinned and open tabs come as a group named for it (a folder as a group of its own). They load when you open them.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let source = model.current, case .chromium = source.kind {
                Section {
                    Button("Save a Password File…") { model.exportPasswords() }.disabled(model.working)
                } header: {
                    Text("Passwords")
                } footer: {
                    Text("A CSV file for a password manager to import. It is plain text: delete it afterwards.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if model.current?.kind == .safari {
                Section {
                    Text("Safari's passwords are in the Passwords app: File › Export All Passwords there gives the same kind of file.").foregroundStyle(.secondary)
                } header: {
                    Text("Passwords")
                }
            }
            if !model.status.isEmpty {
                Section { Text(model.status).font(.callout) }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task { await model.load() }
    }
}
