import AppKit
import AVFoundation

private final class Flipped: NSView {
    override var isFlipped: Bool { true }
}

private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// A recording's play button: plays or pauses it in Cryo, and shows pause while it's the one playing.
private final class PlayButton: NSButton {
    private let url: URL

    init(_ url: URL) {
        self.url = url
        super.init(frame: .zero)
        title = ""
        imagePosition = .imageOnly
        isBordered = false
        symbolConfiguration = .init(pointSize: 16, weight: .regular)
        contentTintColor = .secondaryLabelColor
        target = self
        action = #selector(toggle)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: Player.changed, object: nil)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func toggle() { Player.shared.toggle(url) }

    @objc private func refresh() {
        let on = Player.shared.playing == url && Player.shared.isPlaying
        image = NSImage(systemSymbolName: on ? "pause.circle.fill" : "play.circle", accessibilityDescription: on ? "Pause" : "Play")
    }
}

/// A meeting in the list: click opens the transcript, the play button plays the audio.
/// The list's overlay scrollbar lies over the rows' right edge and catches clicks there even while it's hidden (and
/// nothing tells code when it's showing). A button under it, the play button, gets the click; elsewhere the scrollbar does.
private final class ListScroll: NSScrollView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit is NSScroller, let under = contentView.hitTest(convert(point, from: superview)), under is NSButton else { return hit }
        return under
    }
}

/// With no action the row is locked: no hover, no click (a meeting still being transcribed). Right-click shows `menu`,
/// built when it's asked for.
private final class Row: NSView {
    private let action: (() -> Void)?
    private let makeMenu: () -> NSMenu

    init(_ content: NSView, action: (() -> Void)?, menu: @escaping () -> NSMenu) {
        self.action = action
        makeMenu = menu
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        if action != nil {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with _: NSEvent) { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor }
    override func mouseExited(with _: NSEvent) { layer?.backgroundColor = nil }
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { action?() } }
    override func menu(for _: NSEvent) -> NSMenu? { makeMenu() }
}

/// The menu bar popover, built like Floe's: a plain panel that only closes on an outside click, Esc or the icon.
final class Tray: NSObject {
    var onRecord: () -> Void = {}
    var onStop: () -> Void = {}
    /// Live captions: starts recording first if needed.
    var onLive: () -> Void = {}
    var onSettings: () -> Void = {}
    /// Open the meetings window, on this transcript if one is given.
    var onOpen: (URL?) -> Void = { _ in }
    var onDelete: (Meeting) -> Void = { _ in }
    var onRetry: (Meeting) -> Void = { _ in }
    /// Not the one being recorded or transcribed.
    var canDelete: (Meeting) -> Bool = { _ in false }

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let glint = Glint()
    private var started = false
    private var transcribing: String?
    private var progress: String?
    private weak var progressLabel: NSTextField?
    private let recordTitle = label("Record")
    // What's being recorded, one short line each: the mic by name, and the Mac's own audio when that's on.
    private let micIcon = symbol("mic.fill", size: 10)
    private let micName = label("", size: 11)
    private let systemLine = iconLabel(symbol("speaker.wave.2.fill", size: 10), label("System audio", size: 11, color: .secondaryLabelColor))
    private let recordButton = FlatButton("Record", primary: true, height: 24, target: nil, action: #selector(recordClicked))
    private let liveButton = FlatButton("", symbol: "captions.bubble", height: 24, target: nil, action: #selector(liveClicked))
    private let statusText = note("")
    private var statusCard: NSView!
    private var permissionCard: NSView!
    private let permissionText = note("")
    private let list = stack([], spacing: 0)
    private let scroll = ListScroll()
    private var listHeight: NSLayoutConstraint!
    private var meetings: [Meeting] = []
    private var shown = 0 // rows built so far; more are added 20 at a time as the list is scrolled down
    private var drawn: [String] = [] // the folder, then what each built row shows; unchanged means no rebuild
    private var monitors: [Any] = []
    private var clock: Timer?
    private var openedAt: TimeInterval = 0
    private var since: Date?

    private lazy var panel: KeyPanel = {
        let p = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let fx = NSVisualEffectView()
        fx.material = .menu
        fx.state = .active
        fx.maskImage = roundedMask(radius: 14)
        let content = makeContent()
        content.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: fx.topAnchor),
            content.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
            content.widthAnchor.constraint(equalToConstant: 300),
        ])
        p.contentView = fx
        return p
    }()

    override init() {
        super.init()
        if #available(macOS 27, *) {
            item.expandedInterfaceDelegate = self
        } else {
            item.button?.target = self
            item.button?.action = #selector(toggle)
            item.button?.sendAction(on: .leftMouseDown)
        }
        recordButton.target = self
        liveButton.target = self
        liveButton.toolTip = "Live transcript: see the words as they're said"
        liveButton.setAccessibilityLabel("Live")
        if let button = item.button { glint.attach(to: button) }
        _ = panel
    }

    /// `since` is when the current recording started. `transcribing` is the meeting being transcribed, whose row shows
    /// `status` as its progress; a `problem` shows in the card above the list instead.
    func update(recording since: Date?, transcribing: String?, status: String?, problem: Bool, meetings: [Meeting]) {
        self.since = since
        // Always the snowflake, with Floe's star at its corner: red while recording, icy blue while transcribing.
        let busy = transcribing != nil
        item.button?.image = NSImage(systemSymbolName: "snowflake",
                                     accessibilityDescription: since != nil ? "Cryo, recording" : busy ? "Cryo, transcribing" : "Cryo")
        glint.red = since != nil
        glint.set(since != nil || busy, animated: started) // no twinkle for the state Cryo starts in
        started = true

        recordButton.title = since == nil ? "Record" : "Stop"
        showMic()
        tick()
        clock?.invalidate()
        clock = nil
        if since != nil {
            clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(clock!, forMode: .common)
        }

        // Progress lives in the meeting's own row; the card is only for problems.
        statusCard.isHidden = !problem || status == nil
        statusText.attributedStringValue = iconText("exclamationmark.triangle.fill", status ?? "", font: statusText.font!,
                                                    color: .systemOrange, size: 13, width: 16, lineBreak: .byWordWrapping)
        progress = problem ? nil : status
        self.transcribing = transcribing

        // Rebuild as many rows as were loaded, so the list keeps its length and scroll position, and only when
        // what they show changed: download progress updates the status many times a second.
        let keep = max(shown, 20)
        let drawn = [Meetings.folder.path] + meetings.prefix(keep).map(key)
        self.meetings = meetings
        if drawn != self.drawn { rebuild(keep) }
        progressLabel?.stringValue = progress ?? "Transcribing…" // in place: no rebuild for each progress step
        if panel.isVisible { place() }
    }

    private func rebuild(_ keep: Int) {
        shown = 0
        drawn = [Meetings.folder.path]
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if meetings.isEmpty {
            let empty = stack([note("No meetings yet. Recordings and transcripts go to \((Meetings.folder.path as NSString).abbreviatingWithTildeInPath).")])
            empty.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
            list.addArrangedSubview(empty)
            stretch(list)
        }
        load(upTo: keep)
        if let row = list.arrangedSubviews.first as? Row { listHeight.constant = 6 * row.fittingSize.height }
    }

    private func load(upTo n: Int) {
        let end = min(n, meetings.count)
        guard shown < end else { return }
        for m in meetings[shown..<end] {
            let r = row(m)
            list.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        drawn += meetings[shown..<end].map(key)
        shown = end
    }

    /// Everything a row shows, apart from the progress text, which is updated in place.
    private func key(_ m: Meeting) -> String {
        "\(m.name)\t\(m.name == transcribing)\t\(m.details)\t\(m.transcript != nil)\t\(m.audio?.path ?? "")\t\(m.audioDeleted.map { Meetings.left($0.timeIntervalSinceNow) } ?? "")"
    }

    /// Loads the next 20 rows once the list is scrolled within a screenful of its end.
    @objc private func scrolled() {
        let visible = scroll.contentView.bounds
        if visible.maxY > list.frame.height - visible.height { load(upTo: shown + 20) }
    }

    private func tick() {
        guard let since else { return recordTitle.stringValue = "Record" }
        let s = Int(Date().timeIntervalSince(since))
        recordTitle.stringValue = String(format: "Recording · %d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    /// Which mic, and whether it can be used. The mic is never opened just for the menu, so macOS's mic indicator only
    /// appears during a recording.
    /// Until both permissions are granted (a first run, or after Remove All Permissions), say so at the top.
    private func showPermissions() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let audio = SystemAudioAccess.status.map { $0 == .allowed } ?? true // unknown: don't nag
        permissionCard.isHidden = mic && audio
        permissionText.stringValue = !mic && !audio ? "Allow the microphone and system audio, so Cryo can record you and the call."
            : !mic ? "Allow the microphone, so Cryo can record you." : "Allow system audio, so Cryo can record the others on the call."
    }

    private func showMic() {
        showPermissions()
        let allowed = AVCaptureDevice.authorizationStatus(for: .audio)
        let name = Mic.current?.name
        let blocked = name != nil && (allowed == .denied || allowed == .restricted)
        // The icon already says "microphone": "MacBook Air Microphone" reads as "MacBook Air".
        let short = name.map { $0.hasSuffix(" Microphone") ? String($0.dropLast(11)) : $0 }
        let text = name == nil ? "No microphone found" : blocked ? "Microphone not allowed, see Settings" : short!
        let color: NSColor = name == nil || blocked ? .systemOrange : .secondaryLabelColor
        micName.stringValue = text
        micName.textColor = color
        micIcon.contentTintColor = color
        micName.toolTip = name
        systemLine.isHidden = !Meetings.systemAudio
    }

    private func row(_ m: Meeting) -> NSView {
        let title = label(Meetings.title(m.name))
        title.lineBreakMode = .byTruncatingTail // long names of dropped-in files
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let busy = m.name == transcribing, locked = busy || m.waiting
        let details = label(busy ? progress ?? "Transcribing…" : m.details, size: 11, color: .secondaryLabelColor)
        if busy { progressLabel = details }
        details.lineBreakMode = .byTruncatingTail
        details.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        details.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var line: [NSView] = [details]
        let left = m.audioDeleted?.timeIntervalSinceNow
        if let left, !locked { // how long until the audio is deleted, at the end of the line
            let caption = label("\(Meetings.left(left)) left", size: 11, color: Tray.urgency(left))
            caption.setContentCompressionResistancePriority(.required, for: .horizontal)
            line.append(caption)
        }
        let detailLine = stack(line, vertical: false, spacing: 8, align: .firstBaseline)
        detailLine.distribution = .fill // details take the slack, so the caption sits on the right
        let text = stack([title, detailLine], spacing: 1)
        stretch(text)
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let icon: NSView
        if busy { // the Mac's own spinner in place of the icon
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            icon = spinner
        } else {
            icon = symbol(m.transcript != nil && !locked ? "doc.text" : "hourglass", size: 14)
        }
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true // both icons take the same slot, so titles line up
        var views: [NSView] = [icon, text]
        if let audio = m.audio, !locked {
            let play = PlayButton(audio)
            play.toolTip = "Play or pause the recording" + (left.map { " · deleted for good in \(Meetings.left($0))" } ?? "")
            play.setContentHuggingPriority(.required, for: .horizontal)
            views.append(play)
        }
        let content = stack(views, vertical: false, spacing: 8)
        content.distribution = .fill // text takes the slack, so play buttons line up on the right
        return Row(content, action: locked ? nil : { [weak self] in
            guard let self else { return }
            close()
            onOpen(m.transcript)
        }, menu: { [weak self] in
            guard let self else { return NSMenu() }
            return meetingMenu([m], retry: { [weak self] in self?.onRetry($0) },
                               delete: canDelete(m) ? { [weak self] in self?.onDelete(m) } : nil)
        })
    }

    /// Red in the last hour before the audio is deleted, orange from "1 day" left.
    static func urgency(_ seconds: TimeInterval) -> NSColor {
        seconds < 3600 ? .systemRed : seconds < 2 * 86400 ? .systemOrange : .tertiaryLabelColor
    }

    private func makeContent() -> NSView {
        let mic = iconTile("mic.fill", .systemRed)
        micName.lineBreakMode = .byTruncatingTail
        micName.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let text = stack([recordTitle, iconLabel(micIcon, micName), systemLine], spacing: 2) // same icon slot, so the names line up
        text.setCustomSpacing(4, after: recordTitle)
        recordTitle.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        recordButton.widthAnchor.constraint(equalToConstant: 64).isActive = true
        liveButton.widthAnchor.constraint(equalToConstant: 26).isActive = true
        let actions = stack([liveButton, recordButton], vertical: false, spacing: 4)
        // The timer keeps its width; the mic name gives way. The text takes the slack, so the buttons sit on the right.
        recordTitle.setContentCompressionResistancePriority(.required, for: .horizontal)
        text.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let record = stack([mic, text, actions], vertical: false, spacing: 10)

        statusText.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusText.preferredMaxLayoutWidth = 240
        statusCard = Card(statusText, inset: 10)

        // Six rows high at most, fewer when there are fewer meetings; the card draws the background.
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        let doc = Flipped() // so the list starts at the top
        doc.translatesAutoresizingMaskIntoConstraints = false
        list.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        scroll.documentView = doc
        let clip = scroll.contentView
        listHeight = scroll.heightAnchor.constraint(lessThanOrEqualToConstant: 1000)
        let fit = scroll.heightAnchor.constraint(equalTo: list.heightAnchor)
        fit.priority = .init(700) // below the rows' compression resistance, so a long list scrolls instead of squashing
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: doc.topAnchor),
            list.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            listHeight, fit,
        ])
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        let meetings = Card(scroll, inset: 4)
        let buttons = stack([
            FlatButton("Meetings", symbol: "list.bullet", target: self, action: #selector(browse)),
            FlatButton("Settings", symbol: "gearshape", target: self, action: #selector(settings)),
            FlatButton("Quit", symbol: "power", target: NSApp, action: #selector(NSApplication.terminate)),
        ], vertical: false, spacing: 8)
        buttons.distribution = .fillEqually

        let review = FlatButton("Review", primary: true, height: 24, target: self, action: #selector(settings))
        review.widthAnchor.constraint(equalToConstant: 64).isActive = true
        permissionCard = Card(featureRow("exclamationmark.triangle.fill", "Permissions needed", permissionText, review, tint: .systemOrange), inset: 10)
        let root = stack([sectionTitle("Cryo"), permissionCard, Card(record, inset: 10), statusCard, sectionTitle("Meetings"), meetings, buttons], spacing: 8)
        root.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        for v in root.arrangedSubviews { v.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -20).isActive = true }
        return root
    }

    @objc private func recordClicked() {
        since == nil ? onRecord() : onStop()
    }

    @objc private func liveClicked() {
        close() // out of the way of the window it opens
        onLive()
    }

    @objc private func settings() {
        close()
        onSettings()
    }

    @objc private func browse() {
        close()
        onOpen(nil)
    }

    // MARK: Opening and closing, as in Floe

    @objc private func toggle() {
        panel.isVisible ? close() : open()
    }

    private func open() {
        showMic() // permissions or the default mic may have changed since; before place(), which sizes the panel
        place()
        panel.orderFrontRegardless()
        panel.makeKey()
        openedAt = ProcessInfo.processInfo.systemUptime
        if #unavailable(macOS 27) { item.button?.highlight(true) }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
                guard let self, e.timestamp > openedAt else { return }
                if #available(macOS 27, *) { close() } else if !onIcon { close() }
            }!,
            NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] e in
                guard let self, e.keyCode == 53 else { return e }
                close()
                return nil
            }!,
        ]
    }

    private var onIcon: Bool {
        item.button?.window?.frame.contains(NSEvent.mouseLocation) ?? false
    }

    private func close() {
        if #available(macOS 27, *) { item.expandedInterfaceSession?.cancel() }
        hide()
    }

    private func hide() {
        panel.orderOut(nil)
        if #unavailable(macOS 27) { item.button?.highlight(false) }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func place() {
        guard let bw = item.button?.window, let screen = bw.screen else { return }
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = panel.contentView?.fittingSize ?? .zero
        let v = screen.visibleFrame
        let x = min(max(bw.frame.midX - size.width / 2, v.minX + 8), v.maxX - size.width - 8)
        panel.setFrame(NSRect(x: x, y: bw.frame.minY - 6 - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }
}

@available(macOS 27, *)
extension Tray: NSStatusItemExpandedInterfaceDelegate {
    func statusItem(_ statusItem: NSStatusItem, didBegin session: NSStatusItemExpandedInterfaceSession) {
        open()
    }

    func statusItemDidEndExpandedInterfaceSession(_ statusItem: NSStatusItem, animated: Bool) {
        hide()
    }
}
