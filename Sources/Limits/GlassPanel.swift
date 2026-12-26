import AppKit
import SwiftUI

/// The window that drops down from the menu bar item.
final class GlassPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// The height that the screen has for the panel.
@MainActor
@Observable
final class PanelSpace {
    fileprivate(set) var height: CGFloat = 700
}

@MainActor
final class PanelController {
    static let width: CGFloat = 380

    private let panel: GlassPanel
    private let space: PanelSpace
    private let hosting: NSHostingView<AnyView>
    private var outsideClicks: Any?
    private var resignObserver: NSObjectProtocol?
    private var top: CGFloat = 0
    private var closedAt = Date.distantPast
    var didClose: (() -> Void)?

    var isVisible: Bool { panel.isVisible }

    /// The click that closes the panel must not open it again.
    var hasJustClosed: Bool { Date().timeIntervalSince(closedAt) < 0.25 }

    /// For the log of the script that takes the pictures.
    var summary: String {
        "visible \(panel.isVisible), key \(panel.isKeyWindow), frame \(panel.frame), content \(hosting.fittingSize)"
    }

    init(space: PanelSpace, content: AnyView) {
        self.space = space
        hosting = NSHostingView(rootView: content)
        hosting.sizingOptions = [.intrinsicContentSize]
        panel = GlassPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 420),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = Self.glass(around: hosting)
        panel.onCancel = { [weak self] in self?.close() }
    }

    /// Liquid Glass where the system has it, and the menu material before that.
    private static func glass(around content: NSView) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 26
            // The clear style shows more of the desktop, but it does not adapt to what is behind the text.
            glass.style = .regular
            glass.contentView = content
            return glass
        }
        #endif
        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 18
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        return effect
    }

    func open(below button: NSStatusBarButton) {
        guard !panel.isVisible, let buttonWindow = button.window else { return }
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? anchor

        top = anchor.minY - 6
        space.height = min(top, visible.maxY) - visible.minY - 8
        let x = min(max(anchor.midX - Self.width / 2, visible.minX + 8), visible.maxX - Self.width - 8)
        place(x: x)
        panel.makeKeyAndOrderFront(nil)

        outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    /// Keeps the top edge under the menu bar when rows appear or go away.
    func fitContent() {
        guard panel.isVisible else { return }
        place(x: panel.frame.minX)
    }

    private func place(x: CGFloat) {
        hosting.layoutSubtreeIfNeeded()
        let height = min(max(hosting.fittingSize.height, 120), space.height)
        panel.setFrame(NSRect(x: x, y: top - height, width: Self.width, height: height), display: true)
        panel.invalidateShadow()
    }

    func close() {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        outsideClicks = nil
        resignObserver = nil
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        closedAt = Date()
        didClose?()
    }
}
