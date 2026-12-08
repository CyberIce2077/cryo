import AppKit

// Floe's glint: a four-point star at the snowflake's top right, red while recording and icy blue while a meeting is transcribed.
// It sits on top of the template icon, which keeps macOS's own tinting, and twinkles in once when switched on;
// Core Animation runs that, so nothing ticks afterwards.
final class Glint: NSView {
    private let star = CAShapeLayer()
    private(set) var isOn = false
    /// Red while recording; icy blue (Floe's) while transcribing.
    var red = false { didSet { if red != oldValue { viewDidChangeEffectiveAppearance() } } }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 8, height: 8))
        wantsLayer = true
        let path = CGMutablePath(), r: CGFloat = 3.4
        for i in 0..<8 {
            let a = CGFloat(i) * .pi / 4, d = i % 2 == 0 ? r : r * 0.28
            let pt = CGPoint(x: 4 + d * sin(a), y: 4 + d * cos(a))
            i == 0 ? path.move(to: pt) : path.addLine(to: pt)
        }
        path.closeSubpath()
        star.path = path
        star.bounds = bounds
        star.position = CGPoint(x: 4, y: 4)
        star.opacity = 0
        layer?.addSublayer(star)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Pins the star to the top right of the button's snowflake, just overlapping its corner.
    func attach(to button: NSStatusBarButton) {
        translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(self)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: 5.5),
            centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: -5.5),
            widthAnchor.constraint(equalToConstant: 8),
            heightAnchor.constraint(equalToConstant: 8),
        ])
    }

    // Deeper colors on a light menu bar, lighter on a dark one, so the star reads on either.
    override func viewDidChangeEffectiveAppearance() {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        star.fillColor = (red ? dark ? NSColor(red: 1, green: 0.27, blue: 0.23, alpha: 1) : NSColor(red: 0.9, green: 0.2, blue: 0.18, alpha: 1)
                              : dark ? NSColor(red: 0.49, green: 0.78, blue: 0.96, alpha: 1) : NSColor(red: 0.18, green: 0.56, blue: 0.85, alpha: 1)).cgColor
        CATransaction.commit()
    }

    func set(_ on: Bool, animated: Bool) {
        guard on != isOn else { return }
        isOn = on
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        star.opacity = on ? 1 : 0
        CATransaction.commit()
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let anim = CAAnimationGroup()
        if on {
            let scale = CAKeyframeAnimation(keyPath: "transform.scale")
            scale.values = [0, 1.5, 0.9, 1]
            scale.keyTimes = [0, 0.45, 0.75, 1]
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = -CGFloat.pi / 2
            spin.toValue = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.2
            anim.animations = [scale, spin, fade]
            anim.duration = 0.55
            anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
        } else {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1
            scale.toValue = 0.3
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            anim.animations = [scale, fade]
            anim.duration = 0.25
            anim.timingFunction = CAMediaTimingFunction(name: .easeIn)
        }
        star.add(anim, forKey: "twinkle")
    }
}
