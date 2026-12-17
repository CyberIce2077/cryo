import AppKit

/// The live captions: a small window floating above other apps (full-screen slides too), the text scrolling in as it's
/// decoded. Closing it only hides it; the Live button brings it back while the recording lasts.
final class LiveWindow: NSObject {
    private let scroll = NSTextView.scrollableTextView()
    private var text: NSTextView { scroll.documentView as! NSTextView }
    private let status = label("", size: 11, color: .secondaryLabelColor)
    private var current = LiveText(call: false)
    private var ended = false

    private lazy var window: NSPanel = {
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 280),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: true)
        w.title = "Live"
        w.isFloatingPanel = true
        w.level = .floating
        w.hidesOnDeactivate = false // Cryo is a menu bar app: almost never the active one
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        w.minSize = NSSize(width: 260, height: 140)
        text.isEditable = false
        text.textContainerInset = NSSize(width: 10, height: 10)
        text.drawsBackground = false
        scroll.drawsBackground = false
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let copy = FlatButton("Copy", symbol: "doc.on.doc", height: 24, target: self, action: #selector(copyText))
        let bar = stack([status, NSView(), copy], vertical: false, spacing: 8)
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 10, right: 10)
        let root = stack([scroll, bar], spacing: 6)
        for v in root.arrangedSubviews { v.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true }
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        w.contentView = root
        if !w.setFrameUsingName("Live"), let screen = NSScreen.main?.visibleFrame { // first time: top right
            w.setFrameTopLeftPoint(NSPoint(x: screen.maxX - w.frame.width - 20, y: screen.maxY - 20))
        }
        w.setFrameAutosaveName("Live")
        return w
    }()

    /// A new recording's captions.
    func start() {
        current = LiveText(call: false)
        ended = false
        window.title = "Live · Recording"
        update(current, status: nil)
        show()
    }

    func show() { window.orderFrontRegardless() }

    func update(_ live: LiveText, status line: String?) {
        if !live.isEmpty || current.isEmpty { current = live } // a download's progress comes without the text
        status.stringValue = line ?? (ended ? stoppedNote : current.isEmpty ? "Listening… words show a couple of seconds after they're said." : "")
        let clip = scroll.contentView
        let atEnd = clip.bounds.maxY >= text.frame.height - 30 // reading further up: leave the scroll alone
        text.textStorage?.setAttributedString(render(current))
        if atEnd { text.scrollToEndOfDocument(nil) }
    }

    func stopped() {
        ended = true
        window.title = "Live · Stopped"
        status.stringValue = stoppedNote
    }

    private let stoppedNote = "Recording stopped. The full transcript, with each speaker, comes next."

    private func render(_ live: LiveText) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 3
        para.paragraphSpacing = 12
        let head = NSMutableParagraphStyle()
        head.paragraphSpacing = 2
        for t in live.turns {
            let who = t.speaker.isEmpty ? Transcript.clock(t.start) : "\(t.speaker) · \(Transcript.clock(t.start))"
            out.append(NSAttributedString(string: who + "\n", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: t.speaker.isEmpty ? .regular : .semibold),
                .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: head]))
            out.append(NSAttributedString(string: t.text + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor, .paragraphStyle: para]))
        }
        return out
    }

    @objc private func copyText() {
        let plain = current.turns.map { $0.speaker.isEmpty ? $0.text : "\($0.speaker): \($0.text)" }.joined(separator: "\n\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(plain, forType: .string)
    }
}
