import AppKit

// Native text input owns marked text, candidate navigation and draft completion.
enum CanvasEditAction: Equatable {
    case commit, cancel, child, parent
}

@MainActor final class CanvasTextEditor: NSTextView {
    var finish: ((CanvasEditAction) -> Void)?
    var changed: (() -> Void)?
    var lostFocus: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Candidate selection belongs to the input method, including Return,
        // Escape and Tab. Never tear down an active marked-text composition.
        if hasMarkedText() { super.keyDown(with: event); return }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        switch event.keyCode {
        case 36, 76:
            if modifiers == .shift || modifiers == .option || modifiers == .command || modifiers == .control {
                insertText("\n", replacementRange: selectedRange())
            } else if modifiers.isEmpty {
                finish?(.commit)
            } else {
                super.keyDown(with: event)
            }
        case 48:
            if modifiers.isEmpty || modifiers == .shift {
                finish?(modifiers == .shift ? .parent : .child)
            } else {
                super.keyDown(with: event)
            }
        case 53:
            if modifiers.isEmpty { finish?(.cancel) }
            else { super.keyDown(with: event) }
        default:
            super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if !hasMarkedText(), event.keyCode == 36 || event.keyCode == 76 {
            if modifiers == .shift || modifiers == .option || modifiers == .command || modifiers == .control {
                insertText("\n", replacementRange: selectedRange())
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func didChangeText() {
        super.didChangeText()
        changed?()
    }

    override func resignFirstResponder() -> Bool {
        // Keep an unfinished candidate in its input context. Pointer actions
        // follow the same composition boundary as workspace commands.
        guard !hasMarkedText() else { return false }
        let accepted = super.resignFirstResponder()
        // A click into another control must keep its new first responder.
        // Keyboard completion may return focus to the canvas; focus loss may not.
        if accepted { lostFocus?() }
        return accepted
    }
}
