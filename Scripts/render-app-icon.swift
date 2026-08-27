import AppKit

// Renders the app icon: the menu bar's `brain` SF Symbol, white, on a violet gradient inside the
// standard macOS icon shape (on a 1024 canvas the shape is 824 wide with 100 of margin, corner
// radius ~22.5% of the shape). Each size is rendered natively rather than downscaled so the glyph
// stays crisp at 16 px.
//
// Regenerate the asset catalog with:
//
//     swift Scripts/render-app-icon.swift Chatbrain/Assets.xcassets/AppIcon.appiconset
//
// The output is committed, so a build never runs this; it exists so the icon can be changed
// without a design tool and so nobody has to guess how the PNGs were made.
let outDir = CommandLine.arguments[1]
let entries: [(points: Int, scale: Int)] = [
    (16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2),
]

func render(pixels: Int) -> Data {
    let s = CGFloat(pixels)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: s, height: s)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.cgContext.setAllowsAntialiasing(true)
    context.cgContext.setShouldAntialias(true)

    // Shape
    let margin = s * 100 / 1024
    let shape = NSRect(x: margin, y: margin, width: s - 2 * margin, height: s - 2 * margin)
    let radius = shape.width * 0.225
    let path = NSBezierPath(roundedRect: shape, xRadius: radius, yRadius: radius)

    // A soft drop shadow like the system icons carry.
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
    shadow.shadowBlurRadius = s * 0.02
    shadow.set()
    NSColor(calibratedRed: 0.42, green: 0.27, blue: 0.86, alpha: 1).setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.62, green: 0.44, blue: 1.00, alpha: 1),   // lighter violet, top
        NSColor(calibratedRed: 0.36, green: 0.16, blue: 0.72, alpha: 1),   // deep violet, bottom
    ])!
    gradient.draw(in: path, angle: -90)

    // Glyph
    let config = NSImage.SymbolConfiguration(pointSize: shape.width * 0.56, weight: .medium)
    let symbol = NSImage(systemSymbolName: "brain", accessibilityDescription: nil)!
        .withSymbolConfiguration(config)!
    let white = NSImage(size: symbol.size, flipped: false) { rect in
        symbol.draw(in: rect)
        NSColor.white.set()
        rect.fill(using: .sourceAtop)
        return true
    }
    let glyphShadow = NSShadow()
    glyphShadow.shadowColor = NSColor.black.withAlphaComponent(0.18)
    glyphShadow.shadowOffset = NSSize(width: 0, height: -s * 0.006)
    glyphShadow.shadowBlurRadius = s * 0.01
    glyphShadow.set()
    let glyphRect = NSRect(
        x: shape.midX - white.size.width / 2,
        y: shape.midY - white.size.height / 2,
        width: white.size.width, height: white.size.height)
    white.draw(in: glyphRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for entry in entries {
    let pixels = entry.points * entry.scale
    let name = entry.scale == 1 ? "icon_\(entry.points).png" : "icon_\(entry.points)@2x.png"
    try! render(pixels: pixels).write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
    images.append(["size": "\(entry.points)x\(entry.points)", "idiom": "mac", "filename": name, "scale": "\(entry.scale)x"])
    print("\(name): \(pixels)x\(pixels)")
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
let json = try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try! json.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("Contents.json"))
