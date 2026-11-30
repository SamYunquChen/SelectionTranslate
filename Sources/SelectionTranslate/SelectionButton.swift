import AppKit

@MainActor
final class SelectionButton {
    private let panel: NSPanel
    private var timeout: Task<Void, Never>?
    private var candidate: SelectionMonitor.Candidate?
    var onTranslate: ((SelectionMonitor.Candidate) -> Void)?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 88, height: 36),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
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

        let button = OfferButton(title: "翻译", target: self, action: #selector(translate))
        button.isBordered = false
        button.font = .systemFont(ofSize: 13, weight: .semibold)
        button.image = NSImage(systemSymbolName: "translate", accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.setAccessibilityLabel("翻译选中文字")
        button.toolTip = "翻译选中文字"
        button.frame = content.bounds
        button.autoresizingMask = [.width, .height]
        content.addSubview(button)
    }

    func show(_ candidate: SelectionMonitor.Candidate, near point: CGPoint) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame.insetBy(dx: 6, dy: 6)
        let size = panel.frame.size
        let x = min(max(visible.minX, point.x + 10), visible.maxX - size.width)
        let below = point.y - size.height - 9
        let y = below >= visible.minY ? below : min(point.y + 12, visible.maxY - size.height)
        self.candidate = candidate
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
        candidate = nil
        if panel.isVisible { panel.orderOut(nil) }
    }

    @objc private func translate() {
        guard let candidate else { return }
        hide()
        onTranslate?(candidate)
    }
}

private final class OfferButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
