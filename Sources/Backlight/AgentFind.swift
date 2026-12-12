// Where the agents are on this Mac, and Codex's settings. The ChatGPT app is
// Codex (bundle id com.openai.codex) and comes with no command of its own; a
// command installed with npm sits wherever that Node does. Both were "not
// found" while a few fixed paths were looked at.

import AppKit

extension AgentConnect {
    /// A command line tool wherever its installers put one: the native ones,
    /// Homebrew, npm (its own prefix, nvm, fnm, Volta, asdf, mise), Bun, pnpm.
    nonisolated static func tool(_ name: String, home: String = NSHomeDirectory()) -> String? {
        let files = FileManager.default
        var folders = ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
                       "\(home)/.npm-global/bin", "\(home)/.bun/bin", "\(home)/.volta/bin", "\(home)/Library/pnpm",
                       "\(home)/.asdf/shims", "\(home)/.local/share/mise/shims"]
        // npm told to put global packages somewhere else.
        if let npmrc = try? String(contentsOfFile: "\(home)/.npmrc", encoding: .utf8) {
            for line in npmrc.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2, parts[0] == "prefix" else { continue }
                var prefix = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                prefix = prefix.replacingOccurrences(of: "${HOME}", with: home)
                if prefix.hasPrefix("~") { prefix = home + prefix.dropFirst() }
                folders.append("\(prefix)/bin")
            }
        }
        // The Node version managers keep one folder a version: newest first.
        for (versions, bin) in [("\(home)/.nvm/versions/node", "bin"),
                                ("\(home)/.local/share/fnm/node-versions", "installation/bin"),
                                ("\(home)/Library/Application Support/fnm/node-versions", "installation/bin")] {
            let names = (try? files.contentsOfDirectory(atPath: versions)) ?? []
            folders += names.sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(versions)/\($0)/\(bin)" }
        }
        return folders.map { "\($0)/\(name)" }.first { files.isExecutableFile(atPath: $0) }
    }

    /// ChatGPT, Codex's app or its command: any of them reads ~/.codex.
    static var codexIsHere: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") != nil
            || tool("codex") != nil
            || FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.codex")
    }

    /// The older ChatGPT app, which runs no tools from this Mac.
    static var chatGPTClassicIsHere: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.chat") != nil }

    /// Written into Codex's settings, which the ChatGPT app, the command line
    /// and the editor's extension share. By hand, not with `codex mcp add`:
    /// the app has no command to ask, and npm's needs a Node the app can't see.
    static func addToCodex(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> String {
        let files = FileManager.default
        // A settings file kept elsewhere and linked here stays linked.
        let file = home.appendingPathComponent(".codex/config.toml").resolvingSymlinksInPath()
        var text = ""
        if files.fileExists(atPath: file.path) {
            guard let read = try? String(contentsOf: file, encoding: .utf8) else {
                return "ChatGPT's settings file couldn't be read, so it was left alone."
            }
            text = read
        }
        guard let new = codexSettings(text, program: program) else {
            return "~/.codex/config.toml lists its servers in a way Backlight doesn't change; add it there with Copy Config."
        }
        // It can hold keys: whoever could read it before, and no one else.
        let mode = (try? files.attributesOfItem(atPath: file.path))?[.posixPermissions] ?? 0o600
        try? files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? new.write(to: file, atomically: true, encoding: .utf8)) != nil else {
            return "ChatGPT's settings file couldn't be written."
        }
        try? files.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
        return "Added. Quit and reopen ChatGPT (or start a new Codex session) to finish."
    }

    /// Codex's settings with this Backlight in them: `[mcp_servers.backlight]`
    /// given its command, whatever else the table and the file hold (what the
    /// person approved, their own keys) left as it is. Nil where the servers
    /// are written some other way (inline), which is left alone.
    nonisolated static func codexSettings(_ text: String, program: String) -> String? {
        let quoted = program.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let entry = ["command = \"\(quoted)\"", "args = [\"--mcp\"]"]
        var out: [String] = []
        var table = "", added = false
        // Inside a value that goes on over several lines: its brackets, or its triple quotes.
        var depth = 0, triple: String?
        var dropping = false
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let continued = depth > 0 || triple != nil
            if !continued, trimmed.hasPrefix("[") {
                table = String(trimmed.dropFirst().prefix { $0 != "]" }).filter { !"\"' \t".contains($0) }
                dropping = false
                // The entry under this app's old name goes.
                if table == "mcp_servers.basicshell" || table.hasPrefix("mcp_servers.basicshell.") { continue }
                out.append(line)
                if table == "mcp_servers.backlight" {
                    out += entry
                    added = true
                }
                continue
            }
            if !continued {
                let key = String(trimmed.prefix { $0 != "=" }).filter { !"\"' \t".contains($0) }
                if table == "", key == "mcp_servers" || key.hasPrefix("mcp_servers.") { return nil }
                if table == "mcp_servers", key == "backlight" || key.hasPrefix("backlight.") { return nil }
                dropping = table == "mcp_servers.backlight" && ["command", "args", "url", "enabled"].contains(key)
            }
            scan(line, depth: &depth, triple: &triple)
            if dropping || table == "mcp_servers.basicshell" || table.hasPrefix("mcp_servers.basicshell.") { continue }
            out.append(line)
        }
        var new = out.joined(separator: "\n")
        if !added {
            while new.hasSuffix("\n") { new.removeLast() }
            new += (new.isEmpty ? "" : "\n\n") + "[mcp_servers.backlight]\n" + entry.joined(separator: "\n") + "\n"
        }
        return new
    }

    /// Follows one line of TOML: how many brackets and braces are left open,
    /// and whether a string in triple quotes is.
    nonisolated private static func scan(_ line: String, depth: inout Int, triple: inout String?) {
        var rest = Substring(line)
        while let first = rest.first {
            if let mark = triple {
                if rest.hasPrefix(mark) {
                    triple = nil
                    rest = rest.dropFirst(3)
                } else {
                    rest = rest.dropFirst(mark == "\"\"\"" && first == "\\" ? 2 : 1)
                }
                continue
            }
            if rest.hasPrefix("\"\"\"") || rest.hasPrefix("'''") {
                triple = String(rest.prefix(3))
                rest = rest.dropFirst(3)
                continue
            }
            rest = rest.dropFirst()
            switch first {
            case "#": return
            case "\"", "'":
                while let next = rest.first, next != first { rest = rest.dropFirst(first == "\"" && next == "\\" ? 2 : 1) }
                rest = rest.dropFirst()
            case "[", "{": depth += 1
            case "]", "}": depth -= 1
            default: break
            }
        }
    }
}
