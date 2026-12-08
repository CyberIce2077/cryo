// Draws Cryo's app icon and writes Resources/AppIcon.icns.
// Run from the repo root: swift Resources/icon.swift [preview.png]
import AppKit

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

// Canvas follows Apple's macOS grid: 1024 points, an 824-point rounded square with room for the shadow.
func draw(_ ctx: CGContext) {
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.28))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x0B2F6B))
    ctx.fillPath()
    ctx.restoreGState()

    // Deep ice: dark at the bottom, frosty at the top.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(0x7FC4EE), color(0x1C6FC2), color(0x08265A)] as CFArray, locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])

    // A six-armed snowflake, each arm with two pairs of branches.
    let c = CGPoint(x: 512, y: 512)
    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineCap(.round)
    ctx.setLineWidth(44)
    for i in 0..<6 {
        let a = CGFloat(i) * .pi / 3 + .pi / 2
        func p(_ r: CGFloat) -> CGPoint { CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a)) }
        ctx.move(to: c)
        ctx.addLine(to: p(300))
        for (along, len) in [(150.0, 95.0), (235.0, 65.0)] {
            let base = p(along)
            for side in [-1.0, 1.0] {
                let b = a + side * .pi / 4
                ctx.move(to: base)
                ctx.addLine(to: CGPoint(x: base.x + len * cos(b), y: base.y + len * sin(b)))
            }
        }
    }
    ctx.strokePath()

    ctx.restoreGState()

    // Hairline edge so the tile reads on light and dark backgrounds.
    ctx.addPath(shape)
    ctx.setStrokeColor(color(0x000000, 0.10))
    ctx.setLineWidth(2)
    ctx.strokePath()
}

func render(_ px: Int) -> Data {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    ctx.interpolationQuality = .high
    draw(ctx)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
    try! render(pt).write(to: set.appendingPathComponent("icon_\(pt)x\(pt).png"))
    try! render(pt * 2).write(to: set.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try! p.run()
p.waitUntilExit()
try! render(1024).write(to: URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/dev/null"))
