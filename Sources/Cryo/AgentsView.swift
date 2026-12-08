import AppKit

/// What connecting does, for the Agents section and the first-run prompt.
func agentsIntro() -> NSView {
    stack([label("Let Claude read and search your meetings."),
           note("Ask things like “What did we decide about pricing last week?” or “Summarize yesterday’s standup.”")], spacing: 2)
}

/// One row per Claude app: its state, and a button to connect Cryo to it, update or remove it.
final class AgentRows: NSObject {
    private(set) var views: [NSView] = []
    /// After each Connect, Remove or refresh, with every client's state.
    var onChange: ([Agents.State]) -> Void = { _ in }
    private let clients = Array(Agents.Client.allCases)
    private var states: [Agents.State]
    private var status: [NSTextField] = [], main: [FlatButton] = [], remove: [FlatButton] = []
    private var busy: Set<Int> = [], restart: Set<Int> = []

    override init() {
        states = clients.map { _ in .notInstalled }
        super.init()
        for (i, c) in clients.enumerated() {
            let s = note(""), m = FlatButton("Connect", primary: true, height: 24, target: self, action: #selector(primary))
            let r = FlatButton("Remove", height: 24, target: self, action: #selector(removeTapped))
            for b in [m, r] {
                b.tag = i
                b.isHidden = true
                b.widthAnchor.constraint(equalToConstant: 72).isActive = true
            }
            let slot = NSStackView()
            slot.setViews([m, r], in: .trailing)
            slot.widthAnchor.constraint(equalToConstant: 84).isActive = true
            let code = c == .claudeCode
            views.append(featureRow(code ? "terminal.fill" : "bubble.left.and.text.bubble.right.fill", c.name, s, slot,
                                    tint: code ? .systemOrange : .systemBrown))
            status.append(s)
            main.append(m)
            remove.append(r)
        }
    }

    /// Reads every client's state off the main thread, then updates the rows.
    func refresh() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let s = clients.map(Agents.state), running = Agents.claudeDesktopRunning
            DispatchQueue.main.async { [self] in
                if !running { restart.removeAll() }
                apply(s)
            }
        }
    }

    func apply(_ s: [Agents.State]) {
        for i in clients.indices where !busy.contains(i) { show(i, s[i]) }
        onChange(states)
    }

    private func show(_ i: Int, _ state: Agents.State, error: String? = nil) {
        states[i] = state
        if state != .connected { restart.remove(i) }
        let pending = restart.contains(i)
        status[i].stringValue = error ?? (pending ? "Restart Claude Desktop to finish" : {
            switch state {
            case .notInstalled: "Not installed"
            case .notConnected: "Not connected"
            case .connected: "Connected"
            case .outdated: "Set up for another copy of Cryo"
            }
        }())
        status[i].textColor = error != nil || pending ? .systemOrange : .secondaryLabelColor
        main[i].title = pending ? "Restart" : state == .outdated ? "Update" : "Connect"
        main[i].isHidden = !(pending || state == .notConnected || state == .outdated)
        remove[i].isHidden = pending || state != .connected
    }

    @objc private func primary(_ b: NSButton) {
        let i = b.tag, c = clients[i]
        if restart.contains(i) {
            restart.remove(i)
            return run(i, "Restarting Claude Desktop…") { Agents.restartClaudeDesktop(); return false }
        }
        run(i, "Connecting…") {
            try Agents.connect(c)
            return c == .claudeDesktop && Agents.claudeDesktopRunning // it only reads its config at launch
        }
    }

    @objc private func removeTapped(_ b: NSButton) {
        let c = clients[b.tag]
        run(b.tag, "Removing…") { try Agents.remove(c); return false }
    }

    /// Runs `work` off the main thread (it may start a process), then shows the new state or what went wrong.
    private func run(_ i: Int, _ doing: String, _ work: @escaping () throws -> Bool) {
        busy.insert(i)
        status[i].stringValue = doing
        status[i].textColor = .secondaryLabelColor
        main[i].isHidden = true
        remove[i].isHidden = true
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var failure: String?, needsRestart = false
            do { needsRestart = try work() } catch { failure = error.localizedDescription }
            let state = Agents.state(clients[i])
            DispatchQueue.main.async { [self] in
                busy.remove(i)
                if needsRestart { restart.insert(i) }
                show(i, state, error: failure)
                onChange(states)
            }
        }
    }
}

/// Offers, once, to connect Cryo to the Claude apps that are installed but not connected to it.
enum AgentsPrompt {
    private static var window: NSWindow?
    private static var rows: AgentRows?

    /// Checks off the main thread and shows the prompt afterwards, so launch isn't slowed.
    static func offer() {
        guard !UserDefaults.standard.bool(forKey: "offeredAgents") else { return }
        DispatchQueue.global(qos: .utility).async {
            let states = Agents.Client.allCases.map(Agents.state)
            guard states.contains(where: { $0 == .notConnected || $0 == .outdated }) else { return }
            DispatchQueue.main.async { show(states) }
        }
    }

    private static func show(_ states: [Agents.State]) {
        UserDefaults.standard.set(true, forKey: "offeredAgents")
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        let rows = AgentRows()
        rows.apply(states)
        let done = FlatButton("Not Now", height: 28, target: w, action: #selector(NSWindow.performClose(_:)))
        done.widthAnchor.constraint(equalToConstant: 84).isActive = true
        rows.onChange = { done.title = $0.contains(.connected) ? "Done" : "Not Now" }
        rows.onChange(states)

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.widthAnchor.constraint(equalToConstant: 48).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let header = stack([icon, label("Connect Cryo to Claude", size: 17, weight: .semibold)], vertical: false, spacing: 12)
        let list = stack(Array(rows.views.map { [$0, divider()] }.joined().dropLast()), spacing: 9)
        stretch(list)
        let footer = NSStackView()
        footer.setViews([done], in: .trailing)
        let root = stack([header, agentsIntro(), Card(list, inset: 10), footer], spacing: 12)
        root.setCustomSpacing(14, after: header)
        root.edgeInsets = NSEdgeInsets(top: 40, left: 16, bottom: 16, right: 16) // clears the traffic lights
        for v in root.arrangedSubviews { v.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -32).isActive = true }
        root.widthAnchor.constraint(equalToConstant: 420).isActive = true

        w.title = "Connect Cryo to Claude"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.backgroundColor = .windowBackgroundColor
        w.contentView = root
        w.center()
        window = w
        self.rows = rows
        NSApp.activate()
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }
}
