import AppKit
import ApplicationServices
import Carbon

@MainActor
final class SelectionMonitor {
    enum Candidate {
        case text(String)
        case copy(SourceApplication)
    }

    var onOffer: ((Candidate, CGPoint) -> Void)?
    var onTranslate: ((Candidate, DispatchTime) -> Void)?
    var onDismiss: (() -> Void)?
    var onShortcutUnavailable: (() -> Void)?

    private let reader = SelectionReader()
    private var monitors: [Any] = []
    private var activationObserver: NSObjectProtocol?
    private var pendingProbe: Task<Void, Never>?
    private var mouseDown: CGPoint?
    private var didDrag = false
    private var hotKey: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?

    var shortcutIsRegistered: Bool { hotKey != nil }

    func start() {
        guard monitors.isEmpty else { return }
        let mouseEvents: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                                 .rightMouseDown, .otherMouseDown, .scrollWheel]
        // Mouse selection can work when the system withholds global keyboard events.
        for events in [mouseEvents, .keyDown] {
            if let token = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
            }) {
                monitors.append(token)
            }
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelOffer() }
        }
        registerShortcut()
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let hotKeyHandler { RemoveEventHandler(hotKeyHandler) }
        hotKey = nil
        hotKeyHandler = nil
        mouseDown = nil
        didDrag = false
        cancelOffer()
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            cancelOffer()
            mouseDown = Self.mousePoint(for: event)
            didDrag = false
        case .leftMouseDragged:
            let location = Self.mousePoint(for: event)
            if let mouseDown {
                didDrag = didDrag || hypot(location.x - mouseDown.x, location.y - mouseDown.y) >= 7
            } else {
                didDrag = true
            }
        case .leftMouseUp:
            cancelOffer()
            let origin = mouseDown
            mouseDown = nil
            let location = Self.mousePoint(for: event)
            let dragged = didDrag || origin.map { hypot($0.x - location.x, $0.y - location.y) >= 7 } == true
            didDrag = false
            let extended = dragged || event.clickCount >= 2 || event.modifierFlags.contains(.shift)
            probe(mouse: location, drag: dragged, retry: extended)
        case .keyDown:
            if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == ClipboardSelection.eventTag { return }
            cancelOffer()
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let arrows: [UInt16] = [123, 124, 125, 126, 115, 116, 119, 121]
            if (flags.contains(.shift) && arrows.contains(event.keyCode))
                || (flags.contains(.command) && event.keyCode == UInt16(kVK_ANSI_A)) {
                probe(retry: true)
            }
        case .rightMouseDown, .otherMouseDown, .scrollWheel:
            cancelOffer()
        default:
            break
        }
    }

    private func probe(mouse: CGPoint? = nil, drag: Bool = false, retry: Bool = false) {
        guard let source = frontmostSource() else { return }
        pendingProbe = Task { [weak self, reader] in
            let pointer = mouse.map(Self.quartzPoint)
            try? await Task.sleep(for: .milliseconds(105))
            guard !Task.isCancelled, let self, self.frontmostSource()?.pid == source.pid else { return }
            var result = await reader.read(source, pointer: pointer, allowCopy: drag)
            if case .empty = result, retry, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(125))
                guard !Task.isCancelled, self.frontmostSource()?.pid == source.pid else { return }
                result = await reader.read(source, pointer: pointer, allowCopy: drag)
            }
            guard !Task.isCancelled, self.frontmostSource()?.pid == source.pid else { return }
            switch result {
            case .text(let selection):
                let point = mouse ?? selection.bounds.map(Self.anchorForBounds) ?? NSEvent.mouseLocation
                self.onOffer?(.text(selection.text), point)
            case .empty(let offerCopy):
                if offerCopy, !IsSecureEventInputEnabled(), let mouse { self.onOffer?(.copy(source), mouse) }
            case .blocked:
                break
            }
        }
    }

    private func translateSelection() {
        let startedAt = DispatchTime.now()
        cancelOffer()
        guard let source = frontmostSource() else { return }
        pendingProbe = Task { [weak self, reader] in
            // Let the hotkey's modifiers settle before a possible Command-C fallback.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, self.frontmostSource()?.pid == source.pid else { return }
            let result = await reader.read(source)
            guard !Task.isCancelled, self.frontmostSource()?.pid == source.pid else { return }
            switch result {
            case .text(let selection): self.onTranslate?(.text(selection.text), startedAt)
            case .empty where !IsSecureEventInputEnabled(): self.onTranslate?(.copy(source), startedAt)
            case .empty: self.onShortcutUnavailable?()
            case .blocked: self.onShortcutUnavailable?()
            }
        }
    }

    func cancelOffer() {
        pendingProbe?.cancel()
        pendingProbe = nil
        onDismiss?()
    }

    private func frontmostSource() -> SourceApplication? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return SourceApplication(app)
    }

    private static func mousePoint(for event: NSEvent) -> CGPoint {
        event.cgEvent.map { quartzPoint($0.location) } ?? NSEvent.mouseLocation
    }

    private static func quartzPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
    }

    private static func anchorForBounds(_ rect: CGRect) -> CGPoint {
        let point = quartzPoint(CGPoint(x: rect.maxX, y: rect.maxY))
        return NSScreen.screens.contains(where: { $0.frame.contains(point) }) ? point : NSEvent.mouseLocation
    }

    private func registerShortcut() {
        guard hotKeyHandler == nil else { return }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = GetApplicationEventTarget()
        let handler = InstallEventHandler(target, { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated {
                Unmanaged<SelectionMonitor>.fromOpaque(context).takeUnretainedValue().translateSelection()
            }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &hotKeyHandler)
        guard handler == noErr else { return }
        let id = EventHotKeyID(signature: OSType(0x53544C54), id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_T), UInt32(optionKey | shiftKey), id, target, 0, &hotKey)
    }
}
