import AppKit
import Carbon.HIToolbox
import Foundation

/// 用户自定义快捷键的持久化（UserDefaults）。
/// 交互对齐 Snipaste：每个功能一个全局键位，可改、可清空、可恢复默认。
enum HotkeyStore {

    private static let defaults = UserDefaults.standard
    /// 清空后的占位：keyCode = -1
    static let disabledKeyCode = -1

    struct Chord: Equatable {
        var keyCode: Int
        var modifiers: UInt32
    }

    enum Action: String, CaseIterable {
        case screenshot
        case recording
        case longCapture

        var label: String {
            switch self {
            case .screenshot: return L10n.text("截图", "Screenshot")
            case .recording: return L10n.text("录屏", "Screen Recording")
            case .longCapture: return L10n.text("滚动长截图", "Scrolling Capture")
            }
        }

        var defaultChord: Chord {
            switch self {
            case .screenshot:
                return Chord(keyCode: kVK_ANSI_S, modifiers: UInt32(optionKey | shiftKey))
            case .recording:
                return Chord(keyCode: kVK_ANSI_W, modifiers: UInt32(optionKey | shiftKey))
            case .longCapture:
                return Chord(keyCode: kVK_ANSI_L, modifiers: UInt32(optionKey | shiftKey))
            }
        }
    }

    /// 当前生效键位。`nil` 表示用户已清空，该功能只能从菜单栏触发。
    static func currentChord(for action: Action) -> Chord? {
        let saved = defaults.array(forKey: storageKey(for: action)) as? [Int]
        guard let saved, saved.count == 2 else {
            return action.defaultChord
        }
        if saved[0] == disabledKeyCode {
            return nil
        }
        // keyCode 0 是 A，不能用 `> 0` 判断
        guard saved[0] >= 0, saved[1] >= 0 else {
            return action.defaultChord
        }
        return Chord(keyCode: saved[0], modifiers: UInt32(saved[1]))
    }

    static func setChord(_ chord: Chord?, for action: Action) {
        if let chord {
            defaults.set([chord.keyCode, Int(chord.modifiers)], forKey: storageKey(for: action))
        } else {
            defaults.set([disabledKeyCode, 0], forKey: storageKey(for: action))
        }
    }

    static func resetToDefault(for action: Action) {
        defaults.removeObject(forKey: storageKey(for: action))
    }

    static func resetAll() {
        for action in Action.allCases {
            resetToDefault(for: action)
        }
    }

    /// 与其他功能撞键时返回对方
    static func conflictingAction(for chord: Chord, excluding action: Action) -> Action? {
        for other in Action.allCases where other != action {
            if currentChord(for: other) == chord {
                return other
            }
        }
        return nil
    }

    /// Snipaste 默认不允许单键 / 仅 Shift 组合；F1–F12 可以单独作为全局热键。
    static func isAllowed(_ chord: Chord) -> Bool {
        if isFunctionKey(chord.keyCode) { return true }
        let strong = UInt32(cmdKey | optionKey | controlKey)
        return chord.modifiers & strong != 0
    }

    static func isFunctionKey(_ keyCode: Int) -> Bool {
        switch keyCode {
        case kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
             kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12:
            return true
        default:
            return false
        }
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var modifiers: UInt32 = 0
        if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
        if flags.contains(.option) { modifiers |= UInt32(optionKey) }
        if flags.contains(.control) { modifiers |= UInt32(controlKey) }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        return modifiers
    }

    // MARK: - 展示

    static func displayString(for action: Action) -> String {
        displayString(currentChord(for: action))
    }

    static func displayString(_ chord: Chord?) -> String {
        guard let chord else { return L10n.text("无", "None") }
        return displayString(keyCode: chord.keyCode, modifiers: chord.modifiers)
    }

    /// Carbon 修饰键掩码 → 可读字符串（顺序：⌃⌥⇧⌘，与系统菜单一致）
    static func displayString(keyCode: Int, modifiers: UInt32) -> String {
        var parts: [String] = []
        if modifiers & UInt32(controlKey) != 0 { parts.append("⌃") }
        if modifiers & UInt32(optionKey) != 0 { parts.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0 { parts.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0 { parts.append("⌘") }
        parts.append(keyEquivalent(for: keyCode))
        return parts.joined()
    }

    static func keyEquivalent(for keyCode: Int) -> String {
        switch keyCode {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_Space: return L10n.text("空格", "Space")
        case kVK_Tab: return "Tab"
        case kVK_Return: return "↩"
        case kVK_Delete: return "⌫"
        case kVK_ForwardDelete: return "⌦"
        case kVK_Escape: return "Esc"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Grave: return "`"
        default: return L10n.text("键(\(keyCode))", "Key (\(keyCode))")
        }
    }

    private static func storageKey(for action: Action) -> String {
        "hotkey.\(action.rawValue)"
    }
}
