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
            if let special = specialKey(for: press.key) {
                onKeyEvent?(special.keysym, true)
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled: Set<UIPress> = []
        for press in presses {
            if let special = specialKey(for: press.key) {
                onKeyEvent?(special.keysym, false)
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty {
            super.pressesEnded(unhandled, with: event)
        }
    }

    private func specialKey(for key: UIKey?) -> VNCSpecialKey? {
        guard let key else { return nil }
        switch key.keyCode {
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
