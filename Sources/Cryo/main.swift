import AppKit
import AVFoundation
import UserNotifications

final class App: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private let tray = Tray()
    private let settings = Settings()
    /// Shown as recording from the click on, while Recorder starts it on its own queue.
    private var recording: (name: String, since: Date)?
    private let calls = CallWatch()
    private var automatic = false // started because a browser took the mic: only these stop on their own
    private let browser = Browser()
    private var live: Live? // the current recording's live transcript, once the Live tab was picked for it
    private var recordsCall = false // the current recording has a system audio track
    /// The job being transcribed; the queue itself is in SQLite (Jobs).
    private var current: String?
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
        NotificationCenter.default.addObserver(forName: Meetings.liveChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refresh() // a recording's row opens its Live tab once there is one
        }
        tray.onDelete = { [weak self] in
            self?.delete($0)
            self?.browser.reload()
        }
        tray.onRetry = { [weak self] in
            self?.retry($0)
            self?.browser.reload()
        }
        tray.canDelete = { [weak self] in self?.canDelete($0) ?? false }
        browser.onDelete = { [weak self] in self?.delete($0) }
        browser.onRetry = { [weak self] in self?.retry($0) }
        browser.canDelete = { [weak self] in self?.canDelete($0) ?? false }
        browser.recording = { [weak self] in self?.recording?.name }
        browser.startLive = { [weak self] in self?.startLive($0) }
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
        // A job cut off by a quit or crash runs again, and failed ones while they have tries left.
        Jobs.recover()
        // Recordings left behind by a quit or crash mid-meeting get transcribed now; misclicks are dropped.
        for m in Meetings.all().reversed() where m.waiting && Recorder.keep(Meetings.pending.appendingPathComponent(m.name)) {
            Jobs.add(m.name, again: false)
        }
        watchFolder()
        pickUpDroppedFiles(index: false) // a fast launch: the index catches up with the next change in the folder
        refresh()
        next()
        AgentsPrompt.offer() // once, if a supported agent app isn't connected yet; checks in the background
        DispatchQueue.global(qos: .utility).async { Agents.updateSkill() } // Claude Code's copy follows this version
    }

    func applicationWillTerminate(_: Notification) {
        Recorder.stopNow() // finishes the files; the next launch transcribes them
    }

    private func refresh() {
        tray.update(recording: recording?.since, transcribing: current, status: status, problem: problem, meetings: Meetings.all())
    }

    // MARK: A meeting's menu

    /// Not while it's being recorded or transcribed.
    private func canDelete(_ m: Meeting) -> Bool { m.name != current && m.name != recording?.name }

    private func delete(_ m: Meeting) {
        guard canDelete(m) else { return }
        do {
            try Meetings.trash(m)
            if problem, status?.contains(Meetings.title(m.name)) == true { status = nil; problem = false } // its failure
        } catch {
            show(problem: "Couldn't delete \(Meetings.title(m.name)): \(error.localizedDescription)")
        }
        refresh()
    }

    private func retry(_ m: Meeting) {
        Jobs.add(m.name, source: m.waiting ? nil : m.audio)
        if problem { status = nil; problem = false }
        refresh()
        next()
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
                guard recording == nil else { return }
                Player.shared.stop() // system audio is recorded too, so a recording still playing would end up in this one
                let name = Meetings.newName()
                // The popup says Recording at once; the mic may take seconds to open (a Bluetooth headset in a call).
                recording = (name, Date())
                recordsCall = Meetings.systemAudio
                automatic = app != nil
                if problem { status = nil; problem = false }
                refresh()
                Recorder.start(into: Meetings.pending.appendingPathComponent(name), systemAudio: Meetings.systemAudio) { [self] error in
                    if let error {
                        if recording?.name == name {
                            recording = nil
                            automatic = false
                            live?.discard()
                            live = nil
                            browser.reload()
                        }
                        show(problem: error.localizedDescription)
                    } else if let app, recording?.name == name {
                        notify("recording-started", "Recording started", "\(app.name) is using the microphone", category: "recording")
                    }
                }
                browser.reload()
            }
        }
    }

    /// From the Meetings window's Live tab: transcribes the recording from now on, timed from its start like the
    /// full transcript. Its listener is queued after the recorder's start, so it works right after Record too.
    private func startLive(_ name: String) {
        guard let recording, recording.name == name, live == nil else { return }
        let begin = ProcessInfo.processInfo.systemUptime - Date().timeIntervalSince(recording.1)
        live = Live(name: name, systemAudio: recordsCall, begin: begin)
    }

    private func stop(byHand: Bool = true) {
        if automatic, byHand { calls.stoppedByHand() } // not again until the browser lets go of the mic
        automatic = false
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["recording-started"])
        guard let name = recording?.name else { return }
        recording = nil
        let live = live
        live?.stop() // it transcribes the last words, then lets go of the models
        self.live = nil
        refresh()
        Recorder.stop(Meetings.pending.appendingPathComponent(name)) { [self] keep in
            if keep { Jobs.add(name) } else { live?.discard() }
            refresh()
            browser.reload()
            next()
        }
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
            let failed = Jobs.failures(), queued = Set(Jobs.queued())
            for m in Meetings.all() where (m.transcript == nil || Meetings.stale(m)) && !m.waiting && m.name != current && !queued.contains(m.name) {
                guard let file = m.audio else { continue }
                let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                // The same file failed: not again until it's replaced (or Try Again), so a bad file can't loop.
                if let at = failed[m.name]?.at, max(changed, Meetings.added(file) ?? .distantPast) < at { continue }
                if Date().timeIntervalSince(changed) < 3 { copying = true } else { Jobs.add(m.name, source: file) }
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

    /// One at a time, oldest first. The job is marked running in Jobs, so `cryo mcp` won't delete or replace it meanwhile.
    private func next() {
        guard current == nil, let job = Jobs.take() else { return }
        current = job.name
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
                Jobs.finish(job.name, error: reason) // a failure stays listed, for get_transcript and list_meetings
                browser.reload() // an open Meetings window shows the new transcript
                if let failure {
                    show(problem: failure + (failure.hasSuffix(".") ? "" : ".") + " Right-click it to try again or delete it.")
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
