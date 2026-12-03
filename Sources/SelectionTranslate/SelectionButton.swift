import AppKit

@MainActor
final class SelectionButton {
    private let panel: NSPanel
    private let button: OfferButton
    private var timeout: Task<Void, Never>?
    private var onTranslate: ((DispatchTime) -> Void)?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 88, height: 36),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        button = OfferButton(title: "", target: nil, action: nil)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let content = NSVisualEffectView(frame: NSRect(origin: .zero, size: panel.frame.size))
        content.material = .popover
        content.state = .active
        content.wantsLayer = true
        content.layer?.cornerRadius = 10
        content.layer?.masksToBounds = true
        content.layer?.borderWidth = 1
        content.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.contentView = content

        button.target = self
        button.action = #selector(translate(_:))
        button.isBordered = false
        button.frame = content.bounds
        button.autoresizingMask = [.width, .height]
        content.addSubview(button)

        let label = NSTextField(labelWithString: "翻译")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.setAccessibilityElement(false)

        let face = NSStackView()
        face.orientation = .horizontal
        face.alignment = .centerY
        face.spacing = 6
        if let symbol = NSImage(systemSymbolName: "translate", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil) {
            let icon = NSImageView(image: symbol)
            icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            icon.imageScaling = .scaleProportionallyDown
            icon.imageAlignment = .alignCenter
            icon.contentTintColor = .labelColor
            icon.setAccessibilityElement(false)
            face.addArrangedSubview(icon)
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 17),
                icon.heightAnchor.constraint(equalToConstant: 17)
            ])
        }
        face.addArrangedSubview(label)
        face.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(face)
        NSLayoutConstraint.activate([
            face.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            face.centerYAnchor.constraint(equalTo: button.centerYAnchor)
        ])
    }

    func show(near point: CGPoint, accessibilityLabel: String, onTranslate: @escaping (DispatchTime) -> Void) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let size = panel.frame.size
        let x = min(max(visible.minX, point.x + 10), visible.maxX - size.width)
        let below = point.y - size.height - 9
        let y = below >= visible.minY ? below : min(point.y + 12, visible.maxY - size.height)
        self.onTranslate = onTranslate
        button.setAccessibilityLabel(accessibilityLabel)
        button.toolTip = accessibilityLabel
        panel.setFrameOrigin(CGPoint(x: x, y: y))
        panel.orderFrontRegardless()
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self else { return }
            while self.panel.frame.contains(NSEvent.mouseLocation) && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
            }
            if !Task.isCancelled { self.hide() }
        }
    }

    func hide() {
        timeout?.cancel()
        timeout = nil
        onTranslate = nil
        if panel.isVisible { panel.orderOut(nil) }
    }

    @objc private func translate(_ button: OfferButton) {
        let startedAt = button.pressedAt ?? .now()
        guard let onTranslate else { return }
        hide()
        onTranslate(startedAt)
    }
}

private final class OfferButton: NSButton {
    private(set) var pressedAt: DispatchTime?

    override func mouseDown(with event: NSEvent) {
        pressedAt = .now()
        defer { pressedAt = nil }
        super.mouseDown(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point).map { _ in self }
    }
}
