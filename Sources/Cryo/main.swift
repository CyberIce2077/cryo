import AppKit
import AVFoundation
import UserNotifications

final class App: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let tray = Tray()
    private let settings = Settings()
    private var recorder: Recorder?
    private var recording: (name: String, since: Date)?
    private let calls = CallWatch()
    private var automatic = false // started because a browser took the mic: only these stop on their own
    private let browser = Browser()
    /// Waiting to be transcribed, oldest first. `source` is a file to import; recordings already have their tracks.
    private var queue: [(name: String, source: URL?)] = []
    private var current: String?
    /// When each failed; not retried until the next launch or until its file is replaced, so a bad file can't loop.
    private var failed: [String: Date] = [:]
    private var status: String?
    private var problem = false
    private var watcher: DispatchSourceFileSystemObject?
    private var scan: DispatchWorkItem?
    private let indexing = DispatchQueue(label: "cryo.index", qos: .utility)

    func applicationDidFinishLaunching(_: Notification) {
        tray.onRecord = { [weak self] in self?.record() }
        tray.onStop = { [weak self] in self?.stop() }
        tray.onSettings = { [weak self] in self?.settings.show() }
        tray.onOpen = { [weak self] in self?.browser.show(selecting: $0) }
        browser.onChange = { [weak self] in self?.refresh() }
        calls.onStart = { [weak self] in self?.record($0) }
        calls.onStop = { [weak self] in
            guard let self, automatic else { return }
            stop(byHand: false)
            // Otherwise the red star and the mic dot just vanish, and it looks like Cryo kept recording.
            notify("recording-stopped", "Recording stopped", "The call ended. Cryo is transcribing it now.")
        }
        calls.start()
        settings.onChange = { [weak self] in self?.refresh() }
        Mic.observe { [weak self] in // a headset plugged in: the menu and Settings show the new mic right away
            self?.refresh()
            self?.settings.refresh()
        }
        settings.onFolder = { [weak self] in
            self?.watchFolder()
            self?.pickUpDroppedFiles()
        }
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(identifier: "recording", actions: [UNNotificationAction(identifier: "stop", title: "Stop")], intentIdentifiers: []),
        ])
        Meetings.purgeAudio()
        Meetings.purgeTranscripts()
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Meetings.purgeAudio()
            Meetings.purgeTranscripts()
            self?.refresh()
        }
        // Everything that failed is tried again now, so the reasons left for `cryo mcp` are out of date.
        try? FileManager.default.removeItem(at: Meetings.failures())
        Meetings.setTranscribing(nil)
        // Recordings left behind by a quit or crash mid-meeting get transcribed now.
        for m in Meetings.all().reversed() where m.waiting { enqueue(m.name) }
        watchFolder()
        pickUpDroppedFiles(index: false) // a fast launch: the index catches up with the next change in the folder
        refresh()
        next()
        AgentsPrompt.offer() // once, if a supported agent app isn't connected yet; checks in the background
        DispatchQueue.global(qos: .utility).async { Agents.updateSkill() } // Claude Code's copy follows this version
    }

    func applicationWillTerminate(_: Notification) {
        recorder?.stop() // finishes the files; the next launch transcribes them
    }

    private func refresh() {
        tray.update(recording: recording?.since, transcribing: current, status: status, problem: problem, meetings: Meetings.all())
    }

    private func show(problem message: String) {
        status = message
        problem = true
        refresh()
    }

    // MARK: Recording

    /// `app`: started on its own because that browser took the mic for a call.
    private func record(_ app: AutoRecord.App? = nil) {
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async { [self] in
                guard granted else {
                    show(problem: "Cryo needs the microphone. Turn it on in System Settings → Privacy & Security → Microphone.")
                    if app == nil { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!) }
                    return
                }
                guard recorder == nil else { return }
                Player.shared.stop() // system audio is recorded too, so a recording still playing would end up in this one
                let name = Meetings.newName()
                do {
                    recorder = try Recorder(into: Meetings.pending.appendingPathComponent(name), systemAudio: Meetings.systemAudio)
                    recording = (name, Date())
                    automatic = app != nil
                    if let app { notify("recording-started", "Recording started", "\(app.name) is using the microphone", category: "recording") }
                    if problem { status = nil; problem = false }
                    refresh()
                } catch {
                    try? FileManager.default.removeItem(at: Meetings.pending.appendingPathComponent(name))
                    show(problem: error.localizedDescription)
                }
            }
        }
    }

    private func stop(byHand: Bool = true) {
        if automatic, byHand { calls.stoppedByHand() } // not again until the browser lets go of the mic
        automatic = false
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["recording-started"])
        recorder?.stop()
        recorder = nil
        if let name = recording?.name { enqueue(name) }
        recording = nil
        refresh()
        next()
    }

    // MARK: Importing

    private func watchFolder() {
        watcher?.cancel()
        try? FileManager.default.createDirectory(at: Meetings.folder, withIntermediateDirectories: true)
        let fd = open(Meetings.folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in self?.pickUpDroppedFiles(after: 1) }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    /// Audio and video without a transcript, or replaced since, get one. A file still being copied in (changed in the
    /// last few seconds) is left for a later look. Any change in the folder (a transcript written, re-done, deleted,
    /// cleaned up or edited) also updates the search index, in the background.
    private func pickUpDroppedFiles(after delay: Double = 0, index: Bool = true) {
        scan?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            var copying = false
            for m in Meetings.all() where (m.transcript == nil || Meetings.stale(m)) && !m.waiting {
                guard let file = m.audio else { continue }
                let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if let at = failed[m.name], max(changed, Meetings.added(file) ?? .distantPast) < at { continue } // same file failed
                if Date().timeIntervalSince(changed) < 3 { copying = true } else { enqueue(m.name, source: file) }
            }
            if copying { pickUpDroppedFiles(after: 3) }
            if index { indexing.async { Index.sync() } }
            refresh()
            next()
        }
        scan = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Transcribing

    private func enqueue(_ name: String, source: URL? = nil) {
        guard current != name, !queue.contains(where: { $0.name == name }) else { return }
        queue.append((name, source))
    }

    /// One at a time, in order.
    private func next() {
        queue.removeAll { $0.source.map { !FileManager.default.fileExists(atPath: $0.path) } ?? false } // deleted while it waited
        guard current == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        current = job.name
        Meetings.setTranscribing(job.name) // so `cryo mcp` won't delete or replace it meanwhile
        Meetings.setFailure(nil, of: job.name)
        status = "Transcribing…"
        problem = false
        refresh()
        Task {
            var failure: String?, reason: String?
            do {
                try await Transcriber.run(job.name, source: job.source) { message in
                    DispatchQueue.main.async { [self] in
                        guard current != nil, !problem, status != message else { return } // download progress fires often
                        status = message
                        refresh()
                    }
                }
            } catch {
                reason = error.localizedDescription
                failure = "Couldn't transcribe \(Meetings.title(job.name)): \(error.localizedDescription)"
            }
            DispatchQueue.main.async { [self] in
                current = nil
                Meetings.setTranscribing(nil)
                if let failure {
                    failed[job.name] = Date()
                    Meetings.setFailure(reason, of: job.name) // for get_transcript and list_meetings
                    show(problem: failure + " Cryo tries again the next time it starts.")
                } else {
                    status = nil
                    refresh()
                    let details = Meetings.all().first { $0.name == job.name }.map { " · " + $0.details } ?? ""
                    notify(job.name, "Transcript ready", Meetings.title(job.name) + details, info: ["name": job.name])
                }
                next()
            }
        }
    }

    private func notify(_ id: String, _ title: String, _ body: String, category: String = "", info: [String: String] = [:]) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.categoryIdentifier = category
            content.userInfo = info
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        if response.actionIdentifier == "stop", automatic {
            stop()
        } else if let name = response.notification.request.content.userInfo["name"] as? String {
            browser.show(selecting: Meetings.folder.appendingPathComponent(name + ".md"))
        }
        done()
    }

    func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner])
    }
}

// One binary, two jobs: `cryo mcp` serves transcripts to agents over stdio, anything else runs the menu bar app.
switch CommandLine.arguments.dropFirst().first {
case "mcp":
    MCP.run()
case "--help", "-h", "help":
    print("""
    Cryo \(version)
      cryo        run the menu bar app
      cryo mcp    run the MCP server on stdin/stdout so agents can read your meeting transcripts
    """)
default:
    // pkill, `make install`, upgrades and logout send SIGTERM; quit properly so a recording's files get finished.
    signal(SIGTERM, SIG_IGN)
    let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    sigterm.setEventHandler { NSApp.terminate(nil) }
    sigterm.resume()
    let app = NSApplication.shared
    // Cryo has no menu bar of its own, but its windows still need the standard shortcuts: copy and paste, select all,
    // find (⌘F, ⌘G, ⇧⌘G) and close.
    let edit = NSMenu(title: "Edit")
    for (title, action, key, tag) in [
        ("Undo", Selector(("undo:")), "z", 0), ("Redo", Selector(("redo:")), "Z", 0),
        ("Cut", #selector(NSText.cut(_:)), "x", 0), ("Copy", #selector(NSText.copy(_:)), "c", 0),
        ("Paste", #selector(NSText.paste(_:)), "v", 0), ("Select All", #selector(NSText.selectAll(_:)), "a", 0),
        ("Find…", #selector(NSTextView.performFindPanelAction(_:)), "f", NSTextFinder.Action.showFindInterface.rawValue),
        ("Find Next", #selector(NSTextView.performFindPanelAction(_:)), "g", NSTextFinder.Action.nextMatch.rawValue),
        ("Find Previous", #selector(NSTextView.performFindPanelAction(_:)), "G", NSTextFinder.Action.previousMatch.rawValue),
        ("Close", #selector(NSWindow.performClose(_:)), "w", 0),
    ] as [(String, Selector, String, Int)] {
        edit.addItem(withTitle: title, action: action, keyEquivalent: key).tag = tag
    }
    let menu = NSMenu()
    menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
    app.mainMenu = menu
    let delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
