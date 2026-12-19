import Foundation

/// The command `backlight` in a terminal: `backlight --call click label=Order`, `backlight --mcp`. The program is the app's own
/// (Backlight.app/Contents/MacOS/Backlight), so there is nothing to install and nothing to keep in step with the app: a small script for
/// it in ~/.local/bin (a folder a person owns, where Claude Code and others put theirs; no password), made at launch and made
/// again whenever the app is somewhere else than it says. If no shell file of theirs puts that folder on the PATH, one
/// line is added to the login file, once.
enum CommandLink {
    static let name = "backlight"
    private static let marker = "# Written by Backlight: runs the app's own program, as `backlight`."
    private static let pathMarker = "# Added by Backlight: puts the `backlight` command on the PATH."

    /// At launch. Only the person's own Backlight does it (a test copy with another identity would take the link from it),
    /// and not one woken by an agent, which has no window and should be quick; `cli.testHome` stands in for the home folder in tests.
    static func ensure() {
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
    private static func link(_ program: String, home: URL) {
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
        Debug.log("cli", "\(name) written for \(program)")
        path(home)
    }

    /// ~/.local/bin on the PATH: looked for in the files a shell reads, and put into the login file of the person's shell
    /// when none of them names it (and no more than once: a line they take out is not put back).
    private static func path(_ home: URL) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "cli.pathChecked") else { return }
        defaults.set(true, forKey: "cli.pathChecked")
        let files = [".zshenv", ".zprofile", ".zshrc", ".bash_profile", ".bashrc", ".profile"]
        for file in files {
            if let text = try? String(contentsOf: home.appendingPathComponent(file), encoding: .utf8), text.contains(".local/bin") { return }
        }
        let shell = (ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") as NSString
        let login: String
        switch shell.lastPathComponent {
        case "zsh": login = ".zprofile"
        case "bash": login = ".bash_profile"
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
        Debug.log("cli", "~/.local/bin put on the PATH in \(login)")
    }
}
