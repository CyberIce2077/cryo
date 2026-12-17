import AppKit

/// Cryo's meetings window: a filterable list on the left, the selected transcript on the right.
/// Copy puts the Markdown on the clipboard, ready to paste into an agent.
final class Browser: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate, NSMenuDelegate {
    /// Moves one meeting to the Trash (the app knows what's being recorded or transcribed).
    var onDelete: (Meeting) -> Void = { _ in }
    var onRetry: (Meeting) -> Void = { _ in }
    var canDelete: (Meeting) -> Bool = { _ in false }
    /// The meeting being recorded, if any.
    var recording: () -> String? = { nil }
    /// The Live tab was picked for the meeting being recorded: its live transcript starts, if it isn't running yet.
    var startLive: (String) -> Void = { _ in }
    private var window: NSWindow?
    /// Under the title: Transcript or Live, for the meeting being recorded and any with a live transcript.
    private let tabs = NSSegmentedControl(labels: ["Transcript", "Live"], trackingMode: .selectOne, target: nil, action: nil)
    private let heading = label("", size: 18)
    private let header = NSStackView()
    private var tab: Int? // picked by hand for this meeting; nil: Live until there's a transcript
    private var tabFor: [String] = [] // the selection `tab` belongs to: a reload (Try Again, a job ending) keeps it
    private var file: URL? // what the text shows
    private var page: String? // which meeting and tab, so a redraw of the same one keeps its scroll position
    private let table = List()
    private let search = NSSearchField()
    private let period = NSPopUpButton()
    private let text = NSTextView.scrollableTextView()
    private var all: [Meeting] = [], shown: [Meeting] = []
    private lazy var trash = FlatButton("Delete", symbol: "trash", height: 28, target: self, action: #selector(remove))
    private lazy var reveal = FlatButton("Show in Finder", symbol: "folder", height: 28, target: self, action: #selector(showInFinder))
    private lazy var play = FlatButton("Play", symbol: "play.fill", height: 28, target: self, action: #selector(playAudio))
    private lazy var pause = FlatButton("Pause", symbol: "pause.fill", height: 28, target: self, action: #selector(playAudio))
    private let time = label("", size: 11, color: .secondaryLabelColor) // elapsed / total, while it's loaded in the player
    private lazy var find = FlatButton("", symbol: "magnifyingglass", height: 28, target: self, action: #selector(performFindPanelAction(_:)))
    private lazy var copy = FlatButton("Copy", symbol: "doc.on.doc", primary: true, height: 28, target: self, action: #selector(copyTranscript))

    func show(selecting md: URL?) {
        let window = self.window ?? make()
        self.window = window
        all = Meetings.all() // the app keeps the search index in sync in the background
        if md != nil {
            search.stringValue = ""
            period.selectItem(at: 0)
        }
        filter()
        if let name = md?.deletingPathExtension().lastPathComponent, let row = shown.firstIndex(where: { $0.name == name }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        } else if table.selectedRow < 0, !shown.isEmpty {
            table.selectRowIndexes([0], byExtendingSelection: false)
        }
        table.scrollRowToVisible(max(table.selectedRow, 0))
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func make() -> NSWindow {
        search.placeholderString = "Search"
        search.target = self
        search.action = #selector(filter)
        period.addItems(withTitles: ["All time", "Today", "Last 7 days", "Last 30 days", "This year"])
        period.target = self
        period.action = #selector(filter)
        period.setContentHuggingPriority(.required, for: .horizontal)

        table.addTableColumn(NSTableColumn())
        table.headerView = nil
        table.style = .sourceList
        table.rowHeight = 40
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.dataSource = self
        table.delegate = self
        table.onDelete = { [weak self] in self?.remove() }
        table.menu = NSMenu()
        table.menu?.delegate = self
        let list = NSScrollView()
        list.documentView = table
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.drawsBackground = false
        let filters = stack([search, period], vertical: false, spacing: 6)
        filters.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 4, right: 12)
        let left = stack([filters, list], spacing: 0)
        stretch(left)
        left.frame.size.width = 260 // the first width, before one is remembered

        let view = text.documentView as! NSTextView
        view.isEditable = false
        text.autohidesScrollers = true
        view.textContainerInset = NSSize(width: 20, height: 18)
        view.usesFindBar = true // ⌘F, or the magnifying glass: the Mac's find bar over the transcript
        view.isIncrementalSearchingEnabled = true
        find.tag = NSTextFinder.Action.showFindInterface.rawValue
        find.toolTip = "Find in Transcript (⌘F)"
        find.setAccessibilityLabel("Find in Transcript")
        find.widthAnchor.constraint(equalToConstant: 36).isActive = true
        reveal.widthAnchor.constraint(equalToConstant: 140).isActive = true
        for b in [trash, play, pause, copy] { b.widthAnchor.constraint(equalToConstant: 90).isActive = true }
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        NotificationCenter.default.addObserver(self, selector: #selector(showPlayer), name: Player.changed, object: nil)
        // The spacer keeps the bar's height with every button hidden (while recording); else it took the text's place.
        let spacer = NSView()
        spacer.heightAnchor.constraint(equalToConstant: 28).isActive = true
        let buttons = stack([trash, spacer, find, reveal, time, play, pause, copy], vertical: false, spacing: 8)
        buttons.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 12, right: 16)
        tabs.target = self
        tabs.action = #selector(pickTab)
        tabs.segmentStyle = .automatic
        for i in 0 ..< 2 { tabs.setWidth(96, forSegment: i) }
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        heading.lineBreakMode = .byTruncatingTail
        heading.isSelectable = true // select and copy the title, as when it was part of the text
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 10
        header.setViews([heading, tabs], in: .top)
        // Lined up with the text below (its inset plus the line padding).
        header.edgeInsets = NSEdgeInsets(top: 18, left: 25, bottom: 0, right: 25)
        NotificationCenter.default.addObserver(self, selector: #selector(liveChanged), name: Meetings.liveChanged, object: nil)
        let right = stack([header, text, buttons], spacing: 0)
        stretch(right)

        // The divider drags between the sidebar's min and max; the transcript takes the rest, and the width is remembered.
        // No collapsing: there's no button to bring a collapsed list back.
        let split = NSSplitViewController()
        split.splitView.autosaveName = "Meetings"
        let sidebar = NSSplitViewItem(sidebarWithViewController: controller(left))
        sidebar.minimumThickness = 220
        sidebar.maximumThickness = 480
        sidebar.canCollapse = false
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(NSSplitViewItem(viewController: controller(right)))
        split.splitViewItems[1].minimumThickness = 360

        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        w.title = "Meetings"
        w.isReleasedWhenClosed = false
        w.contentViewController = split
        w.delegate = self // so ⌘F reaches the transcript wherever the focus is
        w.setContentSize(NSSize(width: 900, height: 600))
        w.minSize = NSSize(width: 640, height: 400)
        w.center()
        w.setFrameAutosaveName("Meetings")
        return w
    }

    /// ⌘F, ⌘G, ⇧⌘G and the magnifying glass. Starts with what's in the sidebar's search field, if anything.
    @objc func performFindPanelAction(_ sender: Any?) {
        guard selected.count == 1, file != nil, let window else { return }
        let view = text.documentView as! NSTextView
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        if (sender as? NSValidatedUserInterfaceItem)?.tag == NSTextFinder.Action.showFindInterface.rawValue, !query.isEmpty {
            NSPasteboard(name: .find).clearContents()
            NSPasteboard(name: .find).setString(query, forType: .string)
        }
        window.makeFirstResponder(view)
        view.performFindPanelAction(sender)
    }

    private func controller(_ view: NSView) -> NSViewController {
        let c = NSViewController()
        c.view = view
        return c
    }

    private var selected: [Meeting] { table.selectedRowIndexes.map { shown[$0] } }

    /// After a change made elsewhere (the popup's menu).
    func reload() {
        guard window != nil else { return }
        all = Meetings.all()
        filter()
    }

    /// Right-click: the clicked meeting, or the whole selection when it's part of it, as in Finder.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard row >= 0, row < shown.count else { return }
        if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        let picked = selected, deletable = picked.contains(where: canDelete)
        for item in meetingMenu(picked, retry: { [weak self] in self?.onRetry($0); self?.reload() },
                                delete: deletable ? { [weak self] in self?.remove() } : nil).items {
            item.menu?.removeItem(item)
            menu.addItem(item)
        }
    }

    @objc private func filter() {
        let keep = Set(selected.map(\.name))
        let now = Date(), cal = Calendar.current
        let since = [Date.distantPast, cal.startOfDay(for: now), now - 7 * 86400, now - 30 * 86400,
                     cal.dateInterval(of: .year, for: now)!.start][max(period.indexOfSelectedItem, 0)]
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        let said = query.isEmpty ? [] : Index.meetings(matching: query)
        shown = all.filter { m in
            guard m.date >= since else { return false }
            return query.isEmpty || said.contains(m.name)
                || Meetings.title(m.name).localizedCaseInsensitiveContains(query) || m.name.localizedCaseInsensitiveContains(query)
        }
        table.reloadData()
        table.selectRowIndexes(IndexSet(shown.indices.filter { keep.contains(shown[$0].name) }), byExtendingSelection: false)
        update()
    }

    private func details(_ m: Meeting) -> String { m.name == recording() ? "Recording" : m.details }

    @objc private func pickTab() {
        tab = tabs.selectedSegment
        update()
    }

    /// A live transcript grew: redrawn if it's on screen, and a new recording joins the list.
    @objc private func liveChanged(_ n: Notification) {
        guard let window, window.isVisible, let name = n.object as? String else { return }
        if !all.contains(where: { $0.name == name }) { return reload() }
        if selected.count == 1, selected[0].name == name { update() }
    }

    /// The right side: the selected transcript or its live one, read from disk each time since it may have changed.
    /// Picking Live while it's being recorded starts the live transcript, from then on.
    private func update() {
        let picked = selected, one = picked.count == 1 ? picked[0] : nil
        let view = text.documentView as! NSTextView
        let isRecording = one != nil && one?.name == recording()
        let live = one?.live, hasTabs = isRecording || live != nil
        let onLive = hasTabs && (tab == 1 || tab == nil && one?.transcript == nil && live != nil)
        if onLive, isRecording, live == nil, let one { startLive(one.name) } // it posts liveChanged once it has written
        file = onLive ? live : one?.transcript
        let clip = text.contentView.bounds, atEnd = view.bounds.maxY - clip.maxY < 30
        let md = file.map { (try? String(contentsOf: $0, encoding: .utf8)) ?? "Couldn't read \($0.lastPathComponent)." }
        if let md {
            view.textStorage?.setAttributedString(Browser.render(md))
        } else {
            let message = one.map { m in
                !isRecording ? details(m)
                    : onLive ? "Starting the live transcript…"
                    : "Recording. The transcript is made when you stop.\nSwitch to Live to follow it as it's said."
            } ?? (picked.isEmpty ? (shown.isEmpty ? "No meetings" : "No meeting selected") : "\(picked.count) meetings selected")
            let p = NSMutableParagraphStyle()
            p.lineSpacing = 4
            view.textStorage?.setAttributedString(NSAttributedString(string: message, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p]))
        }
        // The title sits above the tabs, so it's taken out of the text; same title on both tabs.
        let title = md?.components(separatedBy: "\n").first { $0.hasPrefix("# ") }.map { String($0.dropFirst(2)) }
        heading.stringValue = title ?? one.map { "Meeting " + Meetings.title($0.name) } ?? ""
        header.isHidden = one == nil
        tabs.isHidden = !hasTabs
        header.edgeInsets.bottom = hasTabs ? 4 : 0
        // A new page starts at the top, or at the newest words while it's being recorded; a redraw stays put, or
        // follows the newest words if it was at the end.
        let key = one.map { $0.name + (onLive ? "\tlive" : "") }
        if key != page {
            onLive && isRecording ? view.scrollToEndOfDocument(nil) : view.scrollToBeginningOfDocument(nil)
        } else if atEnd {
            view.scrollToEndOfDocument(nil)
        }
        page = key
        tabs.selectedSegment = onLive ? 1 : 0
        // While it's recorded: only Find and Copy, once there's text. Its files come at Stop.
        trash.isHidden = !picked.contains(where: canDelete)
        copy.isHidden = file == nil
        find.isHidden = file == nil
        showPlayer()
        reveal.isHidden = isRecording || (one?.transcript ?? one?.audio) == nil
    }

    func numberOfRows(in _: NSTableView) -> Int { shown.count }

    func tableView(_ t: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        let cell = t.makeView(withIdentifier: Row.id, owner: nil) as? Row ?? Row()
        let m = shown[row]
        cell.textField?.stringValue = Meetings.title(m.name)
        cell.detail.stringValue = details(m) + (m.audioDeleted.map { " · audio deleted in " + Meetings.left($0.timeIntervalSinceNow) } ?? "")
        return cell
    }

    /// Opening another meeting stops the one that's playing, so the next recording starts from silence.
    func tableViewSelectionDidChange(_: Notification) {
        if let playing = Player.shared.playing, !selected.contains(where: { $0.audio?.standardizedFileURL == playing.standardizedFileURL }) {
            Player.shared.stop()
        }
        let names = selected.map(\.name)
        if names != tabFor { tab = nil; tabFor = names }
        update()
    }

    /// Straight to the Trash, no question asked: the Trash is the undo (user's choice).
    @objc private func remove() {
        let doomed = selected.filter(canDelete)
        guard !doomed.isEmpty, let first = table.selectedRowIndexes.first, let last = table.selectedRowIndexes.last else { return }
        // The meeting below the deleted ones (or above, at the end of the list) is selected next, so there's no empty page.
        let gone = Set(doomed.map(\.name))
        let next = (shown[(last + 1)...].first { !gone.contains($0.name) } ?? shown[..<first].last { !gone.contains($0.name) })?.name
        doomed.forEach(onDelete) // the app refreshes the popup
        reload()
        if table.selectedRowIndexes.isEmpty, let row = shown.firstIndex(where: { $0.name == next }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    @objc private func copyTranscript() {
        guard let md = file, let text = try? String(contentsOf: md, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func showInFinder() {
        guard let m = selected.first, let url = m.transcript ?? m.audio else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func playAudio() {
        if let audio = selected.first?.audio { Player.shared.toggle(audio) }
    }

    /// Play or Pause for the selected recording, and its time while it's the one in the player.
    @objc private func showPlayer() {
        let p = Player.shared, audio = selected.count == 1 ? selected[0].audio : nil
        let loaded = audio != nil && p.playing == audio, on = loaded && p.isPlaying
        play.isHidden = audio == nil || on
        pause.isHidden = !on
        time.isHidden = !loaded
        let pattern: Duration.TimeFormatStyle.Pattern = p.duration >= 3600 ? .hourMinuteSecond : .minuteSecond
        time.stringValue = [Int(p.elapsed), Int(p.duration.rounded())].map { Duration.seconds($0).formatted(.time(pattern: pattern)) }.joined(separator: " / ")
    }

    /// Cryo's Markdown made readable, without its title (shown above the tabs): one line group per turn, speaker and time in a
    /// column on the left and what they said beside it, wrapped lines lining up under the text.
    static func render(_ md: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let turn = NSMutableParagraphStyle()
        turn.tabStops = [NSTextTab(textAlignment: .left, location: 84), NSTextTab(textAlignment: .left, location: 150)]
        turn.headIndent = 150
        turn.lineSpacing = 2
        turn.paragraphSpacing = 10
        func add(_ s: some StringProtocol, _ font: NSFont, _ color: NSColor = .labelColor, after: CGFloat = 0, para: NSParagraphStyle? = nil) {
            let p = para ?? { let p = NSMutableParagraphStyle(); p.paragraphSpacing = after; return p }()
            out.append(NSAttributedString(string: String(s), attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p]))
        }
        for line in md.components(separatedBy: "\n") where !line.isEmpty && !line.hasPrefix("# ") { // the title is above
            if let t = Index.turn(line) {
                add(t.speaker, .systemFont(ofSize: 13, weight: .semibold), para: turn)
                add("\t" + t.time, .monospacedDigitSystemFont(ofSize: 11, weight: .regular), .secondaryLabelColor, para: turn)
                add("\t" + t.text + "\n", .systemFont(ofSize: 13), para: turn)
            } else {
                add(line + "\n", .systemFont(ofSize: 12), .secondaryLabelColor, after: 14)
            }
        }
        return out
    }
}

/// The list; Delete deletes the selected meetings.
private final class List: NSTableView {
    var onDelete: () -> Void = {}

    override func keyDown(with event: NSEvent) {
        [51, 117].contains(event.keyCode) ? onDelete() : super.keyDown(with: event)
    }
}

/// A meeting in the list: its title, and its details below in small secondary text.
private final class Row: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("meeting")
    let detail = label("", size: 11, color: .secondaryLabelColor)

    init() {
        super.init(frame: .zero)
        identifier = Row.id
        let title = label("")
        textField = title
        for l in [title, detail] {
            l.lineBreakMode = .byTruncatingTail
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            l.translatesAutoresizingMaskIntoConstraints = false
            addSubview(l)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            title.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            title.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            detail.topAnchor.constraint(equalTo: centerYAnchor, constant: 2),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
