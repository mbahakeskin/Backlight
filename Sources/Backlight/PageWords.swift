import Foundation
import SQLite3
import SwiftUI
import WebKit

// What you read, found by its words (Settings › Privacy › Remember the words of pages, off unless turned on). With it
// on, a page you open is read once it has settled (its visible text, 20 000 characters at most) and kept in a SQLite
// full-text index beside the history, on this Mac only, so the History panel can find a page by a sentence you
// remember of it, under the title matches, in a faint section of its own; never in the address field. Limits the
// person chooses: how long (a week to a year) and how much room (50 MB to 1 GB), the oldest going first; private tabs
// never, and sites listed never; Clear forgets it all at once (after yab's Diary).
enum PageWords {
    static let onKey = "words.on", daysKey = "words.days", megabytesKey = "words.megabytes", neverKey = "words.never"
    nonisolated static let file = Store.folder.appendingPathComponent("page-words.sqlite")
    private nonisolated static let queue = DispatchQueue(label: "backlight.page-words", qos: .utility)
    nonisolated(unsafe) private static var db: OpaquePointer?
    nonisolated(unsafe) private static var writes = 0

    @MainActor static var on: Bool { UserDefaults.standard.bool(forKey: onKey) }

    @MainActor static func never(_ host: String) -> Bool {
        let list = (UserDefaults.standard.string(forKey: neverKey) ?? "").lowercased()
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init)
        let bare = host.lowercased().hasPrefix("www.") ? String(host.lowercased().dropFirst(4)) : host.lowercased()
        return list.contains { bare == $0 || bare.hasSuffix("." + $0) }
    }

    /// A page that has loaded, in an ordinary tab: read after it settles, if the setting is on.
    @MainActor static func loaded(_ tab: Tab, _ web: WKWebView) {
        guard on, !tab.isPrivate, let url = web.url, ["http", "https"].contains(url.scheme ?? ""),
              let host = url.host(), !never(host) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak tab, weak web] in
            guard let tab, let web, !tab.isFrozen, web.url == url else { return }
            web.evaluateJavaScript("(document.body && document.body.innerText || '').slice(0, 20000)", in: nil, in: .defaultClient) { result in
                guard case .success(let value) = result, let text = value as? String, text.count > 200 else { return }
                let title = web.title ?? ""
                let days = UserDefaults.standard.integer(forKey: daysKey)
                let megabytes = UserDefaults.standard.integer(forKey: megabytesKey)
                queue.async { keep(url.absoluteString, title, text, days: days > 0 ? days : 30, megabytes: megabytes > 0 ? megabytes : 100) }
            }
        }
    }

    private nonisolated static func open() -> OpaquePointer? {
        if let db { return db }
        var made: OpaquePointer?
        guard sqlite3_open(file.path, &made) == SQLITE_OK else { return nil }
        sqlite3_exec(made, "PRAGMA auto_vacuum = INCREMENTAL; CREATE VIRTUAL TABLE IF NOT EXISTS pages USING fts5(url UNINDEXED, title, words, seen UNINDEXED, tokenize = 'unicode61 remove_diacritics 2');", nil, nil, nil)
        db = made
        return made
    }

    private nonisolated static func keep(_ url: String, _ title: String, _ text: String, days: Int, megabytes: Int) {
        guard let db = open() else { return }
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "DELETE FROM pages WHERE url = ?", -1, &statement, nil)
        sqlite3_bind_text(statement, 1, url, -1, transient)
        sqlite3_step(statement)
        sqlite3_finalize(statement)
        sqlite3_prepare_v2(db, "INSERT INTO pages (url, title, words, seen) VALUES (?, ?, ?, ?)", -1, &statement, nil)
        sqlite3_bind_text(statement, 1, url, -1, transient)
        sqlite3_bind_text(statement, 2, title, -1, transient)
        sqlite3_bind_text(statement, 3, words, -1, transient)
        sqlite3_bind_double(statement, 4, Date().timeIntervalSince1970)
        sqlite3_step(statement)
        sqlite3_finalize(statement)
        writes += 1
        // The limits, every twentieth page: older than the days kept, then the oldest until it fits its room.
        guard writes % 20 == 1 else { return }
        sqlite3_exec(db, "DELETE FROM pages WHERE seen < \(Date().timeIntervalSince1970 - Double(days) * 86400)", nil, nil, nil)
        let limit = Int64(megabytes) << 20
        for _ in 0..<20 {
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
            guard size > limit else { break }
            sqlite3_exec(db, "DELETE FROM pages WHERE rowid IN (SELECT rowid FROM pages ORDER BY seen LIMIT 200)", nil, nil, nil)
            sqlite3_exec(db, "PRAGMA incremental_vacuum", nil, nil, nil)
        }
    }

    struct Found: Identifiable, Sendable { let id: String; let url: URL; let title: String; let snippet: String }

    /// Pages whose words match `query` (each word, as the start of a word), the newest first; off the main thread.
    nonisolated static func search(_ query: String) async -> [Found] {
        let terms = query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map { "\"\($0)\"*" }
        guard !terms.isEmpty else { return [] }
        return await withCheckedContinuation { done in
            queue.async {
                guard FileManager.default.fileExists(atPath: file.path), let db = open() else { return done.resume(returning: []) }
                var statement: OpaquePointer?
                var found: [Found] = []
                if sqlite3_prepare_v2(db, "SELECT url, title, snippet(pages, 2, '', '', '…', 12) FROM pages WHERE pages MATCH ? ORDER BY seen DESC LIMIT 20", -1, &statement, nil) == SQLITE_OK {
                    sqlite3_bind_text(statement, 1, "words : " + terms.joined(separator: " "), -1, transient)
                    while sqlite3_step(statement) == SQLITE_ROW {
                        guard let address = sqlite3_column_text(statement, 0).map({ String(cString: $0) }), let url = URL(string: address) else { continue }
                        let title = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
                        let snippet = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? ""
                        found.append(Found(id: address, url: url, title: title, snippet: snippet))
                    }
                }
                sqlite3_finalize(statement)
                done.resume(returning: found)
            }
        }
    }

    /// Everything forgotten, the file too.
    nonisolated static func clear() {
        queue.async {
            if let db { sqlite3_close(db) }
            db = nil
            for suffix in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
        }
    }

    nonisolated static func size() -> Int64 { (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0 }

    private nonisolated static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}

struct PageWordsSettings: View {
    @AppStorage(PageWords.onKey) private var on = false
    @AppStorage(PageWords.daysKey) private var days = 30
    @AppStorage(PageWords.megabytesKey) private var megabytes = 100
    @AppStorage(PageWords.neverKey) private var never = ""
    // `@State` is a macro whose plugin ships only with Xcode: stored by hand.
    private var _used = State(initialValue: PageWords.size())
    private var used: Int64 {
        get { _used.wrappedValue }
        nonmutating set { _used.wrappedValue = newValue }
    }

    var body: some View {
        Section {
            Toggle(isOn: $on) {
                Text("Remember the words of pages I read")
                Text("History can then find a page by what it said. Kept on this Mac only; never for private tabs.")
            }
            if on {
                Picker("Keep them for", selection: $days) {
                    ForEach([(7, "1 week"), (30, "1 month"), (90, "3 months"), (180, "6 months"), (365, "1 year")], id: \.0) { Text($0.1).tag($0.0) }
                }
                Picker("At most", selection: $megabytes) {
                    ForEach([(50, "50 MB"), (100, "100 MB"), (250, "250 MB"), (500, "500 MB"), (1000, "1 GB")], id: \.0) { Text($0.1).tag($0.0) }
                }
                TextField("Never for", text: $never, prompt: Text("bank.com, mail.google.com"))
            }
            HStack {
                Text("Using \(ByteCountFormatter.string(fromByteCount: used, countStyle: .file))").foregroundStyle(.secondary)
                Spacer()
                Button("Forget All") { PageWords.clear(); used = 0 }.disabled(used == 0)
            }
        } header: {
            Text("Words of pages")
        }
    }
}
