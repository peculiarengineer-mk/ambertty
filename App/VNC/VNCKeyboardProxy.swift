import SwiftUI
import UIKit
import VNCKit

/// Hidden `UIKeyInput` proxy forwarding iOS software & hardware keyboard input to a VNC session.
struct VNCKeyboardProxyView: UIViewRepresentable {
    @Binding var isActive: Bool
    let onText: (String) -> Void
    let onSpecialKey: (VNCSpecialKey) -> Void
    let onKeyEvent: (UInt32, Bool) -> Void

    func makeUIView(context: Context) -> VNCKeyInputView {
        let view = VNCKeyInputView()
        view.onText = onText
        view.onSpecialKey = onSpecialKey
        view.onKeyEvent = onKeyEvent
        view.onResignFirstResponder = {
            DispatchQueue.main.async {
                if isActive {
                    isActive = false
                }
            }
        }
        if isActive {
            DispatchQueue.main.async { [weak view] in
                guard let view, view.window != nil, !view.isFirstResponder else { return }
                view.becomeFirstResponder()
            }
        }
        return view
    }

    func updateUIView(_ uiView: VNCKeyInputView, context: Context) {
        uiView.onText = onText
        uiView.onSpecialKey = onSpecialKey
        uiView.onKeyEvent = onKeyEvent

        if isActive, !uiView.isFirstResponder {
            DispatchQueue.main.async {
                uiView.becomeFirstResponder()
            }
        } else if !isActive, uiView.isFirstResponder {
            DispatchQueue.main.async {
                _ = uiView.resignFirstResponder()
            }
        }
    }
}

/// Zero-autocorrect hidden `UIView` conforming to `UIKeyInput` for VNC keyboard input.
final class VNCKeyInputView: UIView, UIKeyInput {
    var onText: ((String) -> Void)?
    var onSpecialKey: ((VNCSpecialKey) -> Void)?
    var onKeyEvent: ((UInt32, Bool) -> Void)?
    var onResignFirstResponder: (() -> Void)?

    private struct ActiveModifiedKey {
        let keysym: UInt32
        let synthesizedModifiers: [VNCSpecialKey]
    }

    private var activeHardwareModifiers: Set<VNCSpecialKey> = []
    private var activeModifiedKeys: [UIKeyboardHIDUsage: ActiveModifiedKey] = [:]

    // MARK: - UITextInputTraits (Zero Autocorrect / Smart Punctuation)

    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var spellCheckingType: UITextSpellCheckingType = .no
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var keyboardType: UIKeyboardType = .asciiCapable

    override var canBecomeFirstResponder: Bool { true }

    var hasText: Bool { true }

    @discardableResult
    override func resignFirstResponder() -> Bool {
        releaseAllActiveHardwareKeys()
        let result = super.resignFirstResponder()
        if result {
            onResignFirstResponder?()
        }
        return result
    }

    func insertText(_ text: String) {
        if text == "\n" || text == "\r" {
            onSpecialKey?(.returnKey)
        } else if text == "\t" {
            onSpecialKey?(.tab)
        } else {
            onText?(text)
        }
    }

    func deleteBackward() {
        onSpecialKey?(.backspace)
    }

    // MARK: - Hardware Keyboard Support

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            guard let key = press.key else {
                unhandled.insert(press)
                continue
            }
            if handleHardwareKeyDown(
                keyCode: key.keyCode,
                charactersIgnoringModifiers: key.charactersIgnoringModifiers,
                modifierFlags: key.modifierFlags
            ) {
                continue
            }
            unhandled.insert(press)
        }
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            guard let key = press.key else {
                unhandled.insert(press)
                continue
            }
            if handleHardwareKeyUp(keyCode: key.keyCode) {
                continue
            }
            unhandled.insert(press)
        }
        if !unhandled.isEmpty {
            super.pressesEnded(unhandled, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            guard let key = press.key else {
                unhandled.insert(press)
                continue
            }
            if handleHardwareKeyUp(keyCode: key.keyCode) {
                continue
            }
            unhandled.insert(press)
        }
        if !unhandled.isEmpty {
            super.pressesCancelled(unhandled, with: event)
        }
    }

    @discardableResult
    func handleHardwareKeyDown(
        keyCode: UIKeyboardHIDUsage,
        charactersIgnoringModifiers: String,
        modifierFlags: UIKeyModifierFlags
    ) -> Bool {
        if let special = Self.specialKey(for: keyCode) {
            if Self.isModifierSpecialKey(special) {
                activeHardwareModifiers.insert(special)
            }
            onKeyEvent?(special.keysym, true)
            return true
        }

        guard let keysym = Self.modifiedHardwareKeysym(
            keyCode: keyCode,
            charactersIgnoringModifiers: charactersIgnoringModifiers,
            modifierFlags: modifierFlags
        ) else {
            return false
        }

        if let existing = activeModifiedKeys.removeValue(forKey: keyCode) {
            onKeyEvent?(existing.keysym, false)
            for mod in existing.synthesizedModifiers.reversed() {
                onKeyEvent?(mod.keysym, false)
            }
        }

        let synthesized = missingModifiers(for: modifierFlags)
        for mod in synthesized {
            onKeyEvent?(mod.keysym, true)
        }
        onKeyEvent?(keysym, true)
        activeModifiedKeys[keyCode] = ActiveModifiedKey(keysym: keysym, synthesizedModifiers: synthesized)
        return true
    }

    @discardableResult
    func handleHardwareKeyUp(keyCode: UIKeyboardHIDUsage) -> Bool {
        if let special = Self.specialKey(for: keyCode) {
            if Self.isModifierSpecialKey(special) {
                activeHardwareModifiers.remove(special)
            }
            onKeyEvent?(special.keysym, false)
            return true
        }

        if let active = activeModifiedKeys.removeValue(forKey: keyCode) {
            onKeyEvent?(active.keysym, false)
            for mod in active.synthesizedModifiers.reversed() {
                onKeyEvent?(mod.keysym, false)
            }
            return true
        }

        return false
    }

    private func releaseAllActiveHardwareKeys() {
        for (_, active) in activeModifiedKeys {
            onKeyEvent?(active.keysym, false)
            for mod in active.synthesizedModifiers.reversed() {
                onKeyEvent?(mod.keysym, false)
            }
        }
        activeModifiedKeys.removeAll()

        for mod in activeHardwareModifiers {
            onKeyEvent?(mod.keysym, false)
        }
        activeHardwareModifiers.removeAll()
    }

    private func missingModifiers(for flags: UIKeyModifierFlags) -> [VNCSpecialKey] {
        var missing: [VNCSpecialKey] = []
        if flags.contains(.control),
           !activeHardwareModifiers.contains(.controlLeft),
           !activeHardwareModifiers.contains(.controlRight) {
            missing.append(.controlLeft)
        }
        if flags.contains(.alternate),
           !activeHardwareModifiers.contains(.altLeft),
           !activeHardwareModifiers.contains(.altRight) {
            missing.append(.altLeft)
        }
        if flags.contains(.command),
           !activeHardwareModifiers.contains(.superLeft),
           !activeHardwareModifiers.contains(.superRight) {
            missing.append(.superLeft)
        }
        if flags.contains(.shift),
           !activeHardwareModifiers.contains(.shiftLeft),
           !activeHardwareModifiers.contains(.shiftRight) {
            missing.append(.shiftLeft)
        }
        return missing
    }

    /// Resolves an X11 keysym for a modifier-keyed hardware key (`Ctrl+...`, `Cmd+...`, `Alt+...`)
    /// where UIKit bypasses `insertText(_:)` or sends non-printable control characters.
    /// Returns `nil` for unmodified or Shift-only printable keys so `UIKeyInput.insertText(_:)` handles them natively.
    static func modifiedHardwareKeysym(
        keyCode: UIKeyboardHIDUsage,
        charactersIgnoringModifiers: String,
        modifierFlags: UIKeyModifierFlags
    ) -> UInt32? {
        guard !modifierFlags.intersection([.control, .alternate, .command]).isEmpty else {
            return nil
        }

        switch keyCode {
        case .keyboardReturnOrEnter, .keyboardReturn:
            return VNCSpecialKey.returnKey.keysym
        case .keyboardTab:
            return VNCSpecialKey.tab.keysym
        case .keyboardDeleteOrBackspace:
            return VNCSpecialKey.backspace.keysym
        case .keyboardSpacebar:
            return 0x0020
        default:
            break
        }

        if let scalar = charactersIgnoringModifiers.unicodeScalars.first,
           let keysym = VNCKeysym.keysym(for: scalar) {
            return keysym
        }

        return fallbackKeysym(for: keyCode)
    }

    private static func fallbackKeysym(for keyCode: UIKeyboardHIDUsage) -> UInt32? {
        let raw = keyCode.rawValue
        let aRaw = UIKeyboardHIDUsage.keyboardA.rawValue
        let zRaw = UIKeyboardHIDUsage.keyboardZ.rawValue
        if raw >= aRaw && raw <= zRaw {
            return UInt32(0x0061 + (raw - aRaw))
        }
        let oneRaw = UIKeyboardHIDUsage.keyboard1.rawValue
        let nineRaw = UIKeyboardHIDUsage.keyboard9.rawValue
        if raw >= oneRaw && raw <= nineRaw {
            return UInt32(0x0031 + (raw - oneRaw))
        }
        if keyCode == .keyboard0 {
            return 0x0030
        }
        return nil
    }

    private static func isModifierSpecialKey(_ key: VNCSpecialKey) -> Bool {
        switch key {
        case .controlLeft, .controlRight, .altLeft, .altRight, .superLeft, .superRight, .shiftLeft, .shiftRight:
            return true
        default:
            return false
        }
    }

    private static func specialKey(for keyCode: UIKeyboardHIDUsage) -> VNCSpecialKey? {
        switch keyCode {
        case .keyboardEscape:         return .escape
        case .keyboardUpArrow:        return .up
        case .keyboardDownArrow:      return .down
        case .keyboardLeftArrow:      return .left
        case .keyboardRightArrow:     return .right
        case .keyboardDeleteForward:  return .delete
        case .keyboardHome:           return .home
        case .keyboardEnd:            return .end
        case .keyboardPageUp:         return .pageUp
        case .keyboardPageDown:       return .pageDown
        case .keyboardInsert:         return .insert
        case .keyboardF1:             return .f1
        case .keyboardF2:             return .f2
        case .keyboardF3:             return .f3
        case .keyboardF4:             return .f4
        case .keyboardF5:             return .f5
        case .keyboardF6:             return .f6
        case .keyboardF7:             return .f7
        case .keyboardF8:             return .f8
        case .keyboardF9:             return .f9
        case .keyboardF10:            return .f10
        case .keyboardF11:            return .f11
        case .keyboardF12:            return .f12
        case .keyboardLeftControl:    return .controlLeft
        case .keyboardRightControl:   return .controlRight
        case .keyboardLeftAlt:        return .altLeft
        case .keyboardRightAlt:       return .altRight
        case .keyboardLeftGUI:        return .superLeft
        case .keyboardRightGUI:       return .superRight
        default:                      return nil
        }
    }
}
