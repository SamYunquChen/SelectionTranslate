import AppKit
import Carbon

enum ConfigurableShortcut: String, CaseIterable {
    case selection = "selectionTranslationShortcut"
    case input = "inputTranslationShortcut"
    case screenshot = "screenshotShortcut"

    var title: String {
        switch self {
        case .selection: "翻译选区"
        case .input: "输入翻译"
        case .screenshot: "截图翻译"
        }
    }

    var action: GlobalShortcut.Action {
        switch self {
        case .selection: .selection
        case .input: .input
        case .screenshot: .screenshot
        }
    }
}

struct Shortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let label: String

    static let translateSelection = Shortcut(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(optionKey | shiftKey), label: "⌥⇧T")

    init(keyCode: UInt32, modifiers: UInt32, label: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.label = label
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers: UInt32 = 0
        var label = ""
        for (flag, modifier, symbol) in [(NSEvent.ModifierFlags.control, controlKey, "⌃"),
                                         (.option, optionKey, "⌥"), (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")] {
            if flags.contains(flag) {
                modifiers |= UInt32(modifier)
                label += symbol
            }
        }
        if let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first, (0xF704...0xF717).contains(scalar.value) {
            label += "F\(scalar.value - 0xF703)"
        } else {
            guard modifiers != 0 else { return nil }
            let names = [kVK_Space: "空格", kVK_Tab: "⇥", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤",
                         kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_Home: "↖", kVK_End: "↘",
                         kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                         kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
            guard let key = names[Int(event.keyCode)] ?? event.charactersIgnoringModifiers?.uppercased(), !key.isEmpty else {
                return nil
            }
            label += key
        }
        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers, label: label)
    }

    func matches(_ other: Shortcut) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }
}

@MainActor
final class GlobalShortcut {
    enum Action: UInt32 { case selection = 1, screenshot, input }

    private static let signature: OSType = 0x53544C54
    private let action: Action
    private let onPress: () -> Void
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?

    init?(shortcut: Shortcut, action: Action, onPress: @escaping () -> Void) {
        self.action = action
        self.onPress = onPress
        let target = GetApplicationEventTarget()
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(target, { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let readStatus = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard readStatus == noErr else { return OSStatus(eventNotHandledErr) }
            return MainActor.assumeIsolated {
                let shortcut = Unmanaged<GlobalShortcut>.fromOpaque(context).takeUnretainedValue()
                guard id.signature == GlobalShortcut.signature, id.id == shortcut.action.rawValue else {
                    return OSStatus(eventNotHandledErr)
                }
                shortcut.onPress()
                return noErr
            }
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return nil }
        let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let preservesDefault = action == .selection && shortcut.matches(.translateSelection)
        let flags = preservesDefault ? 0 : OptionBits(kEventHotKeyExclusive)
        guard RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, target, flags, &hotKey) == noErr else {
            unregister()
            return nil
        }
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
        hotKey = nil
        handler = nil
    }
}
