import Foundation

/// What each agent did, call by call, kept in memory (not on disk, not past Backlight's quitting) so that `codegen` can
/// write it down as a script that does it again: no recorder to switch on, whatever was done is already there.
enum AgentJournal {
    struct Entry {
        var tool: String
        var args: [String: Any]
        var text: String
        var failed: Bool
    }

    private static var entries: [String: [Entry]] = [:]
    /// Above 0 while a tool runs another as a part of itself (`table` clicking "Next"): that one is not a step of its own.
    nonisolated(unsafe) static var quiet = 0
    private static let most = 400

    /// Not worth keeping in a script: they look, and a script that looks at nothing gains nothing from them.
    static let inspecting: Set<String> = ["tabs", "read_page", "find", "screenshot", "console", "network", "help", "site_info", "inspect", "performance",
                                          "settle", "history", "bookmarks", "downloads", "extensions", "features", "codegen", "selection", "pick"]

    static func note(_ tool: String, _ args: [String: Any], _ reply: AgentTools.Reply, client: String) {
        guard tool != "codegen", tool != "help", quiet == 0 else { return }
        var made: [Entry] = []
        if tool == "batch" {
            // Its steps are told one by one, each as the call it was (a batch runs them through the same door).
            return
        } else {
            let text = reply.parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
            made.append(Entry(tool: tool, args: args, text: String(text.prefix(1500)), failed: reply.failed))
        }
        var list = entries[client] ?? []
        list.append(contentsOf: made)
        if list.count > most { list.removeFirst(list.count - most) }
        entries[client] = list
    }

    static func recent(for client: String) -> [Entry] { entries[client] ?? [] }
    static func forget(for client: String) { entries[client] = nil }
}

enum AgentCodegen {
    /// Done to the page or the site, not only looked at: what a dry run leaves out.
    static func isWrite(_ tool: String, _ args: [String: Any]) -> Bool {
        let looking: Set<String> = ["open", "navigate", "scroll", "hover", "select", "wait", "close", "read_text", "read_page", "read_pages", "find", "table",
                                    "screenshot", "console", "network", "tabs", "source", "site_info", "inspect", "performance", "selection", "help", "codegen",
                                    "history", "bookmarks", "downloads", "settle", "record", "resize", "pick"]
        if tool == "api" {
            if let method = (args["method"] as? String)?.uppercased(), method != "GET" { return true }
            // A repeat by number is what the page sent then (its own method, whatever `method` says): a POST as likely as a GET,
            // and a script cannot know which.
            return args["request"] != nil
        }
        // Looks unless told to change: the action says.
        let action = (args["action"] as? String)?.lowercased() ?? ""
        switch tool {
        case "features": return ["set", "reset"].contains(action)
        case "extensions": return action == "reload"
        case "storage": return ["delete", "clear"].contains(action)
        case "clipboard": return !(action.isEmpty || action == "read")
        default: break
        }
        return !looking.contains(tool)
    }

    /// One value as a word of a `--call` line: plain when it can be, else the whole line is JSON (see `line`).
    private static func word(_ key: String, _ value: Any, kind: String?) -> String? {
        func plain(_ s: String) -> Bool { s.range(of: #"^[A-Za-z0-9_./:?&%#@+,~$-]+$"#, options: .regularExpression) != nil }
        switch value {
        case let b as Bool where type(of: value) == Bool.self || CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID():
            return "\(key)=\(b)"
        case let n as NSNumber:
            return "\(key)=\(n)"
        case let s as String:
            // The command line reads a value by what the tool says it is, so a text that looks like a number stays a text;
            // for anything else, one that would be read as JSON is said as JSON.
            if kind != "string", let data = s.data(using: .utf8), let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]), !(parsed is NSNull) { return nil }
            if s.isEmpty { return nil }
            // A `$` outside a tab's name is the page's own text: said as JSON, where the command line does not read it as a variable.
            if s.contains("$") && key != "tab" { return nil }
            if plain(s) { return "\(key)=\(s)" }
            if !s.contains("\"") && !s.contains("'") && !s.contains("\\") && !s.contains("\n") && !s.contains("\r") && !s.hasPrefix("{") { return "\(key)=\"\(s)\"" }
            return nil
        default:
            return nil
        }
    }

    /// One call as a line: `tool key=value ...`, or `tool {json}` when a value will not go in a word.
    static func line(_ tool: String, _ args: [String: Any]) -> String {
        var words: [String] = []
        let schema = (AgentTools.full.first { $0["name"] as? String == tool }?["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]] ?? [:]
        for key in args.keys.sorted() {
            guard let value = args[key] else { continue }
            guard let w = word(key, value, kind: schema[key]?["type"] as? String) else {
                var json = (try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                // Inside single quotes: a quote in the text is its escape.
                json = json.replacingOccurrences(of: "'", with: "\\u0027")
                return "\(tool) '\(json)'"
            }
            words.append(w)
        }
        return ([tool] + words).joined(separator: " ")
    }

    struct Step {
        var tool: String
        var args: [String: Any]
        var write: Bool
        var note: String?
    }

    /// The steps a journal comes to: calls that failed and ones that only look left out, refs said as what they were,
    /// the tabs the script opens named for the order they were opened in.
    static func steps(from entries: [AgentJournal.Entry], everything: Bool) -> [Step] {
        var opened: [Int] = []
        var steps: [Step] = []
        func number(of text: String) -> Int? {
            guard let first = text.split(separator: "\n", omittingEmptySubsequences: true).first(where: { !$0.hasPrefix("[page content") }),
                  let r = first.range(of: #"^Opened tab \[(\d+)\]"#, options: .regularExpression) else { return nil }
            return Int(first[r].filter(\.isNumber))
        }
        for entry in entries {
            // From `open` alone: another tool's output may hold a page's words.
            if entry.tool == "open", !entry.failed, let n = number(of: entry.text), !opened.contains(n) { opened.append(n) }
            if entry.failed && !everything { continue }
            if !everything && AgentJournal.inspecting.contains(entry.tool) { continue }
            var args = entry.args
            var note: String?
            // Tool arguments that are only for the person's list or for this call's own tidiness.
            args.removeValue(forKey: "observe")
            // A ref is only good for the page as it was: what it was called is what a script can look for.
            if let ref = (args["ref"] as? NSNumber)?.intValue, args["label"] == nil, args["selector"] == nil {
                let pattern = #"\[\#(ref)\] ([A-Za-z]+) "((?:\\.|[^"\\])*)""#
                if let m = entry.text.range(of: pattern, options: .regularExpression) {
                    let found = String(entry.text[m])
                    if let q1 = found.firstIndex(of: "\""), let q2 = found.lastIndex(of: "\""), q1 < q2 {
                        // The listing says a name as JSON does (a quote, a backslash, a newline escaped): what it was is what a script looks for.
                        let said = String(found[found.index(after: q1)..<q2])
                        args["label"] = (try? JSONSerialization.jsonObject(with: Data("\"\(said)\"".utf8), options: [.fragmentsAllowed])) as? String ?? said
                        let role = found.dropFirst(String(ref).count + 3).prefix { $0 != " " }
                        if !role.isEmpty && args["role"] == nil { args["role"] = String(role) }
                        args.removeValue(forKey: "ref")
                    }
                } else {
                    note = "ref \(ref) was the page's own number; this step may not find its thing again"
                }
            }
            if args["x"] != nil, args["y"] != nil { note = "by position on the screen: it works only if the page looks as it did" }
            // `close` of what these calls opened is `yours`, which is what the command line takes it as.
            if entry.tool == "close", let list = args["tabs"] as? [Any], !list.isEmpty, list.allSatisfy({ opened.contains(($0 as? NSNumber)?.intValue ?? -1) }) {
                args.removeValue(forKey: "tabs"); args.removeValue(forKey: "tab"); args["yours"] = true
            }
            // The tab: one this script opened is said by its place in the order; the person's own by its number.
            if let tab = (args["tab"] as? NSNumber)?.intValue ?? (args["tab"] as? String).flatMap({ $0.hasPrefix("$") ? nil : Int($0) }) {
                if let k = opened.firstIndex(of: tab) {
                    // With one tab opened, the command line gives it to every call that names none.
                    if opened.count > 1 { args["tab"] = "$tab\(k + 1)" } else { args.removeValue(forKey: "tab") }
                } else {
                    note = (note.map { $0 + "; " } ?? "") + "tab \(tab) was not opened by these calls"
                }
            }
            steps.append(Step(tool: entry.tool, args: args, write: isWrite(entry.tool, args), note: note ?? (args["summary"] as? String)))
            if let s = args["summary"] as? String, !s.isEmpty { steps[steps.count - 1].note = s }
        }
        return steps
    }

    /// The script, as shell: runs by `sh file`, and `sh file --dry-run` does only what looks.
    static func shell(_ steps: [Step], binary: String, title: String) -> String {
        let writes = steps.filter(\.write).count
        var out = "#!/bin/sh\n"
        out += "# \(title.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")): \(steps.count) steps, \(steps.count - writes) that look and \(writes) that change something (marked).\n"
        out += "#   sh this-file             does all of it\n"
        out += "#   sh this-file --dry-run   does what only looks, and lists what it left out\n"
        out += "#   `$tab1`, `$tab2` ... are the tabs it opens, in the order it opens them.\n"
        out += "BL=\"${BACKLIGHT:-\(binary)}\"\n"
        out += "\"$BL\" --call - \"$@\" <<'BACKLIGHT'\n"
        for step in steps {
            if let note = step.note { out += "# \(note.replacingOccurrences(of: "\n", with: " "))\n" }
            if step.write { out += "# changes something:\n" }
            var args = step.args
            args.removeValue(forKey: "summary")
            out += line(step.tool, args) + "\n"
        }
        out += "BACKLIGHT\n"
        return out
    }

    static func json(_ steps: [Step]) -> String {
        let list: [[String: Any]] = steps.map { ["tool": $0.tool, "args": $0.args, "changes": $0.write] }
        guard let data = try? JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }
}
