import Foundation

// Backlight started with `--mcp`: not the browser, but the program the agent
// talks to (see Agent.swift). It speaks the Model Context Protocol on its
// standard input and output, a line of JSON for each message, says which
// tools there are, and passes each call to the running browser over its
// socket, one at a time, waiting for the answer.
enum AgentBridge {
    private static var client = "An agent"

    /// Never returns.
    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        // Read here, on the main thread: the calls themselves run on others.
        let socketPath = AgentAccess.socket
        let appPath = Bundle.main.bundleURL.path
        AgentLink.again = AgentTools.onlyLooking
        while let line = readLine(strippingNewline: true) {
            guard let data = line.data(using: .utf8),
                  let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let method = message["method"] as? String
            else { continue }
            // Without an id it is a notice, and wants no answer.
            guard let id = message["id"] else {
                if method == "notifications/cancelled", let back = (message["params"] as? [String: Any])?["requestId"] { AgentLink.cancel(back) }
                continue
            }
            let parameters = message["params"] as? [String: Any] ?? [:]
            switch method {
            case "initialize":
                if let name = (parameters["clientInfo"] as? [String: Any])?["name"] as? String { client = pretty(name) }
                let asked = parameters["protocolVersion"] as? String ?? ""
                let known = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
                answer(id, [
                    "protocolVersion": known.contains(asked) ? asked : "2025-06-18",
                    "capabilities": ["tools": [String: Any]()],
                    "serverInfo": ["name": "backlight", "title": "Backlight",
                                   "version": Running.version],
                    "instructions": AgentTools.instructions,
                ])
            case "ping":
                answer(id, [:])
            case "tools/list":
                answer(id, ["tools": AgentTools.catalogue])
            case "tools/call":
                let name = parameters["name"] as? String ?? ""
                let arguments = parameters["arguments"] as? [String: Any] ?? [:]
                let enabled = AgentAccess.enabled, who = client
                // Not waited for here: the next line may be another call, to run beside it.
                AgentLink.start(id: id, tool: name, arguments: arguments, enabled: enabled, client: who, socketPath: socketPath, appPath: appPath)
            default:
                AgentLink.emit(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Backlight has no \(method)"]])
            }
        }
        exit(0)
    }

    /// Backlight started with `--call`: the same tools from a shell, for an agent that is better at commands than at
    /// protocols (and for scripts): `Backlight --call <tool> [key=value | '{"json": "arguments"}'] ...`. Text is printed; a
    /// picture is written to a file and its path printed. Words: `--json` (one JSON object a call), `--out FILE` (the text
    /// to a file, its size printed), `--dry-run` (only what looks is done: what changes something is listed), `<tool> --help`.
    /// `--call --list` names the tools; `--call -` reads a command a line from standard input, in one connection, and
    /// keeps what it opened: its latest tab is `$tab`, the nth `$tabN`, `set name=value` makes `$name`, and a call that
    /// takes a tab and was not given one is given `$tab` (so two scripts at once do not meet in the app's "last tab").
    /// `--call --completion zsh|bash` prints a completion. `--raw` leaves out the lines that fence what a page said. The exit status
    /// is 1 when a tool said it failed, 2 for bad words, 3 when Backlight could not be reached (what the call did is not known).
    /// Never returns.
    /// What `Backlight --help` says.
    static func usage(_ version: String) -> String {
        """
        Backlight \(version): a web browser. From a shell it is also a tool for an agent, driving the running browser:

          Backlight --call <tool> key=value ...    one tool call (the person's Settings › Agents must allow it)
          Backlight --call --list                  the tools
          Backlight --call <tool> --help           what one takes
          Backlight --call - < commands            one command a line, in one connection
          Backlight --mcp                          the same tools for an MCP client, over standard input and output

        Flags of --call: --json, --out FILE, --dry-run, --raw, --keep. Exit status: 0 done, 1 a tool said no, 2 bad words,
        3 Backlight could not be reached, 4 a plain no (nothing found, a wait ran out).
        """
    }

    static func runCall(_ arguments: [String]) -> Never {
        signal(SIGPIPE, SIG_IGN)
        func quit(_ text: String, _ status: Int32) -> Never {
            FileHandle.standardError.write(Data((text + "\n").utf8))
            exit(status)
        }
        AgentLink.again = AgentTools.onlyLooking
        guard let at = arguments.firstIndex(of: "--call") else { quit("Usage: Backlight --call <tool> ['{\"json\": \"arguments\"}' | key=value ...]", 2) }
        // Flags may stand before `--call` too (`Backlight --raw --call ...`): taken as if after it.
        let known: Set<String> = ["--json", "--dry-run", "--raw", "--keep"]
        var rest = arguments[1..<at].filter { known.contains($0) } + Array(arguments[(at + 1)...])
        if let before = arguments[1..<at].firstIndex(of: "--out"), before + 1 < at { rest += ["--out", arguments[before + 1]] }
        // Words about the run, wherever they stand.
        var asJSON = false, dry = false, raw = false, keep = false, outPath: String?
        var kept: [String] = []
        var i = 0
        while i < rest.count {
            switch rest[i] {
            case "--json": asJSON = true
            case "--dry-run": dry = true
            case "--raw": raw = true
            case "--keep": keep = true
            case "--out":
                guard i + 1 < rest.count else { quit("`--out` wants a file.", 2) }
                outPath = rest[i + 1]; i += 1
            default: kept.append(rest[i])
            }
            i += 1
        }
        rest = kept
        let names = AgentTools.full.compactMap { $0["name"] as? String } + ["help"]
        if rest.first == "--help" || rest.first == "-h" {
            print(usage(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
            exit(0)
        }
        if rest.first == "--list" || rest.isEmpty {
            for tool in AgentTools.catalogue {
                let description = (tool["description"] as? String ?? "").split(separator: ".").first.map(String.init) ?? ""
                print("\(tool["name"] as? String ?? "")\t\(description)")
            }
            exit(0)
        }
        if rest.first == "--completion" {
            let list = names.joined(separator: " ")
            if rest.dropFirst().first == "bash" {
                print("_backlight_call() { local c=${COMP_WORDS[COMP_CWORD-1]}; if [ \"$c\" = --call ]; then COMPREPLY=($(compgen -W \"\(list) --list --completion\" -- \"${COMP_WORDS[COMP_CWORD]}\")); fi; }\ncomplete -F _backlight_call Backlight backlight")
            } else {
                print("#compdef Backlight backlight\n_backlight_call() { if [[ ${words[CURRENT-1]} == --call ]]; then compadd -- \(list) --list --completion; fi }\ncompdef _backlight_call Backlight backlight")
            }
            exit(0)
        }
        func properties(of tool: String) -> [String: [String: Any]] {
            (AgentTools.full.first { $0["name"] as? String == tool }?["inputSchema"] as? [String: Any])?["properties"] as? [String: [String: Any]] ?? [:]
        }
        var picture = 0
        var vars: [String: String] = [:]
        var opened: [Int] = []
        var inSession = false
        var wrote = false
        var unreachable = false
        var badWords = false
        var missed = false
        var out = ""
        func substitute(_ word: String) -> String {
            guard word.contains("$") else { return word }
            var result = word
            for (name, value) in vars.sorted(by: { $0.key.count > $1.key.count }) {
                result = result.replacingOccurrences(of: "${\(name)}", with: value).replacingOccurrences(of: "$\(name)", with: value)
            }
            return result
        }
        // One command; false when it failed or could not be understood.
        func execute(_ words: [String]) -> Bool {
            guard var tool = words.first else { return true }
            if tool == "set" {
                for word in words.dropFirst() {
                    guard let equals = word.firstIndex(of: "=") else { FileHandle.standardError.write(Data("`set` wants name=value.\n".utf8)); badWords = true; return false }
                    vars[String(word[..<equals])] = substitute(String(word[word.index(after: equals)...]))
                }
                return true
            }
            if tool == "help", words.count == 1 { tool = "help" }
            guard names.contains(tool) else {
                FileHandle.standardError.write(Data("There is no tool called \(tool). `Backlight --call --list` names them.\n".utf8))
                badWords = true
                return false
            }
            if words.contains("--help") {
                for part in AgentTools.help(["tool": tool]).parts { print(part["text"] as? String ?? "") }
                return true
            }
            let schema = properties(of: tool)
            var values: [String: Any] = [:]
            for raw in words.dropFirst() {
                // A JSON object is taken as it was written: only a value that is a variable's name whole ("$tab1") is replaced.
                let word = raw.hasPrefix("{") ? raw : substitute(raw)
                if word.hasPrefix("{") {
                    guard let object = (try? JSONSerialization.jsonObject(with: Data(word.utf8))) as? [String: Any] else {
                        FileHandle.standardError.write(Data("That isn't a JSON object: \(word)\n".utf8)); badWords = true; return false
                    }
                    func whole(_ any: Any) -> Any {
                        if let text = any as? String, text.hasPrefix("$") {
                            let name = text.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
                            if let value = vars[name] {
                                if name.hasPrefix("tab"), let number = Int(value) { return number }
                                return value
                            }
                            return text
                        }
                        if let dict = any as? [String: Any] { return dict.mapValues(whole) }
                        if let list = any as? [Any] { return list.map(whole) }
                        return any
                    }
                    values.merge(object.mapValues(whole)) { $1 }
                } else if let equals = word.firstIndex(of: "=") {
                    let key = String(word[..<equals]), text = String(word[word.index(after: equals)...])
                    let type = schema[key]?["type"] as? String
                    // What the tool says a value is, decides how it is read: a "404" for a text stays a text.
                    if type == "string" {
                        values[key] = text
                    } else if let data = text.data(using: .utf8), let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]), !(parsed is NSNull) {
                        // One item given for a list (`tabs=12`) is a list of one.
                        values[key] = type == "array" && !(parsed is [Any]) ? [parsed] : parsed
                    } else if type == "array", !text.isEmpty {
                        values[key] = text.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                    } else {
                        values[key] = text
                    }
                } else {
                    FileHandle.standardError.write(Data("`\(raw)` isn't key=value or a JSON object.\n".utf8)); badWords = true; return false
                }
            }
            // A word the tool does not have, or one it needs and was not given: said at once, with the closest word it does
            // have, instead of a call that does something else or nothing (the page on the other end says "isn't an address").
            if !schema.isEmpty {
                let required = ((AgentTools.full.first { $0["name"] as? String == tool }?["inputSchema"] as? [String: Any])?["required"] as? [String]) ?? []
                let unknown = values.keys.filter { schema[$0] == nil }.sorted()
                if !unknown.isEmpty {
                    func distance(_ a: String, _ b: String) -> Int {
                        let a = Array(a), b = Array(b)
                        var row = Array(0...b.count)
                        for i in 1...max(a.count, 1) where !a.isEmpty {
                            var previous = row[0]; row[0] = i
                            for j in 1...max(b.count, 1) where !b.isEmpty {
                                let kept = row[j]
                                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                                previous = kept
                            }
                        }
                        return row[b.count]
                    }
                    // Words people reach for first, where the tool's own word is different.
                    let synonyms = ["url": "to", "address": "to", "link": "to", "text": "value", "content": "value", "query": "value", "script": "code", "js": "code", "javascript": "code", "id": "tab", "tab_id": "tab", "tabId": "tab"]
                    var said = ""
                    for word in unknown {
                        let near = (synonyms[word].flatMap { schema[$0] != nil ? $0 : nil }) ?? schema.keys.min { distance(word, $0) < distance(word, $1) }.flatMap { distance(word, $0) <= max(2, word.count / 3) ? $0 : nil }
                        said += "`\(tool)` has no `\(word)`" + (near.map { ": did you mean `\($0)`?" } ?? ".") + "\n"
                    }
                    said += "It takes: " + schema.keys.sorted().map { required.contains($0) ? "\($0) (required)" : $0 }.joined(separator: ", ") + ". `\(tool) --help` says what each is.\n"
                    FileHandle.standardError.write(Data(said.utf8)); badWords = true; return false
                }
                let missing = required.filter { values[$0] == nil }
                if !missing.isEmpty {
                    FileHandle.standardError.write(Data("`\(tool)` needs \(missing.map { "`\($0)`" }.joined(separator: ", ")). `\(tool) --help` says what it takes.\n".utf8)); badWords = true; return false
                }
            }
            // The tab: this script's own latest, when the call takes one and was not told which.
            if schema["tab"] != nil, tool != "close", values["tab"] == nil, let latest = vars["tab"], let n = Int(latest) { values["tab"] = n }
            // `yours` in a session is what this session opened. A single `--call` has opened nothing it remembers: it is left to
            // Backlight, which knows what an agent opened (the same as `tabs yours=true` lists).
            if inSession, tool == "close", values["yours"] as? Bool == true {
                values["yours"] = nil
                guard !opened.isEmpty else { print("Nothing this script opened to close."); return true }
                values["tabs"] = opened
            }
            if dry, AgentCodegen.isWrite(tool, values) {
                print("# skipped (changes something): \(AgentCodegen.line(tool, values))")
                return true
            }
            let reply = AgentLink.callOnce(tool, values, enabled: AgentAccess.enabled, client: "Backlight --call", socketPath: AgentAccess.socket, appPath: Bundle.main.bundleURL.path)
            var texts: [String] = [], contents: [[String: Any]] = []
            for part in reply.parts {
                switch part["type"] as? String {
                case "text":
                    var text = part["text"] as? String ?? ""
                    // Without the lines that fence what a page said (for a program that takes the text as it is).
                    if raw {
                        text = text.split(separator: "\n", omittingEmptySubsequences: false).filter { $0.range(of: #"^\[(end of )?page content [0-9a-f]{8}(:.*)?\]$"#, options: .regularExpression) == nil }.joined(separator: "\n")
                    }
                    texts.append(text); contents.append(["type": "text", "text": text])
                case "image":
                    guard let base64 = part["data"] as? String, let data = Data(base64Encoded: base64) else { continue }
                    picture += 1
                    let ext = (part["mimeType"] as? String)?.hasSuffix("png") == true ? "png" : "jpg"
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("backlight-\(Int(Date().timeIntervalSince1970 * 1000))-\(picture).\(ext)")
                    try? data.write(to: url)
                    texts.append("[picture: \(url.path)]"); contents.append(["type": "image", "path": url.path])
                default: break
                }
            }
            // A tab it closed is no longer one to close at the end.
            if tool == "close", !reply.failed { let gone = Set((values["tabs"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? [(values["tab"] as? NSNumber)?.intValue].compactMap { $0 }); opened.removeAll { gone.contains($0) } }
            // The tabs it opened, in order.
            // Only from `open`, and only Backlight's own first line: a page's words (read_text, a title) may say "Opened tab [1]"
            // too, and must not make another tab this connection's own, to be used and closed.
            if tool == "open", !reply.failed {
                for text in texts {
                    if let first = text.split(separator: "\n", omittingEmptySubsequences: true).first(where: { !$0.hasPrefix("[page content") }),
                       let r = first.range(of: #"^Opened tab \[(\d+)\]"#, options: .regularExpression), let n = Int(first[r].filter(\.isNumber)) {
                        if !opened.contains(n) { opened.append(n) }
                        vars["tab"] = String(n)
                        vars["tab\(opened.firstIndex(of: n)! + 1)"] = String(n)
                    }
                }
            }
            if asJSON {
                let object: [String: Any] = ["tool": tool, "isError": reply.failed, "content": contents]
                if let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) {
                    if outPath != nil { out += String(decoding: data, as: UTF8.self) + "\n" } else { print(String(decoding: data, as: UTF8.self)) }
                }
            } else if outPath != nil {
                out += texts.joined(separator: "\n") + "\n"
            } else {
                for text in texts { print(text) }
            }
            fflush(stdout)
            // Not the same as a tool that said no: Backlight could not be reached (or went before it answered), so what
            // the call did is not known, and a script should look before it tries again.
            if reply.failed, texts.contains(where: { $0.hasPrefix("Backlight isn't answering") || $0.hasPrefix("The agent isn't let into Backlight") || $0.hasPrefix("The system doesn't let this program connect") }) { unreachable = true }
            if !reply.failed { missed = AgentLink.missedLast }
            return !reply.failed
        }
        func finish(_ ok: Bool) -> Never {
            if let outPath, !out.isEmpty {
                let path = (outPath as NSString).expandingTildeInPath
                do { try out.write(toFile: path, atomically: true, encoding: .utf8); wrote = true } catch { quit("Couldn't write \(path): \(error.localizedDescription)", 2) }
                print("[written: \(path), \(out.count) characters]")
            }
            _ = wrote
            exit(unreachable ? 3 : badWords ? 2 : !ok ? 1 : missed ? 4 : 0)
        }
        // Words as a shell would split them: spaces and tabs, quotes ('…' as it is, "…" with backslash escapes), a backslash.
        func split(_ line: String) -> [String]? {
            var words: [String] = [], current = "", quote: Character?, started = false, escaped = false
            for ch in line {
                if escaped {
                    // As a shell does: in double quotes a backslash goes only before ", \\ or $ (`\n` stays two characters, for the
                    // page's own code); outside quotes it takes the next character as it is.
                    if quote == "\"", !["\"", "\\", "$"].contains(ch) { current.append("\\") }
                    current.append(ch); escaped = false; started = true
                } else if ch == "\\", quote != "'" {
                    escaped = true
                } else if let q = quote {
                    if ch == q { quote = nil } else { current.append(ch) }
                } else if ch == "\"" || ch == "'" {
                    quote = ch; started = true
                } else if ch == " " || ch == "\t" {
                    if started { words.append(current); current = ""; started = false }
                } else {
                    current.append(ch); started = true
                }
            }
            if quote != nil || escaped { return nil }
            if started { words.append(current) }
            return words
        }
        // `--call -`: commands from standard input, a line each, in one connection.
        if rest.first == "-" {
            inSession = true
            var ok = true
            while let line = readLine() {
                let text = line.trimmingCharacters(in: .whitespaces)
                if text.isEmpty || text.hasPrefix("#") { continue }
                // A tool and then a JSON object as it is (no quotes round it): taken whole, as it was written.
                if let space = text.firstIndex(where: { $0 == " " || $0 == "\t" }), !text.hasPrefix("{") {
                    let rest = text[text.index(after: space)...].trimmingCharacters(in: .whitespaces)
                    if rest.hasPrefix("{"), rest.hasSuffix("}"), (try? JSONSerialization.jsonObject(with: Data(rest.utf8))) is [String: Any] {
                        if !execute([String(text[..<space]), rest]) { ok = false }
                        continue
                    }
                }
                guard let words = split(text) else {
                    FileHandle.standardError.write(Data("An unclosed quote in: \(text) (a JSON object goes after the tool's name as it is, or in single quotes)\n".utf8))
                    ok = false; badWords = true
                    continue
                }
                if !execute(words) { ok = false }
            }
            // What the script opened is closed with it, unless `--keep` (a single `--call` leaves its tab, for the next one to use).
            if !keep, !opened.isEmpty {
                _ = AgentLink.callOnce("close", ["tabs": opened], enabled: AgentAccess.enabled, client: "Backlight --call", socketPath: AgentAccess.socket, appPath: Bundle.main.bundleURL.path)
            }
            finish(ok)
        }
        finish(execute(rest))
    }

    private static func pretty(_ name: String) -> String {
        switch name.lowercased() {
        case "claude-code": return "Claude Code"
        case "claude-ai", "claude-desktop", "claude": return "Claude"
        case "agy", "antigravity", "antigravity-cli": return "Antigravity"
        case "gemini-cli": return "Gemini CLI"
        case "codex-mcp-client", "codex": return "ChatGPT / Codex"
        default:
            // The Claude app's agent mode names itself after the server.
            return name.lowercased().hasPrefix("local-agent-mode") ? "Claude app" : name
        }
    }

    private static func answer(_ id: Any, _ result: [String: Any]) {
        AgentLink.emit(["jsonrpc": "2.0", "id": id, "result": result])
    }
}

// MARK: - to the browser

/// The calls, several at a time when the agent sends them so (more tool calls in one turn): each
/// is written to the socket as it comes and answered by its id, by one thread that reads the
/// socket; none of it touches the main thread.
nonisolated enum AgentLink {
    private nonisolated(unsafe) static var lock = NSLock()
    private nonisolated(unsafe) static var connecting = NSLock()
    private nonisolated(unsafe) static var writing = NSLock()
    private nonisolated(unsafe) static var printing = NSLock()
    private nonisolated(unsafe) static var gate = DispatchSemaphore(value: 16)
    private nonisolated(unsafe) static var socket: Int32 = -1
    private nonisolated(unsafe) static var next = 1
    private nonisolated(unsafe) static var open: Set<Int32> = []

    private final class Waiter: @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
        let fd: Int32
        var reply: [String: Any]?
        init(fd: Int32) { self.fd = fd }
    }
    private nonisolated(unsafe) static var waiting: [Int: Waiter] = [:]

    private struct Carried: @unchecked Sendable { let id: Any; let arguments: [String: Any] }

    /// Sends one line to the agent.
    static func emit(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes, .sortedKeys]) else { return }
        data.append(0x0A)
        printing.lock()
        FileHandle.standardOutput.write(data)
        printing.unlock()
    }

    /// A call, run on a thread of its own (sixteen at most at once), answered when done.
    static func start(id: Any, tool: String, arguments: [String: Any], enabled: Bool, client: String, socketPath: String, appPath: String) {
        let carried = Carried(id: id, arguments: arguments)
        gate.wait()
        // Handed to the browser here, in the order the agent sent the calls (this runs on the thread that reads
        // them): calls sent together, such as three clicks in one turn, would otherwise reach it in whatever order
        // their threads happened to run, and be done in that order.
        let sent = enabled ? submit(tool, carried.arguments, client: client, socketPath: socketPath, appPath: appPath) : nil
        lock.withLock { asked["\(id)"] = (sent?.id ?? 0, sent?.fd ?? -1) }
        DispatchQueue.global().async {
            let reply: (parts: [[String: Any]], failed: Bool)
            switch sent.map({ outcome(of: $0.waiter) }) {
            case .answered(let parts, let failed)?: reply = (parts, failed)
            case .lost? where !mayRepeat(tool, carried.arguments): reply = unknown(tool)
            // Never written, never begun, or one that only looks: asked again.
            case .lost?, .unrun?, nil: reply = call(tool, carried.arguments, enabled: enabled, client: client, socketPath: socketPath, appPath: appPath, asked: "\(carried.id)")
            }
            // One taken back wants no answer.
            if !finished(carried.id) { emit(["jsonrpc": "2.0", "id": carried.id, "result": ["content": reply.parts, "isError": reply.failed]]) }
            gate.signal()
        }
    }

    /// The calls the agent has asked and not been answered, by its own number for them: the browser's, and the socket.
    private nonisolated(unsafe) static var asked: [String: (id: Int, fd: Int32)] = [:]
    private nonisolated(unsafe) static var takenBack: Set<String> = []

    /// The agent has taken a call back (`notifications/cancelled`): the browser is told, and stops at its next step.
    static func cancel(_ id: Any) {
        let key = "\(id)"
        // Held while it is looked up and written: a socket is closed under the same lock (`drop`), so its number can't have
        // become another file's in between.
        writing.lock()
        defer { writing.unlock() }
        guard let call = lock.withLock({ () -> (id: Int, fd: Int32)? in
            guard let call = asked[key] else { return nil }
            takenBack.insert(key)
            return open.contains(call.fd) ? call : nil
        }), let data = try? JSONSerialization.data(withJSONObject: ["cancel": call.id]) else { return }
        _ = AgentWire.write(data, to: call.fd)
    }

    /// The call is over; true when it had been taken back.
    private static func finished(_ id: Any) -> Bool {
        lock.withLock {
            asked["\(id)"] = nil
            return takenBack.remove("\(id)") != nil
        }
    }

    /// A call written to the browser, and what its answer is waited on.
    private struct Sent: @unchecked Sendable { let waiter: Waiter; let fd: Int32; let id: Int }

    /// The call written to the browser's socket now; nil when that wasn't possible (`call` then does it, with its retries).
    private static func submit(_ tool: String, _ arguments: [String: Any], client: String, socketPath: String, appPath: String) -> Sent? {
        guard connect(launching: true, socketPath: socketPath, appPath: appPath) else { return nil }
        lock.lock()
        let id = next
        next += 1
        let fd = socket
        let waiter = Waiter(fd: fd)
        waiting[id] = waiter
        lock.unlock()
        guard let data = try? JSONSerialization.data(withJSONObject: request(id, tool, arguments, client)) else {
            lock.lock(); waiting[id] = nil; lock.unlock()
            return nil
        }
        writing.lock()
        let sent = AgentWire.write(data, to: fd)
        writing.unlock()
        guard sent else {
            lock.lock(); waiting[id] = nil; lock.unlock()
            drop(fd)
            return nil
        }
        return Sent(waiter: waiter, fd: fd, id: id)
    }

    /// How a call that was written ended. `lost`: the socket went before the answer came, and whether it was done isn't
    /// known. `unrun`: the browser says it did not begin it (it was handing over to an update), and drops the socket.
    private enum Outcome { case answered([[String: Any]], Bool), unrun, lost }

    private static func outcome(of waiter: Waiter) -> Outcome {
        waiter.semaphore.wait()
        guard let reply = waiter.reply else { return .lost }
        if reply["unrun"] as? Bool == true {
            // Not closed here: the lines after this one say the same of the other calls, which would be told that it isn't
            // known whether they were done. The browser closes it.
            lock.withLock { if socket == waiter.fd { socket = -1 } }
            return .unrun
        }
        missedLast = reply["missed"] as? Bool ?? false
        return .answered(reply["content"] as? [[String: Any]] ?? [], reply["error"] as? Bool ?? false)
    }

    /// The tools that may be sent a second time when it isn't known whether the first was done: they only look
    /// (AgentTools.onlyLooking). A click sent again is a second click: it went three times to a browser that took the
    /// call and was gone before it answered.
    nonisolated(unsafe) static var again: Set<String> = []

    private static func mayRepeat(_ tool: String, _ arguments: [String: Any]) -> Bool {
        // `table` follows a Next button when it is given one.
        again.contains(tool) && arguments["next"] == nil
    }

    private static func unknown(_ tool: String) -> (parts: [[String: Any]], failed: Bool) {
        failure("Backlight took this `\(tool)` and the connection ended before it answered, so it isn't known whether it was done. It was not sent again. Look first (`read_page`, `screenshot`, `tabs`) whether it happened, then decide.")
    }

    /// This program's own word for itself, the same over a reconnection: the tab it opened last is kept by it.
    private static let session = UUID().uuidString

    /// `resends`: an answer of "unrun" is understood.
    private static func request(_ id: Int, _ tool: String, _ arguments: [String: Any], _ client: String) -> [String: Any] {
        ["id": id, "tool": tool, "args": arguments, "client": client, "session": session, "resends": true]
    }

    /// Whether the last answer was a plain "no" (nothing found, the wait ran out): `--call` ends with status 4 for it.
    nonisolated(unsafe) static var missedLast = false

    /// One call, waited for, for `--call`.
    static func callOnce(_ tool: String, _ arguments: [String: Any], enabled: Bool, client: String, socketPath: String, appPath: String) -> (parts: [[String: Any]], failed: Bool) {
        call(tool, arguments, enabled: enabled, client: client, socketPath: socketPath, appPath: appPath)
    }

    private static func failure(_ text: String) -> (parts: [[String: Any]], failed: Bool) {
        ([["type": "text", "text": text]], true)
    }

    private static func call(_ tool: String, _ arguments: [String: Any], enabled: Bool, client: String, socketPath: String, appPath: String, asked key: String? = nil) -> (parts: [[String: Any]], failed: Bool) {
        guard enabled else {
            return failure("The agent isn't let into Backlight: the person turns that on in Backlight's Settings › Agents. Tell them; don't try another way.")
        }
        // Once more if the browser went away in between (quit and reopened).
        for attempt in 0..<2 {
            guard connect(launching: attempt == 0, socketPath: socketPath, appPath: appPath) else { break }
            lock.lock()
            let id = next
            next += 1
            let fd = socket
            let waiter = Waiter(fd: fd)
            // Taken back while it waited to be sent again; else it can be from now on, by its new number.
            if let key {
                guard !takenBack.contains(key) else { lock.unlock(); return failure("Taken back.") }
                asked[key] = (id, fd)
            }
            waiting[id] = waiter
            lock.unlock()
            guard let data = try? JSONSerialization.data(withJSONObject: request(id, tool, arguments, client)) else {
                lock.lock(); waiting[id] = nil; lock.unlock()
                return failure("That call couldn't be written down.")
            }
            writing.lock()
            let sent = AgentWire.write(data, to: fd)
            writing.unlock()
            if sent {
                switch outcome(of: waiter) {
                case .answered(let parts, let failed): return (parts, failed)
                case .lost where !mayRepeat(tool, arguments): return unknown(tool)
                case .unrun: continue
                case .lost: break
                }
            } else {
                lock.lock(); waiting[id] = nil; lock.unlock()
            }
            drop(fd)
        }
        if lastConnectError == EPERM || lastConnectError == EACCES {
            return failure("The system doesn't let this program connect to Backlight (\(String(cString: strerror(lastConnectError))): \(socketPath)). Backlight is probably running; the shell this runs in is sandboxed. Tell the person: the sandbox has to allow that socket (or the command has to run outside it).")
        }
        return failure("Backlight isn't answering. It may not be open, or the agent may have just been turned off in its Settings › Agents.")
    }

    /// The socket given up, and every call waiting on it let go to try again.
    private static func drop(_ fd: Int32) {
        lock.lock()
        // Closed once only, by whichever of the threads gets here first: a number closed
        // twice may by then be another socket's.
        let mine = open.remove(fd) != nil
        if socket == fd { socket = -1 }
        let stuck = waiting.filter { $0.value.fd == fd }
        for (id, waiter) in stuck { waiting[id] = nil; waiter.semaphore.signal() }
        lock.unlock()
        guard mine else { return }
        // Shut first: a write that is held up ends, and lets go of the lock.
        shutdown(fd, SHUT_RDWR)
        writing.withLock { Darwin.close(fd) }
    }

    /// Connected to the running browser, opening it (behind everything)
    /// when it isn't running. One thread at a time does it.
    private static func connect(launching: Bool, socketPath: String, appPath: String) -> Bool {
        connecting.lock()
        defer { connecting.unlock() }
        lock.lock()
        let there = socket >= 0
        lock.unlock()
        if there { return true }
        if reach(socketPath) { return true }
        // Told no by the system (a sandbox that keeps the shell from this socket): starting Backlight would not help.
        if lastConnectError == EPERM || lastConnectError == EACCES { return false }
        guard launching else { return false }
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        // Woken this way it shows no window and no Dock icon until a person asks for it (Headless).
        launcher.arguments = ["-g", appPath, "--args", "--woken-by-agent"]
        guard (try? launcher.run()) != nil else { return false }
        for _ in 0..<40 {
            usleep(500_000)
            if reach(socketPath) { return true }
        }
        return false
    }

    nonisolated(unsafe) private static var lastConnectError: Int32 = 0

    private static func reach(_ path: String) -> Bool {
        guard var address = AgentWire.address(path) else { return false }
        let fd = AgentWire.socket()
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            lastConnectError = errno
            Darwin.close(fd)
            return false
        }
        lock.lock()
        socket = fd
        open.insert(fd)
        lock.unlock()
        // The answers come back on this thread, each to the call that has its id.
        Thread.detachNewThread {
            var pending = Data()
            while let line = AgentWire.line(from: fd, pending: &pending) {
                guard let reply = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let id = reply["id"] as? Int else { continue }
                lock.lock()
                let waiter = waiting.removeValue(forKey: id)
                lock.unlock()
                waiter?.reply = reply
                waiter?.semaphore.signal()
            }
            drop(fd)
        }
        return true
    }
}
