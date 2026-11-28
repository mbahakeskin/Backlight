import Compression
import Foundation

// The tabs another browser has open, read from its session file, for Settings › Import: Chrome and the browsers built
// on it (the newest "Session_*" file under the profile's Sessions folder, Chrome's SNSS format) and Firefox (its
// sessionstore, LZ4 compressed JSON). Read from a copy, as it stood; the other browser is never touched. Each tab's
// page as it is now, pinned ones kept pinned; the rest of a tab's history is not brought (after Search's ImportSession
// and ImportGeckoTabs).
extension Importer {
    struct OpenTab: Sendable { var title: String; var url: URL; var pinned: Bool }

    nonisolated static func openTabs(_ source: ImportSource) throws -> [OpenTab] {
        switch source.kind {
        case .chromium: return try chromiumTabs(source.folder)
        case .firefox: return try firefoxTabs(source.folder)
        case .safari: throw Failure(message: "Safari's open tabs can't be read.")
        }
    }

    // MARK: Chromium

    private nonisolated static func chromiumTabs(_ profile: URL) throws -> [OpenTab] {
        let folder = profile.appendingPathComponent("Sessions")
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("Session_") }
            .sorted { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast
                > (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) ?? .distantPast }
        let file = files.first ?? profile.appendingPathComponent("Current Session")
        guard let data = try? Data(contentsOf: file), data.count < 64 << 20, data.count > 8, data.prefix(4) == Data("SNSS".utf8)
        else { throw Failure(message: "No open tabs were found.") }
        let bytes = [UInt8](data)
        func int32(_ at: Int) -> Int32? {
            guard at + 4 <= bytes.count else { return nil }
            return Int32(bitPattern: UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24)
        }
        struct Tab { var navigations: [Int32: (url: String, title: String)] = [:]; var selected: Int32 = -1; var index: Int32 = 0; var pinned = false; var window: Int32 = 0 }
        var tabs: [Int32: Tab] = [:]
        var closed = Set<Int32>()
        var closedWindows = Set<Int32>()
        var at = 8
        while at + 2 <= bytes.count {
            let size = Int(UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8)
            at += 2
            guard size > 0, at + size <= bytes.count else { break }
            let command = bytes[at]
            let payload = at + 1
            at += size
            switch command {
            case 0: // the tab's window
                if let window = int32(payload), let tab = int32(payload + 4) { tabs[tab, default: Tab()].window = window }
            case 2: // its place in the window
                if let tab = int32(payload), let index = int32(payload + 4) { tabs[tab, default: Tab()].index = index }
            case 6: // a navigation: a pickle (size, tab, index, url, title)
                guard let tab = int32(payload + 4), let index = int32(payload + 8), let urlLength = int32(payload + 12),
                      urlLength >= 0, payload + 16 + Int(urlLength) <= bytes.count else { continue }
                let url = String(decoding: bytes[(payload + 16)..<(payload + 16 + Int(urlLength))], as: UTF8.self)
                let titleAt = payload + 16 + (Int(urlLength) + 3) / 4 * 4
                var title = ""
                if let chars = int32(titleAt), chars > 0, titleAt + 4 + Int(chars) * 2 <= bytes.count {
                    var units: [UInt16] = []
                    for i in 0..<Int(chars) { units.append(UInt16(bytes[titleAt + 4 + i * 2]) | UInt16(bytes[titleAt + 5 + i * 2]) << 8) }
                    title = String(decoding: units, as: UTF16.self)
                }
                tabs[tab, default: Tab()].navigations[index] = (url, title)
            case 7: // the navigation shown
                if let tab = int32(payload), let index = int32(payload + 4) { tabs[tab, default: Tab()].selected = index }
            case 12: // pinned
                if let tab = int32(payload), payload + 4 < bytes.count { tabs[tab, default: Tab()].pinned = bytes[payload + 4] != 0 }
            case 16: // closed tab
                if let tab = int32(payload) { closed.insert(tab) }
            case 17: // closed window
                if let window = int32(payload) { closedWindows.insert(window) }
            default:
                break
            }
        }
        let open = tabs.filter { !closed.contains($0.key) && !closedWindows.contains($0.value.window) && !$0.value.navigations.isEmpty }
            .values.sorted { ($0.window, $0.index) < ($1.window, $1.index) }
        return open.compactMap { tab in
            let shown = tab.navigations[tab.selected] ?? tab.navigations.max(by: { $0.key < $1.key })?.value
            guard let shown, let url = URL(string: shown.url), ["http", "https"].contains(url.scheme ?? "") else { return nil }
            return OpenTab(title: shown.title.isEmpty ? (url.host() ?? shown.url) : shown.title, url: url, pinned: tab.pinned)
        }
    }

    // MARK: Firefox

    private nonisolated static func firefoxTabs(_ profile: URL) throws -> [OpenTab] {
        let candidates = ["sessionstore-backups/recovery.jsonlz4", "sessionstore.jsonlz4", "sessionstore-backups/previous.jsonlz4"]
            .map { profile.appendingPathComponent($0) }
        guard let file = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              let data = try? Data(contentsOf: file), data.count > 12, data.count < 64 << 20, data.prefix(8) == Data("mozLz40\0".utf8)
        else { throw Failure(message: "No open tabs were found.") }
        let size = Int(UInt32(data[8]) | UInt32(data[9]) << 8 | UInt32(data[10]) << 16 | UInt32(data[11]) << 24)
        guard size > 0, size < 256 << 20 else { throw Failure(message: "The session file couldn't be read.") }
        var out = [UInt8](repeating: 0, count: size)
        let source = [UInt8](data.dropFirst(12))
        let written = compression_decode_buffer(&out, size, source, source.count, nil, COMPRESSION_LZ4_RAW)
        guard written > 0, let top = try? JSONSerialization.jsonObject(with: Data(out.prefix(written))) as? [String: Any]
        else { throw Failure(message: "The session file couldn't be read.") }
        var found: [OpenTab] = []
        for case let window as [String: Any] in (top["windows"] as? [Any]) ?? [] {
            for case let tab as [String: Any] in (window["tabs"] as? [Any]) ?? [] {
                guard let entries = tab["entries"] as? [[String: Any]], !entries.isEmpty else { continue }
                let index = min(max((tab["index"] as? Int ?? entries.count) - 1, 0), entries.count - 1)
                guard let address = entries[index]["url"] as? String, let url = URL(string: address), ["http", "https"].contains(url.scheme ?? "") else { continue }
                let title = entries[index]["title"] as? String ?? ""
                found.append(OpenTab(title: title.isEmpty ? (url.host() ?? address) : title, url: url, pinned: tab["pinned"] as? Bool ?? false))
            }
        }
        return found
    }
}
