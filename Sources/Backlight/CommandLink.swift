import Foundation

/// The command `backlight` in a terminal: `backlight --call click label=Order`, `backlight --mcp`. The program is the app's own
/// (Backlight.app/Contents/MacOS/Backlight), so there is nothing to install and nothing to keep in step with the app: a small script for
/// it in ~/.local/bin (a folder a person owns, where Claude Code and others put theirs; no password), made at launch and made
/// again whenever the app is somewhere else than it says. If no shell file of theirs puts that folder on the PATH, one
/// line is added to the login file, once.
enum CommandLink {
    nonisolated static let name = "backlight"
    private nonisolated static let marker = "# Written by Backlight: runs the app's own program, as `backlight`."
    private nonisolated static let pathMarker = "# Added by Backlight: puts the `backlight` command on the PATH."

    /// At launch. Only the person's own Backlight does it (a test copy with another identity would take the link from it),
    /// and not one woken by an agent, which has no window and should be quick; `cli.testHome` stands in for the home folder in tests.
    /// Settings › Agents › Command line. On unless the person turned it off.
    static let key = "cli.enabled"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func ensure() {
        // Of no use before an agent is let in (the command is refused without it), and then nothing of the person's is touched.
        guard enabled, AgentAccess.enabled else { return }
        let home: URL
        if let test = UserDefaults.standard.string(forKey: "cli.testHome") {
            home = URL(fileURLWithPath: test)
        } else if Bundle.main.bundleIdentifier == "com.mbahakeskin.backlight", !Headless.on {
            home = FileManager.default.homeDirectoryForCurrentUser
        } else {
            return
        }
        guard let program = Bundle.main.executableURL?.resolvingSymlinksInPath().path else { return }
        DispatchQueue.global(qos: .utility).async { link(program, home: home) }
    }

    /// A short script, not a symbolic link: run by a link, the program takes the folder the link is in for its own, and its
    /// bundle (Info.plist, the core library) is not found. The script runs the program by its real path; it is written again
    /// whenever that path is not the one in it (the app moved).
    private nonisolated static func link(_ program: String, home: URL) {
        let manager = FileManager.default
        let folder = home.appendingPathComponent(".local/bin")
        let file = folder.appendingPathComponent(name)
        let quoted = "'" + program.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = "#!/bin/sh\n\(marker)\nexec \(quoted) \"$@\"\n"
        if let old = try? String(contentsOf: file, encoding: .utf8) {
            if old == script { path(home); return }
            // Only a script of ours is replaced: another file of that name is somebody else's.
            guard old.contains(marker) else { return }
        } else if manager.fileExists(atPath: file.path) || (try? manager.destinationOfSymbolicLink(atPath: file.path)) != nil {
            return
        }
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? Data(script.utf8).write(to: file, options: .atomic)) != nil else { return }
        try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        note("\(name) written for \(program)")
        path(home)
    }

    /// ~/.local/bin on the PATH: looked for in the files a shell reads, and put into the login file of the person's shell
    /// when none of them names it (and no more than once: a line they take out is not put back).
    private nonisolated static func path(_ home: URL) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "cli.pathChecked") else { return }
        let files = [".zshenv", ".zprofile", ".zlogin", ".zshrc", ".bash_profile", ".bash_login", ".bashrc", ".profile"]
        for file in files {
            // A line that is not a comment: one that is commented out puts nothing on the PATH.
            guard let text = try? String(contentsOf: home.appendingPathComponent(file), encoding: .utf8) else { continue }
            if text.split(separator: "\n").contains(where: { $0.contains(".local/bin") && !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }) {
                defaults.set(true, forKey: "cli.pathChecked")
                return
            }
        }
        let shell = (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") as NSString
        let login: String
        switch shell.lastPathComponent {
        case "zsh": login = ".zprofile"
        case "bash":
            // Bash reads the first of these that exists: making .bash_profile beside an existing .profile would hide it.
            let existing = [".bash_profile", ".bash_login", ".profile"].first { FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path) }
            login = existing ?? ".bash_profile"
        default: return
        }
        let url = home.appendingPathComponent(login)
        let line = "\n\(pathMarker)\nexport PATH=\"$HOME/.local/bin:$PATH\"\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
        defaults.set(true, forKey: "cli.pathChecked")
        note("~/.local/bin put on the PATH in \(login)")
    }

    /// Debug's log is the main thread's.
    private nonisolated static func note(_ text: String) { DispatchQueue.main.async { Debug.log("cli", text) } }

    /// Turned off: the script goes, if it is ours, and the line put in the login file, if it is ours.
    static func remove() {
        let home = homeFolder()
        DispatchQueue.global(qos: .utility).async {
            let file = home.appendingPathComponent(".local/bin/\(name)")
            if let text = try? String(contentsOf: file, encoding: .utf8), text.contains(marker) { try? FileManager.default.removeItem(at: file) }
            for login in [".zprofile", ".bash_profile", ".bash_login", ".profile"] {
                let url = home.appendingPathComponent(login)
                guard let text = try? String(contentsOf: url, encoding: .utf8), text.contains(pathMarker) else { continue }
                var lines = text.components(separatedBy: "\n")
                if let at = lines.firstIndex(of: pathMarker) {
                    lines.removeSubrange(at..<min(at + 2, lines.count))
                    if at > 0, lines[at - 1].isEmpty { lines.remove(at: at - 1) }
                }
                try? Data(lines.joined(separator: "\n").utf8).write(to: url)
            }
            UserDefaults.standard.removeObject(forKey: "cli.pathChecked")
        }
    }

    /// Whether the script is there now, for Settings.
    static var installed: Bool {
        let file = homeFolder().appendingPathComponent(".local/bin/\(name)")
        return (try? String(contentsOf: file, encoding: .utf8))?.contains(marker) == true
    }

    private static func homeFolder() -> URL {
        UserDefaults.standard.string(forKey: "cli.testHome").map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
    }
}
