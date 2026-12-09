import AppKit

/// Connects Cryo's MCP server to Claude Code (through its `claude` CLI, plus Cryo's skill) and Claude Desktop (through its config file).
enum Agents {
    enum Client: CaseIterable {
        case claudeCode, claudeDesktop
        var name: String { self == .claudeCode ? "Claude Code" : "Claude Desktop" }
    }
    /// outdated: a "cryo" entry exists but runs a different command.
    enum State: Equatable { case notInstalled, notConnected, connected, outdated }

    static var home = FileManager.default.homeDirectoryForCurrentUser
    private static let desktopID = "com.anthropic.claudefordesktop"
    private static var appOverride: URL??
    /// Looked up on every read, so installing Claude Desktop while Cryo runs shows up. Tests set it.
    static var claudeDesktopApp: URL? {
        get {
            if let o = appOverride { return o }
            let fallback = URL(fileURLWithPath: "/Applications/Claude.app")
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: desktopID)
                ?? (FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil)
        }
        set { appOverride = .some(newValue) }
    }

    /// The stable path agents should run, so updates and rebuilds don't break the connection.
    static var command: String = ["/opt/homebrew/bin/cryo", "/usr/local/bin/cryo", "/Applications/Cryo.app/Contents/MacOS/Cryo"]
        .first { FileManager.default.isExecutableFile(atPath: $0) } ?? Bundle.main.executablePath ?? "cryo"

    /// The skill that teaches agents to use Cryo (recaps, promises, call prep, transcribing files), shipped in the app.
    static var skill: URL? = Bundle.main.url(forResource: "SKILL", withExtension: "md")
    private static var skillFile: URL { home.appendingPathComponent(".claude/skills/cryo/SKILL.md") }

    /// Claude Code's copy of the skill, written on Connect. Rewritten whenever it differs from this version's, so it
    /// follows Cryo's updates.
    static func installSkill() throws {
        guard let skill, let data = try? Data(contentsOf: skill), (try? Data(contentsOf: skillFile)) != data else { return }
        try FileManager.default.createDirectory(at: skillFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: skillFile, options: .atomic)
    }

    /// At launch: brings the skill up to date for Claude Code when Cryo is connected there (also for connections made
    /// before the skill shipped).
    static func updateSkill() {
        if FileManager.default.fileExists(atPath: skillFile.path) || state(.claudeCode) == .connected { try? installSkill() }
    }

    /// The skill as a zip of a "cryo" folder holding SKILL.md, the layout apps take skill uploads in (Claude Desktop).
    static func saveSkill(to zip: URL) throws {
        guard let skill else { throw Failure("This copy of Cryo has no skill file.") }
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent("cryo-skill-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir.appendingPathComponent("cryo"), withIntermediateDirectories: true)
        try fm.copyItem(at: skill, to: dir.appendingPathComponent("cryo/SKILL.md"))
        try? fm.removeItem(at: zip)
        guard run("/usr/bin/ditto", ["-c", "-k", "--keepParent", dir.appendingPathComponent("cryo").path, zip.path], timeout: 10)?.status == 0 else {
            throw Failure("Couldn't save the skill to \(zip.path).")
        }
    }

    private static var desktopConfig: URL { home.appendingPathComponent("Library/Application Support/Claude/claude_desktop_config.json") }

    static func state(_ c: Client) -> State {
        guard c == .claudeCode ? cli != nil : claudeDesktopApp != nil else { return .notInstalled }
        let file = c == .claudeCode ? home.appendingPathComponent(".claude.json") : desktopConfig
        guard let data = try? Data(contentsOf: file), let json = try? JSONSerialization.jsonObject(with: data) as? JSON,
              let entry = (json["mcpServers"] as? JSON)?["cryo"] as? JSON else { return .notConnected }
        let runs = ([entry["command"] as? String ?? ""] + (entry["args"] as? [String] ?? [])).joined(separator: " ")
        return runs == "\(command) mcp" ? .connected : .outdated
    }

    static func connect(_ c: Client) throws {
        switch c {
        case .claudeCode:
            _ = try claude(["mcp", "remove", "cryo", "--scope", "user"])
            let r = try claude(["mcp", "add", "cryo", "--scope", "user", "--", command, "mcp"])
            if r.status != 0 { throw Failure(short(r.err) ?? "Claude Code couldn't add Cryo.") }
            try installSkill()
        case .claudeDesktop:
            try editDesktop { $0["cryo"] = ["command": command, "args": ["mcp"]] }
        }
    }

    static func remove(_ c: Client) throws {
        switch c {
        case .claudeCode:
            let r = try claude(["mcp", "remove", "cryo", "--scope", "user"])
            if r.status != 0 && state(.claudeCode) != .notConnected { throw Failure(short(r.err) ?? "Claude Code couldn't remove Cryo.") }
            try? FileManager.default.removeItem(at: skillFile)
            rmdir(skillFile.deletingLastPathComponent().path) // only when empty: never anything the user put there
        case .claudeDesktop:
            guard FileManager.default.fileExists(atPath: desktopConfig.path) else { return }
            try editDesktop { $0["cryo"] = nil }
        }
    }

    static var claudeDesktopRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: desktopID).isEmpty }

    /// Returns at once; quits Claude Desktop in the background, waits up to 5 s, then opens it again.
    static func restartClaudeDesktop() {
        DispatchQueue.global().async {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: desktopID)
            guard let app = running.first?.bundleURL ?? claudeDesktopApp else { return }
            running.forEach { $0.terminate() }
            for _ in 0..<50 where claudeDesktopRunning { Thread.sleep(forTimeInterval: 0.1) }
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// Changes only the mcpServers entries the closure touches, after copying the file to a backup.
    /// A file that isn't valid JSON is left alone rather than replaced.
    private static func editDesktop(_ change: (inout JSON) -> Void) throws {
        let fm = FileManager.default
        var json: JSON = [:]
        if fm.fileExists(atPath: desktopConfig.path) {
            let data = try Data(contentsOf: desktopConfig)
            if !data.isEmpty {
                guard let parsed = try? JSONSerialization.jsonObject(with: data) as? JSON else {
                    throw Failure("Claude Desktop's settings file isn't valid JSON, so Cryo left it alone. Fix or delete \(desktopConfig.path), then try again.")
                }
                json = parsed
            }
            try data.write(to: desktopConfig.appendingPathExtension("cryo-backup"))
        }
        var servers = json["mcpServers"] as? JSON ?? [:]
        change(&servers)
        json["mcpServers"] = servers
        try fm.createDirectory(at: desktopConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: desktopConfig, options: .atomic)
    }

    // MARK: The claude CLI

    private static let lock = NSLock()
    private static var found: [String: String] = [:] // by home, so tests never reuse the real one

    /// GUI apps don't get the shell's PATH: try the usual install places, then ask the login shell.
    static var cli: String? {
        lock.lock(); defer { lock.unlock() }
        let h = home.path
        if let hit = found[h] { return hit }
        let usual = ["\(h)/.claude/local/claude", "\(h)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                     "\(h)/.npm-global/bin/claude", "\(h)/.bun/bin/claude"]
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        guard let path = usual.first(where: FileManager.default.isExecutableFile) ?? ["-lc", "-lic"].lazy.compactMap({ flag -> String? in
            let line = run(shell, [flag, "command -v claude"], timeout: 3)?.out.split(separator: "\n").last.map(String.init) ?? ""
            return line.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: line) ? line : nil
        }).first else { return nil }
        found[h] = path
        return path
    }

    private static func claude(_ args: [String]) throws -> (status: Int32, out: String, err: String) {
        guard let cli else { throw Failure("Claude Code's claude command wasn't found.") }
        // npm installs are node scripts: give them a PATH with Homebrew's node.
        let env = ["HOME": home.path, "PATH": "\((cli as NSString).deletingLastPathComponent):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        guard let r = run(cli, args, timeout: 30, env: env) else { throw Failure("Claude Code didn't respond.") }
        return r
    }

    /// Output goes to files, not pipes: a shell's background children can hold a pipe open and hang the read.
    private static func run(_ exe: String, _ args: [String], timeout: TimeInterval, env: [String: String] = [:]) -> (status: Int32, out: String, err: String)? {
        let fm = FileManager.default, out = fm.temporaryDirectory.appendingPathComponent("cryo-\(UUID().uuidString)"), err = out.appendingPathExtension("err")
        guard fm.createFile(atPath: out.path, contents: nil), fm.createFile(atPath: err.path, contents: nil),
              let o = try? FileHandle(forWritingTo: out), let e = try? FileHandle(forWritingTo: err) else { return nil }
        defer { try? o.close(); try? e.close(); try? fm.removeItem(at: out); try? fm.removeItem(at: err) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
        (p.standardInput, p.standardOutput, p.standardError) = (FileHandle.nullDevice, o, e)
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return nil }
        if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); return nil }
        let read = { (u: URL) in ((try? String(contentsOf: u, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        return (p.terminationStatus, read(out), read(err))
    }

    /// The first line of a CLI error, kept short enough for a settings row.
    private static func short(_ err: String) -> String? {
        let line = err.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return line.isEmpty ? nil : line.count > 140 ? String(line.prefix(139)) + "…" : line
    }
}
