import AppKit
import LimitsCore

/// Draws the ring in the menu bar. The filled part is what is left, like a battery.
@MainActor
enum StatusIcon {
    static func image(remaining: Double?, level: Level?) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let warns = level.map { $0 <= .low } ?? false
        let image = NSImage(size: size, flipped: false) { @Sendable bounds in
            let center = NSPoint(x: bounds.midX, y: bounds.midY)
            let radius: CGFloat = 6.25
            let color: NSColor = warns ? .systemRed : .black

            let track = NSBezierPath()
            track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
            track.lineWidth = 2.5
            color.withAlphaComponent(0.28).setStroke()
            track.stroke()

            if let remaining, remaining > 0 {
                let arc = NSBezierPath()
                // It starts at 12 o'clock and runs clockwise.
                arc.appendArc(withCenter: center, radius: radius, startAngle: 90,
                              endAngle: 90 - 360 * CGFloat(min(remaining, 0.9999)), clockwise: true)
                arc.lineWidth = 2.5
                arc.lineCapStyle = .round
                color.setStroke()
                arc.stroke()
            }

            let dot = NSBezierPath(ovalIn: NSRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3))
            color.setFill()
            dot.fill()
            return true
        }
        // A template image follows the menu bar's own color. The warning keeps its red.
        image.isTemplate = !warns
        return image
    }
}
