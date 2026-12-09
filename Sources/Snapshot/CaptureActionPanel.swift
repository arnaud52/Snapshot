import AppKit

/// Small floating bubble shown next to the pointer after a capture. The image is already saved
/// and on the clipboard; the bubble lets the user open it in the editor, or just carry on.
/// It never takes keyboard focus (so ⌘V in the app underneath keeps working) and fades out
/// on its own after a few seconds unless the pointer is over it.
final class CaptureActionPanel: NSObject {
    private(set) static var current: CaptureActionPanel?
    private static let lifetime: TimeInterval = 6

    let panel: NSPanel
    private let onEdit: () -> Void
    private var dismissWork: DispatchWorkItem?
    private var closed = false

    /// Shows the bubble for a capture, replacing any bubble still on screen.
    static func show(for url: URL, near point: NSPoint, onEdit: @escaping () -> Void) {
        dismissCurrent()
        let bubble = CaptureActionPanel(url: url, onEdit: onEdit)
        current = bubble
        bubble.present(near: point)
    }

    /// Removes the bubble immediately (e.g. before the next capture, so it isn't in the picture).
    static func dismissCurrent() {
        current?.close(animated: false)
    }

    private init(url: URL, onEdit: @escaping () -> Void) {
        self.onEdit = onEdit
        panel = BubblePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        build(url: url)
    }

    // MARK: Content

    private func build(url: URL) {
        let root = HoverView()
        root.onHover = { [weak self] inside in
            if inside { self?.dismissWork?.cancel() } else { self?.scheduleDismiss() }
        }

        let effect = NSVisualEffectView()
        effect.material = .popover
        effect.state = .active
        effect.blendingMode = .behindWindow
        effect.maskImage = Self.roundedMask(radius: 12)
        effect.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(effect)

        // Thumbnail (click = edit)
        let thumb = ClickableImageView()
        thumb.image = NSImage(contentsOf: url)
        thumb.imageScaling = .scaleProportionallyUpOrDown
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 5
        thumb.layer?.masksToBounds = true
        thumb.layer?.borderWidth = 0.5
        thumb.layer?.borderColor = NSColor.separatorColor.cgColor
        thumb.onClick = { [weak self] in self?.edit() }
        thumb.toolTip = "Open in the editor"
        thumb.translatesAutoresizingMaskIntoConstraints = false
        let box = Self.thumbnailSize(for: thumb.image?.size ?? NSSize(width: 4, height: 3))
        thumb.widthAnchor.constraint(equalToConstant: box.width).isActive = true
        thumb.heightAnchor.constraint(equalToConstant: box.height).isActive = true

        // "✓ Copied to clipboard"
        let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil) ?? NSImage())
        check.contentTintColor = .systemGreen
        check.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let label = NSTextField(labelWithString: "Copied to clipboard")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabelColor
        let status = NSStackView(views: [check, label])
        status.spacing = 4

        let edit = PrimaryButton(title: "Edit", symbol: "pencil", target: self, action: #selector(edit), width: 84)
        edit.toolTip = "Open in the editor to annotate"
        let done = FirstMouseButton(title: "Done", target: self, action: #selector(done))
        done.bezelStyle = .rounded
        done.controlSize = .large // same height as the Edit pill
        done.toolTip = "Keep it on the clipboard without editing"
        let buttons = NSStackView(views: [edit, done])
        buttons.spacing = 8

        let right = NSStackView(views: [status, buttons])
        right.orientation = .vertical
        right.alignment = .leading
        right.spacing = 8

        let row = NSStackView(views: [thumb, right])
        row.alignment = .centerY
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 14)
        row.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(row)

        NSLayoutConstraint.activate([
            effect.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            effect.topAnchor.constraint(equalTo: root.topAnchor),
            effect.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            row.topAnchor.constraint(equalTo: effect.topAnchor),
            row.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])
        panel.contentView = root
        root.layoutSubtreeIfNeeded()
        panel.setContentSize(root.fittingSize)
    }

    private static func thumbnailSize(for size: NSSize) -> NSSize {
        let maxW: CGFloat = 76, maxH: CGFloat = 56
        guard size.width > 0, size.height > 0 else { return NSSize(width: maxW, height: maxH) }
        let s = min(maxW / size.width, maxH / size.height)
        return NSSize(width: max(24, (size.width * s).rounded()), height: max(24, (size.height * s).rounded()))
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = 2 * radius + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    // MARK: Showing / hiding

    /// Places the bubble just below-right of `point` (screen coordinates), kept on that screen.
    private func present(near point: NSPoint) {
        let size = panel.frame.size
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(origin: .zero, size: CGSize(width: 1440, height: 900))
        let gap: CGFloat = 14
        var origin = NSPoint(x: point.x + gap, y: point.y - gap - size.height)
        if origin.x + size.width > visible.maxX { origin.x = point.x - gap - size.width }
        if origin.y < visible.minY { origin.y = point.y + gap }
        origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
        origin.y = min(max(origin.y, visible.minY + 4), visible.maxY - size.height - 4)
        panel.setFrameOrigin(origin)

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 1
        }
        scheduleDismiss()
        Log.write("capture bubble shown at \(Int(origin.x)),\(Int(origin.y))")
    }

    private func scheduleDismiss() {
        dismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.close(animated: true) }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lifetime, execute: work)
    }

    private func close(animated: Bool) {
        guard !closed else { return }
        closed = true
        dismissWork?.cancel()
        if Self.current === self { Self.current = nil }
        guard animated else { panel.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            panel.animator().alphaValue = 0
        }, completionHandler: { [panel] in panel.orderOut(nil) })
    }

    // MARK: Actions

    @objc func edit() {
        close(animated: false)
        onEdit()
    }

    @objc func done() {
        Log.write("capture bubble: done")
        close(animated: true)
    }
}

/// Floating panel that never becomes key, so keyboard input stays with the app underneath.
private final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Reports when the pointer enters/leaves, even though the app is not active.
private final class HoverView: NSView {
    var onHover: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

private final class ClickableImageView: NSImageView {
    var onClick: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}

private final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
