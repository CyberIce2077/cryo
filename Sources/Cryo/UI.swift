import AppKit

// Small AppKit building blocks for the menu bar panel, the same as Floe's.

final class Card: NSView {
    private let fill: NSColor, border: Bool

    init(_ content: NSView, inset: CGFloat = 12, fill: NSColor = .controlBackgroundColor, radius: CGFloat = 10, border: Bool = true) {
        self.fill = fill
        self.border = border
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        guard inset > 0 else {
            NSLayoutConstraint.activate([content.centerXAnchor.constraint(equalTo: centerXAnchor), content.centerYAnchor.constraint(equalTo: centerYAnchor)])
            return
        }
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        layer?.borderWidth = border ? 1 : 0
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

final class FlatButton: NSButton {
    private var primary = false

    convenience init(_ title: String, symbol: String? = nil, primary: Bool = false, height: CGFloat = 32, target: AnyObject?, action: Selector) {
        self.init(frame: .zero)
        self.primary = primary
        self.title = title
        self.target = target
        self.action = action
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = height < 30 ? 6 : 8
        font = .systemFont(ofSize: height < 30 ? 12 : 13, weight: .medium)
        contentTintColor = primary ? .white : .labelColor
        if let symbol, title.isEmpty { // icon only: a plain image, centered in the button both ways
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
            imagePosition = .imageOnly
            imageScaling = .scaleNone
        } else if let symbol { // the icon as part of the title, so it sits centered on the text
            setAccessibilityTitle(title)
            let center = NSMutableParagraphStyle()
            center.alignment = .center
            let s = NSMutableAttributedString(attributedString: iconText(symbol, title, font: font!, color: contentTintColor!, size: 12))
            s.addAttribute(.paragraphStyle, value: center, range: NSRange(location: 0, length: s.length))
            attributedTitle = s
        }
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    // An image-only button gets 3pt top and bottom alignment insets, which would make its rounded rect taller than `height`.
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        if primary {
            layer?.backgroundColor = NSColor.controlAccentColor.withSystemEffect(isHighlighted ? .pressed : .none).cgColor
            layer?.borderWidth = 0
            return
        }
        layer?.backgroundColor = (isHighlighted ? NSColor.labelColor.withAlphaComponent(0.08) : .controlBackgroundColor).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    override var isHighlighted: Bool { didSet { needsDisplay = true } }
}

func roundedMask(radius r: CGFloat) -> NSImage {
    let img = NSImage(size: NSSize(width: 2 * r + 1, height: 2 * r + 1), flipped: false) { rect in
        NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
        return true
    }
    img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
    img.resizingMode = .stretch
    return img
}

func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    return l
}

/// An SF Symbol before the text, centered on the text's cap height and drawn in the text's color. `width` gives the
/// icon a fixed box (never narrower than the glyph), so texts after different icons line up; wrapped lines start under
/// the text, not the icon. Text with an attachment loses the menu's vibrancy, so grey text there reads dim in dark
/// mode: for that use `iconLabel`.
func iconText(_ name: String, _ text: String, font: NSFont, color: NSColor, size: CGFloat? = nil, width: CGFloat? = nil,
              lineBreak: NSLineBreakMode = .byTruncatingTail) -> NSAttributedString {
    let sym = NSImage(systemSymbolName: name, accessibilityDescription: nil)!
        .withSymbolConfiguration(.init(pointSize: size ?? font.pointSize, weight: .medium))!
    let w = max(width ?? 0, sym.size.width), gap: CGFloat = 5
    let img = NSImage(size: NSSize(width: w + gap, height: sym.size.height), flipped: false) { _ in
        let r = NSRect(x: (w - sym.size.width) / 2, y: 0, width: sym.size.width, height: sym.size.height)
        let cg = NSGraphicsContext.current!.cgContext
        cg.beginTransparencyLayer(auxiliaryInfo: nil) // tint only the glyph, at draw time so dynamic colors follow the appearance
        sym.draw(in: r)
        color.set()
        r.fill(using: .sourceIn)
        cg.endTransparencyLayer()
        return true
    }
    let icon = NSTextAttachment()
    icon.image = img
    icon.bounds = NSRect(x: 0, y: (font.capHeight - img.size.height) / 2, width: img.size.width, height: img.size.height)
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = lineBreak
    style.headIndent = img.size.width
    let s = NSMutableAttributedString(attachment: icon)
    s.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
    s.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: s.length))
    return s
}

/// An icon in a fixed-width slot before a label: centered in the slot, so icons stacked in a column line up, and on the
/// label's cap height.
func iconLabel(_ icon: NSImageView, _ text: NSTextField, width: CGFloat = 16) -> NSView {
    let v = NSView()
    for s in [icon, text] as [NSView] {
        s.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(s)
    }
    NSLayoutConstraint.activate([
        icon.leadingAnchor.constraint(equalTo: v.leadingAnchor),
        icon.widthAnchor.constraint(equalToConstant: width),
        icon.centerYAnchor.constraint(equalTo: text.firstBaselineAnchor, constant: -text.font!.capHeight / 2),
        text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
        text.trailingAnchor.constraint(equalTo: v.trailingAnchor),
        text.topAnchor.constraint(equalTo: v.topAnchor),
        text.bottomAnchor.constraint(equalTo: v.bottomAnchor),
    ])
    return v
}

func symbol(_ name: String, size: CGFloat = 13, color: NSColor = .secondaryLabelColor) -> NSImageView {
    let v = NSImageView(image: NSImage(systemSymbolName: name, accessibilityDescription: nil)!)
    v.symbolConfiguration = .init(pointSize: size, weight: .medium)
    v.contentTintColor = color
    return v
}

func stack(_ views: [NSView], vertical: Bool = true, spacing: CGFloat = 8, align: NSLayoutConstraint.Attribute? = nil) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = vertical ? .vertical : .horizontal
    s.spacing = spacing
    s.alignment = align ?? (vertical ? .leading : .centerY)
    return s
}

// Make every arranged view as wide as its vertical stack.
func stretch(_ s: NSStackView) {
    for v in s.arrangedSubviews { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
}

// A hairline that starts after the row icon, like System Settings.
func divider(inset: CGFloat = 34) -> NSView {
    let b = NSBox()
    b.boxType = .separator
    b.translatesAutoresizingMaskIntoConstraints = false
    let v = NSView()
    v.addSubview(b)
    NSLayoutConstraint.activate([
        b.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: inset),
        b.trailingAnchor.constraint(equalTo: v.trailingAnchor),
        b.topAnchor.constraint(equalTo: v.topAnchor),
        b.bottomAnchor.constraint(equalTo: v.bottomAnchor),
    ])
    return v
}

// A white glyph on a colored rounded square.
func iconTile(_ name: String, _ tint: NSColor) -> NSView {
    let img = symbol(name, size: 12, color: .white)
    img.translatesAutoresizingMaskIntoConstraints = false
    let tile = Card(img, inset: 0, fill: tint, radius: 6, border: false)
    NSLayoutConstraint.activate([tile.widthAnchor.constraint(equalToConstant: 24), tile.heightAnchor.constraint(equalToConstant: 24)])
    return tile
}

// Icon, title and detail on the left, a control on the right.
func featureRow(_ icon: String, _ title: String, _ detail: NSTextField, _ accessory: NSView, tint: NSColor = .controlAccentColor) -> NSView {
    let img = iconTile(icon, tint)
    let text = stack([label(title), detail], spacing: 1)
    text.setContentHuggingPriority(.defaultLow, for: .horizontal)
    text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    accessory.setContentHuggingPriority(.required, for: .horizontal)
    accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
    let row = stack([img, text, accessory], vertical: false, spacing: 10)
    row.distribution = .fill
    return row
}

func note(_ s: String) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: s)
    l.font = .systemFont(ofSize: 11)
    l.textColor = .secondaryLabelColor
    return l
}

func sectionTitle(_ s: String) -> NSView {
    let l = label(s.uppercased(), size: 11, weight: .semibold, color: .secondaryLabelColor)
    let pad = stack([l])
    pad.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 0, right: 0)
    return pad
}


/// A menu item that runs a closure; without one it's greyed out.
final class MenuItem: NSMenuItem {
    private let run: (() -> Void)?

    init(_ title: String, _ run: (() -> Void)?) {
        self.run = run
        super.init(title: title, action: run == nil ? nil : #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = run != nil
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run?() }
}

/// What you can do with meetings from a right-click, in the popup and the Meetings window: copy the name (what
/// agents ask for) or the transcript, try a failed one again, or move them to the Trash.
/// `delete` is nil for the one being recorded or transcribed.
func meetingMenu(_ meetings: [Meeting], retry: ((Meeting) -> Void)?, delete: (() -> Void)?) -> NSMenu {
    func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
    let one = meetings.count == 1 ? meetings[0] : nil
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.addItem(MenuItem(meetings.count > 1 ? "Copy Names" : "Copy Name") { copy(meetings.map(\.name).joined(separator: "\n")) })
    let transcript = one?.transcript.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    menu.addItem(MenuItem("Copy Transcript", transcript.map { text in { copy(text) } }))
    if let live = one?.live.flatMap({ try? String(contentsOf: $0, encoding: .utf8) }) {
        menu.addItem(MenuItem("Copy Live Transcript") { copy(live) })
    }
    if let one, one.failure != nil, let retry { menu.addItem(MenuItem("Try Again") { retry(one) }) }
    menu.addItem(.separator())
    menu.addItem(MenuItem(meetings.count > 1 ? "Move \(meetings.count) to Trash" : "Move to Trash", delete))
    return menu
}
