import AppKit
import Foundation

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: make_icon.swift <output.iconset>\n", stderr)
    exit(1)
}
let iconsetDir = args[1]
try FileManager.default.createDirectory(atPath: iconsetDir, withIntermediateDirectories: true)

let specs: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

func renderIcon(pixelSize: Int) -> Data {
    let s = CGFloat(pixelSize)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: s, height: s)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let inset = s * 0.08
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)

    // Deep sapphire -> indigo gradient (DeepL-inspired native macOS look)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.07, green: 0.16, blue: 0.42, alpha: 1.0),
        NSColor(calibratedRed: 0.13, green: 0.36, blue: 0.78, alpha: 1.0),
        NSColor(calibratedRed: 0.22, green: 0.56, blue: 0.94, alpha: 1.0)
    ])!
    grad.draw(in: path, angle: 55)

    // Subtle inner specular highlight
    NSGraphicsContext.current?.saveGraphicsState()
    path.addClip()
    let glowRect = NSRect(x: rect.minX - rect.width * 0.1, y: rect.midY, width: rect.width * 1.2, height: rect.height * 0.7)
    let glow = NSGradient(colors: [
        NSColor.white.withAlphaComponent(0.22),
        NSColor.white.withAlphaComponent(0.0)
    ])!
    glow.draw(in: NSBezierPath(ovalIn: glowRect), angle: -90)
    NSGraphicsContext.current?.restoreGraphicsState()

    // Crisp outer rim stroke
    NSColor.white.withAlphaComponent(0.22).setStroke()
    path.lineWidth = max(1.0, s * 0.012)
    path.stroke()

    // SF Symbol "translate" (or fallback glyph) rendered cleanly in center
    let symbolConfig = NSImage.SymbolConfiguration(pointSize: s * 0.42, weight: .semibold)
    if let sym = (NSImage(systemSymbolName: "translate", accessibilityDescription: nil)
                  ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil))?
        .withSymbolConfiguration(symbolConfig) {
        let tinted = NSImage(size: sym.size)
        tinted.lockFocus()
        NSColor.white.set()
        let symRect = NSRect(origin: .zero, size: sym.size)
        sym.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        symRect.fill(using: .sourceAtop)
        tinted.unlockFocus()

        let drawRect = NSRect(
            x: (s - sym.size.width) / 2.0,
            y: (s - sym.size.height) / 2.0,
            width: sym.size.width,
            height: sym.size.height
        )
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -s * 0.02)
        shadow.shadowBlurRadius = s * 0.04
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
        shadow.set()
        tinted.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (size, name) in specs {
    let data = renderIcon(pixelSize: size)
    let outPath = (iconsetDir as NSString).appendingPathComponent(name)
    try data.write(to: URL(fileURLWithPath: outPath))
}
print("Generated iconset at \(iconsetDir)")
