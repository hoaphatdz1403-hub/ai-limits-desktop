// Draws the app icon in every size that iconutil wants.
// Usage: swift scripts/make-icon.swift <output.iconset>
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func draw(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let side = CGFloat(pixels)

    // The plate follows Apple's grid: 824 of 1024 points, with rounded corners.
    let inset = side * 100 / 1024
    let plate = NSRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
    let shape = NSBezierPath(roundedRect: plate, xRadius: plate.width * 0.225, yRadius: plate.width * 0.225)
    NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.98, blue: 1, alpha: 1),
                        NSColor(srgbRed: 0.82, green: 0.86, blue: 0.93, alpha: 1)])!.draw(in: shape, angle: -90)

    // Three rings: 5 hours, a week, a month. Each one shows what is left.
    let center = NSPoint(x: side / 2, y: side / 2)
    let rings: [(radius: CGFloat, left: CGFloat, color: NSColor)] = [
        (0.300, 0.72, NSColor(srgbRed: 0.10, green: 0.45, blue: 0.95, alpha: 1)),
        (0.215, 0.46, NSColor(srgbRed: 0.10, green: 0.70, blue: 0.62, alpha: 1)),
        (0.130, 0.84, NSColor(srgbRed: 0.98, green: 0.55, blue: 0.18, alpha: 1)),
    ]
    for ring in rings {
        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: side * ring.radius, startAngle: 0, endAngle: 360)
        track.lineWidth = side * 0.058
        ring.color.withAlphaComponent(0.18).setStroke()
        track.stroke()
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: side * ring.radius, startAngle: 90, endAngle: 90 - 360 * ring.left, clockwise: true)
        arc.lineWidth = side * 0.058
        arc.lineCapStyle = .round
        ring.color.setStroke()
        arc.stroke()
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: folder.appendingPathComponent("icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: folder.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
