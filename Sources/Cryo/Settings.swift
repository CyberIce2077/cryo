import AppKit
import AVFoundation
import ServiceManagement

/// A dashed card that takes audio and video files dragged onto it.
private final class DropZone: NSView {
    var onDrop: ([URL]) -> Void = { _ in }
    private let border = CAShapeLayer()
    private var over = false { didSet { needsDisplay = true } }

    init(_ content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.addSublayer(border)
        border.fillColor = nil
        border.lineWidth = 1.5
        border.lineDashPattern = [6, 4]
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = (over ? NSColor.controlAccentColor.withAlphaComponent(0.12) : .controlBackgroundColor).cgColor
        border.strokeColor = (over ? NSColor.controlAccentColor : .separatorColor).cgColor
    }

    override func layout() {
        super.layout()
        border.path = CGPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), cornerWidth: 10, cornerHeight: 10, transform: nil)
    }

    private func files(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { Meetings.media.contains($0.pathExtension.lowercased()) }
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation {
        over = !files(info).isEmpty
        return over ? .copy : []
    }

    override func draggingExited(_: NSDraggingInfo?) { over = false }

    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        over = false
        let urls = files(info)
        if !urls.isEmpty { onDrop(urls) }
        return !urls.isEmpty
    }
}

/// Lays its content out from the top, so the scrolling Settings window starts at the top.
private final class TopDown: NSView {
    override var isFlipped: Bool { true }
}

final class Settings: NSObject {
    var onImport: ([URL]) -> Void = { _ in }
    var onChange: () -> Void = {}
    /// The meetings folder changed: watch the new one.
    var onFolder: () -> Void = {}

    private var window: NSWindow?
    private var micAllowed: NSView!
    private var micAllow: NSView!
    private var audioAllowed: NSView!
    private var audioAllow: NSView!
    private let micPicker = NSPopUpButton()
    private let keepPicker = NSPopUpButton()
    private let keepChoices = [(1, "1 day"), (7, "7 days"), (30, "30 days"), (0, "Forever")]
    private let transcriptPicker = NSPopUpButton()
    private let folderPath = note("")
    private lazy var agents = AgentRows() // built with the window
    private var appSwitches: [NSSwitch] = []
    private let transcriptChoices = [(7, "1 week"), (30, "1 month"), (90, "3 months"), (182, "6 months"), (365, "1 year"), (730, "2 years"), (0, "Forever")]

    func show() {
        if window == nil { window = makeWindow() }
        refresh()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless() // activation can be refused; never open behind other windows
    }

    func refresh() {
        guard window != nil else { return }
        folderPath.stringValue = (Meetings.folder.path as NSString).abbreviatingWithTildeInPath
        let granted = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        micAllowed.isHidden = !granted
        micAllow.isHidden = granted
        let audio = SystemAudioAccess.status == .allowed
        audioAllowed.isHidden = !audio
        audioAllow.isHidden = audio

        // Mics come and go (AirPods, USB), so the list is rebuilt each time.
        micPicker.removeAllItems()
        var current = AudioDeviceID(0)
        _ = Mic.get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, &current)
        micPicker.addItem(withTitle: "Default" + (Mic.device(current).map { " (\($0.name))" } ?? ""))
        for d in Mic.all {
            micPicker.addItem(withTitle: d.name)
            micPicker.lastItem?.representedObject = d.uid
        }
        micPicker.selectItem(at: max(micPicker.itemArray.firstIndex { $0.representedObject as? String == Mic.choice } ?? 0, 0))
        keepPicker.selectItem(at: keepChoices.firstIndex { $0.0 == Meetings.keepDays } ?? 1)
        transcriptPicker.selectItem(at: transcriptChoices.firstIndex { $0.0 == Meetings.keepTranscriptDays } ?? 4)
        agents.refresh()
    }

    private func makeWindow() -> NSWindow {
        func group(_ title: String, _ rows: [NSView], footer: NSView? = nil) -> [NSView] {
            let body = stack(Array(rows.map { [$0, divider()] }.joined().dropLast()), spacing: 9)
            stretch(body)
            return [sectionTitle(title), Card(body, inset: 10)] + (footer.map { [$0] } ?? [])
        }
        func picker(_ p: NSPopUpButton, _ action: Selector) -> NSPopUpButton {
            p.controlSize = .small
            p.font = .systemFont(ofSize: 12)
            p.target = self
            p.action = action
            p.widthAnchor.constraint(equalToConstant: 180).isActive = true
            return p
        }

        // Import: drop a file or choose one.
        let choose = FlatButton("Choose File…", height: 24, target: self, action: #selector(chooseFile))
        choose.widthAnchor.constraint(equalToConstant: 110).isActive = true
        let hint = note("Cryo transcribes it and adds it to your meetings. Files you add to the Meetings folder are picked up too.")
        hint.alignment = .center
        let drop = DropZone(stack([symbol("square.and.arrow.down", size: 22), label("Drop audio or video here", weight: .medium), hint, choose],
                                  spacing: 6, align: .centerX))
        drop.onDrop = { [weak self] in self?.onImport($0) }

        // Permissions: "Allowed" with a check once granted, otherwise an Allow button.
        func permission(_ action: Selector) -> (allowed: NSView, allow: NSView, status: NSView) {
            let allowed = stack([symbol("checkmark.circle.fill", size: 12, color: .systemGreen), label("Allowed", size: 12, color: .secondaryLabelColor)],
                                vertical: false, spacing: 4)
            let allow = FlatButton("Allow", primary: true, height: 24, target: self, action: action)
            allow.widthAnchor.constraint(equalToConstant: 64).isActive = true
            let status = NSStackView()
            status.setViews([allowed, allow], in: .trailing)
            status.widthAnchor.constraint(equalToConstant: 84).isActive = true
            return (allowed, allow, status)
        }
        let mic = permission(#selector(allowMic)), audio = permission(#selector(askSystemAudio))
        (micAllowed, micAllow, audioAllowed, audioAllow) = (mic.allowed, mic.allow, audio.allowed, audio.allow)
        let micStatus = mic.status, open = audio.status
        // A permission switched in System Settings shows up as soon as the user is back.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        let remove = NSButton(title: "Remove All Permissions…", target: self, action: #selector(removePermissions))
        remove.isBordered = false
        remove.font = .systemFont(ofSize: 12)
        remove.contentTintColor = .systemRed
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let permissionsFooter = stack([spacer, remove], vertical: false)
        permissionsFooter.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 4, right: 4)

        let system = NSSwitch()
        system.controlSize = .small
        system.state = Meetings.systemAudio ? .on : .off
        system.target = self
        system.action = #selector(toggleSystemAudio)

        // Automatic recording: a master switch, then one per browser (each greyed while the master is off).
        func toggle(_ on: Bool, _ action: Selector) -> NSSwitch {
            let sw = NSSwitch()
            sw.controlSize = .small
            sw.state = on ? .on : .off
            sw.target = self
            sw.action = action
            return sw
        }
        appSwitches = AutoRecord.apps.enumerated().map { i, app in
            let sw = toggle(AutoRecord.isOn(app), #selector(toggleApp))
            sw.tag = i
            sw.isEnabled = AutoRecord.enabled
            return sw
        }
        let appRows = zip(AutoRecord.apps, appSwitches).map { app, sw -> NSView in
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIDs[0]) // later IDs are helpers
            let missing = note("Not installed")
            missing.isHidden = url != nil
            let row = featureRow("globe", app.name, missing, sw, tint: .systemGray) as! NSStackView
            if let url { // the browser's own icon in place of the tile
                let image = NSWorkspace.shared.icon(forFile: url.path)
                image.size = NSSize(width: 30, height: 30) // the icon's own padding leaves its shape tile-sized
                let icon = NSImageView(image: image)
                icon.imageScaling = .scaleNone
                icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
                icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
                row.arrangedSubviews[0].removeFromSuperview()
                row.insertArrangedSubview(icon, at: 0)
            }
            return row
        }

        let login = NSSwitch()
        login.controlSize = .small
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        login.target = self
        login.action = #selector(toggleLogin)

        for (_, title) in keepChoices { keepPicker.addItem(withTitle: title) }
        for (_, title) in transcriptChoices { transcriptPicker.addItem(withTitle: title) }
        // Any other MCP client: the command to add by hand.
        let command = note(mcpCommand)
        command.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        command.isSelectable = true
        let copy = FlatButton("Copy", height: 24, target: self, action: #selector(copyCommand))
        copy.widthAnchor.constraint(equalToConstant: 64).isActive = true
        let otherText = stack([label("Other apps"), note("Add it as a stdio MCP server in the app’s settings"), command], spacing: 1)
        otherText.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let other = stack([iconTile("point.3.connected.trianglepath.dotted", .systemIndigo), otherText, copy], vertical: false, spacing: 10)

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.widthAnchor.constraint(equalToConstant: 48).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let header = stack([icon, stack([label("Cryo", size: 17, weight: .semibold),
                                         label("Version \(version)", size: 11, color: .secondaryLabelColor)], spacing: 1)],
                           vertical: false, spacing: 12)

        let root = stack(
            [header, sectionTitle("Import"), drop] + group("Permissions", [
                featureRow("mic.fill", "Microphone", note("Records your side of the meeting"), micStatus, tint: .systemRed),
                featureRow("speaker.wave.2.fill", "System Audio Recording", note("Records the others on the call"), open, tint: .systemPurple),
            ], footer: permissionsFooter) + group("Recording", [
                featureRow("mic", "Record from", note("Your side of the meeting"), picker(micPicker, #selector(micChanged)), tint: .systemOrange),
                featureRow("speaker.wave.2", "Record system audio", note("The others on the call, and anything else your Mac plays"), system, tint: .systemPurple),
            ]) + group("Automatic recording", [
                featureRow("record.circle", "Record calls automatically", note("Starts when a browser uses the microphone, stops when the call ends"),
                           toggle(AutoRecord.enabled, #selector(toggleAutoRecord)), tint: .systemRed),
            ] + appRows) + group("Storage", [
                featureRow("folder.fill", "Meetings folder", folderPath, changeButton, tint: .systemCyan),
                featureRow("clock.arrow.circlepath", "Keep recordings", note("Audio is then deleted for good"), picker(keepPicker, #selector(keepChanged)), tint: .systemBlue),
                featureRow("doc.text", "Keep transcripts", note("Older transcripts are deleted for good"), picker(transcriptPicker, #selector(keepTranscriptsChanged)), tint: .systemTeal),
            ]) + group("Agents", [agentsIntro()] + agents.views + [other]) + group("System", [
                featureRow("power", "Launch at login", note("Start Cryo when you log in"), login, tint: .systemGray),
            ]),
            spacing: 8)
        root.setCustomSpacing(14, after: header)
        root.edgeInsets = NSEdgeInsets(top: 40, left: 16, bottom: 16, right: 16) // clears the traffic lights
        for v in root.arrangedSubviews { v.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -32).isActive = true }
        root.widthAnchor.constraint(equalToConstant: 420).isActive = true

        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: true)
        w.title = "Cryo Settings"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.backgroundColor = .windowBackgroundColor
        // Taller than some screens, so it scrolls; the window is as tall as the content, up to the screen's height.
        let doc = TopDown()
        doc.translatesAutoresizingMaskIntoConstraints = false
        root.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(root)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: doc.topAnchor), root.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            root.leadingAnchor.constraint(equalTo: doc.leadingAnchor), root.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
        ])
        w.contentView = scroll
        root.layoutSubtreeIfNeeded()
        let room = (NSScreen.main?.visibleFrame.height ?? 900) - 40
        w.setContentSize(NSSize(width: 420, height: (min(root.fittingSize.height, room) * 0.7).rounded())) // shorter; the rest scrolls
        w.center()
        return w
    }

    /// The stdio command any MCP client runs.
    private var mcpCommand: String {
        (Agents.command.contains(" ") ? "\"\(Agents.command)\"" : Agents.command) + " mcp"
    }

    @objc private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio, .movie]
        panel.beginSheetModal(for: window!) { [weak self] r in
            if r == .OK { self?.onImport(panel.urls) }
        }
    }

    /// While macOS's permission prompt is up, Cryo isn't the active app, and afterwards macOS goes back to the previous
    /// app, which would bury this window (Cryo has no Dock icon to bring it back). So it floats until the user is back.
    private func stayVisible() {
        guard let window else { return }
        window.level = .floating
        var back: NSObjectProtocol?
        let settle = { [weak self] in
            window.level = .normal
            if let back { NotificationCenter.default.removeObserver(back) }
            back = nil
            self?.refresh()
        }
        back = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in settle() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { if back != nil { settle() } }
    }

    @objc private func allowMic() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            stayVisible()
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async {
                    self.refresh()
                    self.onChange()
                    self.show() // answered: bring Settings back to the front
                }
            }
        } else {
            openSystemSettings("Privacy_Microphone")
        }
    }

    /// Brings up macOS's own prompt; after "Don't Allow" macOS won't ask again, so then the settings page opens instead.
    /// macOS's prompt, or, once it's been declined (macOS won't ask again), its settings page.
    @objc private func askSystemAudio() {
        guard SystemAudioAccess.status != .denied else { return openSystemSettings("Privacy_ScreenCapture") }
        stayVisible()
        SystemAudioAccess.request { [weak self] _ in
            self?.refresh()
            self?.show() // answered: bring Settings back to the front
        }
    }

    /// Opens a privacy page in System Settings, and brings Cryo's Settings back once System Settings is closed or left.
    private func openSystemSettings(_ anchor: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!)
        let center = NSWorkspace.shared.notificationCenter
        var watch: [NSObjectProtocol] = []
        let back: (Notification) -> Void = { [weak self] n in
            guard (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == "com.apple.systempreferences" else { return }
            watch.forEach(center.removeObserver)
            watch = []
            self?.show()
        }
        watch = [center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main, using: back),
                 center.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main, using: back)]
    }

    @objc private func micChanged() {
        Mic.choice = micPicker.selectedItem?.representedObject as? String
        onChange()
    }

    @objc private func keepChanged() {
        Meetings.keepDays = keepChoices[keepPicker.indexOfSelectedItem].0
        Meetings.purgeAudio()
        onChange()
    }

    private var changeButton: NSView {
        let b = FlatButton("Change…", height: 24, target: self, action: #selector(chooseFolder))
        b.widthAnchor.constraint(equalToConstant: 84).isActive = true
        return b
    }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Choose where Cryo keeps recordings and transcripts"
        panel.directoryURL = Meetings.folder
        panel.beginSheetModal(for: window!) { [weak self] r in
            guard r == .OK, let url = panel.url else { return }
            DispatchQueue.main.async { self?.moveFolder(to: url) } // after the panel's sheet has gone
        }
    }

    /// Cryo doesn't move meetings itself, so if the old folder still has some, say so before switching.
    private func moveFolder(to new: URL) {
        let old = Meetings.folder
        guard new.standardizedFileURL != old.standardizedFileURL else { return }
        // Count both kinds of file, so it's clear transcripts are left behind too, not just recordings.
        let kept = Meetings.all(in: old).filter { !$0.waiting }
        let transcripts = kept.filter { $0.transcript != nil }.count, recordings = kept.filter { $0.audio != nil }.count
        let left = transcripts + recordings
        func use() {
            Meetings.folder = new
            refresh()
            onFolder()
            onChange()
        }
        guard left > 0 else { return use() }
        let name = { (url: URL) in (url.path as NSString).abbreviatingWithTildeInPath }
        let alert = NSAlert()
        alert.alertStyle = .warning
        let counts = [(transcripts, "transcript"), (recordings, "recording")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        alert.messageText = "\(name(old)) still has \(counts.joined(separator: " and "))"
        alert.informativeText = "Cryo only looks in one folder. After the change, these meetings won't show in Cryo or be "
            + "available to agents, and their recordings won't be cleaned up. Move the files into \(name(new)) first, "
            + "then change the folder."
        alert.addButton(withTitle: "Show Old Folder")
        alert.addButton(withTitle: "Change Anyway")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window!) { r in
            if r == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([old]) }
            if r == .alertSecondButtonReturn { use() }
        }
    }

    @objc private func keepTranscriptsChanged() {
        Meetings.keepTranscriptDays = transcriptChoices[transcriptPicker.indexOfSelectedItem].0
        Meetings.purgeTranscripts()
        onChange()
    }

    @objc private func copyCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(mcpCommand, forType: .string)
    }

    @objc private func toggleSystemAudio(_ sw: NSSwitch) {
        Meetings.systemAudio = sw.state == .on // takes effect from the next recording
        onChange()
    }

    @objc private func toggleAutoRecord(_ sw: NSSwitch) {
        AutoRecord.enabled = sw.state == .on
        for s in appSwitches { s.isEnabled = AutoRecord.enabled }
        onChange()
    }

    @objc private func toggleApp(_ sw: NSSwitch) {
        AutoRecord.set(AutoRecord.apps[sw.tag], on: sw.state == .on)
        onChange()
    }

    @objc private func removePermissions() {
        let alert = NSAlert()
        alert.messageText = "Remove all permissions?"
        alert.informativeText = "Cryo gives up Microphone and System Audio Recording access and quits. "
            + "Open it again to allow them; you’ll be asked again when you next record."
        alert.addButton(withTitle: "Remove and Quit").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        // Return means Cancel: a keypress meant for something else (e.g. a macOS prompt) must never remove permissions.
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        alert.beginSheetModal(for: window!) { r in
            guard r == .alertFirstButtonReturn else { return }
            // Without a bundle id, tccutil would reset every app's permissions.
            if let id = Bundle.main.bundleIdentifier {
                try? Process.run(URL(fileURLWithPath: "/usr/bin/tccutil"), arguments: ["reset", "All", id]).waitUntilExit()
            }
            NSApp.terminate(nil)
        }
    }

    @objc private func toggleLogin(_ sw: NSSwitch) {
        do {
            try sw.state == .on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        } catch {
            sw.state = sw.state == .on ? .off : .on
            NSAlert(error: error).runModal()
        }
    }
}
