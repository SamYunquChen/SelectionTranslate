import AppKit
import ApplicationServices
import TranslationCore

struct SourceApplication: Sendable {
    let pid: pid_t
    let bundleID: String

    init(_ app: NSRunningApplication) {
        pid = app.processIdentifier
        bundleID = app.bundleIdentifier ?? ""
    }

    var usesChromium: Bool {
        switch bundleID {
        case "com.anthropic.claudefordesktop", "com.openai.codex", "com.openai.chat",
             "com.deepseek.dsh", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders",
             "com.todesktop.230313mzl4w4u92", "com.google.Chrome", "com.microsoft.edgemac",
             "com.brave.Browser", "com.bot.pc.doubaobrowser", "com.tinyspeck.slackmacgap": true
        default: false
        }
    }

    var hasWebContent: Bool {
        usesChromium || ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox"].contains(bundleID)
    }

    var permitsDragFallback: Bool {
        hasWebContent || ["com.tencent.xinWeChat", "com.kingsoft.wpsoffice.mac.global",
                          "com.kingsoft.wpsoffice.mac", "com.apple.Preview", "com.bot.pc.doubao",
                          "com.apple.Terminal", "com.mitchellh.ghostty"].contains(bundleID)
    }
}

struct TextSelection: Sendable {
    let text: String
    // Accessibility positions use the top left of the primary screen as the origin.
    let bounds: CGRect?
}

enum SelectionResult: Sendable {
    case text(TextSelection)
    case empty(offerCopy: Bool)
    case blocked
}

/// AX calls use synchronous IPC. Keep them off the UI thread and bound the fallback search.
final class SelectionReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "SelectionTranslate.Accessibility", qos: .userInitiated)
    private var enabledChromiumPIDs = Set<pid_t>()

    func read(_ source: SourceApplication, dragEnd: CGPoint? = nil) async -> SelectionResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: self.readSelection(source, dragEnd: dragEnd))
            }
        }
    }

    private func readSelection(_ source: SourceApplication, dragEnd: CGPoint?) -> SelectionResult {
        let app = AXUIElementCreateApplication(source.pid)
        AXUIElementSetMessagingTimeout(app, 0.16)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.52
        if source.usesChromium && !enabledChromiumPIDs.contains(source.pid),
           AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
            enabledChromiumPIDs.insert(source.pid)
        }

        let focused = element(app, kAXFocusedUIElementAttribute)
        var current = focused
        var seen = Set<AXUIElement>()
        var focusedFieldIsEmpty = false
        for _ in 0..<7 {
            guard let candidate = current, seen.insert(candidate).inserted else { break }
            if isSecure(candidate) { return .blocked }
            if let text = selectedText(candidate) {
                if !text.isEmpty { return selection(text, candidate) }
                if candidate == focused, let role = role(candidate), ["AXTextField", "AXTextArea"].contains(role) {
                    focusedFieldIsEmpty = true
                }
            }
            if source.hasWebContent, role(candidate) == "AXWebArea", let selection = webSelection(candidate) {
                return selection
            }
            if ProcessInfo.processInfo.systemUptime > deadline { break }
            current = element(candidate, kAXParentAttribute)
        }

        guard !focusedFieldIsEmpty, source.hasWebContent || (dragEnd != nil && source.permitsDragFallback),
              let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) else {
            return .empty(offerCopy: false)
        }

        if source.hasWebContent {
            var pending = [window]
            var index = 0
            while index < pending.count && index < 36 && ProcessInfo.processInfo.systemUptime < deadline {
                let candidate = pending[index]
                index += 1
                if role(candidate) == "AXWebArea" {
                    if !seen.contains(candidate), let selection = webSelection(candidate) { return selection }
                    continue
                }
                pending.append(contentsOf: children(candidate, count: 12))
            }
        }

        guard let dragEnd, source.permitsDragFallback,
              let frame = frame(window), frame.insetBy(dx: 12, dy: 12).contains(dragEnd),
              dragEnd.y > frame.minY + 34 else { return .empty(offerCopy: false) }
        var hit: AXUIElement?
        if AXUIElementCopyElementAtPosition(app, Float(dragEnd.x), Float(dragEnd.y), &hit) == .success,
           let hit {
            if isSecure(hit) { return .blocked }
            if let text = selectedText(hit) {
                if !text.isEmpty { return selection(text, hit) }
                return .empty(offerCopy: false)
            }
            let controls = ["AXButton", "AXCheckBox", "AXScrollBar", "AXSlider", "AXSplitter", "AXTabGroup", "AXMenuItem"]
            if let role = role(hit), controls.contains(role) { return .empty(offerCopy: false) }
        }
        return .empty(offerCopy: true)
    }

    private func selection(_ text: String, _ element: AXUIElement) -> SelectionResult {
        let bounds = value(element, kAXSelectedTextRangeAttribute).flatMap {
            boundsForRange(element, kAXBoundsForRangeParameterizedAttribute, $0)
        }
        return selection(text, bounds: bounds)
    }

    private func selection(_ text: String, bounds: CGRect?) -> SelectionResult {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard TranslationText.hasEnglishLetters(trimmed) else { return .blocked }
        return .text(TextSelection(text: trimmed, bounds: bounds))
    }

    // WebKit and Chromium can expose a selection across DOM nodes through text markers.
    private func webSelection(_ element: AXUIElement) -> SelectionResult? {
        if let text = selectedText(element), !text.isEmpty { return selection(text, element) }
        guard let range = value(element, "AXSelectedTextMarkerRange"),
              let text = parameterizedValue(element, "AXStringForTextMarkerRange", range) as? String,
              !text.isEmpty else { return nil }
        return selection(text, bounds: boundsForRange(element, "AXBoundsForTextMarkerRange", range))
    }

    private func selectedText(_ element: AXUIElement) -> String? {
        if let text = value(element, kAXSelectedTextAttribute) as? String { return text }
        guard let range = value(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(range) == AXValueGetTypeID() else { return nil }
        var selected = CFRange()
        guard AXValueGetValue(range as! AXValue, .cfRange, &selected),
              selected.location >= 0, selected.length >= 0 else { return nil }
        if selected.length == 0 { return "" }
        return parameterizedValue(element, kAXStringForRangeParameterizedAttribute, range) as? String
    }

    private func boundsForRange(_ element: AXUIElement, _ attribute: String, _ range: CFTypeRef) -> CGRect? {
        guard let bounds = parameterizedValue(element, attribute, range),
              CFGetTypeID(bounds) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(bounds as! AXValue, .cgRect, &rect), !rect.isEmpty else { return nil }
        return rect
    }

    private func parameterizedValue(_ element: AXUIElement, _ attribute: String, _ parameter: CFTypeRef) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString,
                                                         parameter, &result) == .success else { return nil }
        return result
    }

    private func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }

    private func isSecure(_ element: AXUIElement) -> Bool {
        (value(element, kAXSubroleAttribute) as? String) == "AXSecureTextField"
            || role(element) == "AXSecureTextField"
    }

    private func role(_ element: AXUIElement) -> String? {
        value(element, kAXRoleAttribute) as? String
    }

    private func element(_ parent: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let raw = value(parent, attribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private func children(_ element: AXUIElement, count: Int) -> [AXUIElement] {
        var total = 0
        var children: CFArray?
        guard AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &total) == .success,
              total > 0, AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString,
                                                       0, min(count, total), &children) == .success else { return [] }
        return children as? [AXUIElement] ?? []
    }

    private func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result
    }
}
