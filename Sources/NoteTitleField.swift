import AppKit
import SwiftUI

/// A title click must start editing on the first click into an inactive card.
private final class CardTitleTextField: NSTextField {
    var onMouseDown: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
        super.mouseDown(with: event)
    }
}

/// The native field is the focus endpoint. SwiftUI owns its value, while the
/// bridge only keeps a weak reference tied to this note and view's lifetime.
struct NoteTitleField: NSViewRepresentable {
    @Binding var text: String
    let bridge: EditorBridge
    let noteID: String
    var fontSize: CGFloat
    var ink: NSColor
    var requestInitialFocus = false
    var didFocus: () -> Void = {}
    var onSubmit: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NoteTitleField
        weak var field: NSTextField?
        var pendingFocus = false
        var appliedInitialFocus = false
        var generation = 0
        private var submitting = false

        init(_ parent: NoteTitleField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.bridge.cancelPendingBodyFocus()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText() else { return false }
            guard let field = control as? NSTextField else { return false }
            submit(field)
            return true
        }

        /// Single-line field editors can finish Return by sending the control's
        /// action instead of going through the command delegate. Both routes
        /// must use the same commit and focus handoff.
        @objc func submit(_ field: NSTextField) {
            guard !submitting, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            submitting = true
            // Finish the latest field value and cancel any queued initial-title
            // focus before handing input to a possibly still-mounting body.
            parent.text = field.stringValue
            appliedInitialFocus = true
            pendingFocus = false
            generation &+= 1
            parent.didFocus()
            parent.onSubmit()
            parent.bridge.focusBodyAfterTitle(for: parent.noteID)
            // Fence duplicate action/command callbacks from this Return only;
            // a subsequent Return must still work if the body is mounting.
            DispatchQueue.main.async { [weak self] in self?.submitting = false }
        }

        func requestFocus(attempts: Int = 80) {
            guard !appliedInitialFocus, parent.requestInitialFocus, !pendingFocus else { return }
            pendingFocus = true
            let requestGeneration = generation
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == requestGeneration else { return }
                self.pendingFocus = false
                guard let field = self.field, self.parent.bridge.titleTextField === field,
                      self.parent.bridge.titleFocusNoteID == self.parent.noteID else { return }
                if self.parent.bridge.focusTitle(for: self.parent.noteID) {
                    self.appliedInitialFocus = true
                    self.parent.didFocus()
                } else if attempts > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60.0) { [weak self] in
                        guard let self, self.generation == requestGeneration else { return }
                        self.requestFocus(attempts: attempts - 1)
                    }
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = CardTitleTextField(string: text)
        field.onMouseDown = { [weak bridge] in bridge?.cancelPendingBodyFocus() }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEditable = true
        field.isSelectable = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.usesSingleLineMode = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit(_:))
        field.cell?.sendsActionOnEndEditing = false
        field.setAccessibilityLabel(L10n.text("note.title_prompt"))
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        bridge.titleTextField = field
        bridge.titleFocusNoteID = noteID
        field.font = .systemFont(ofSize: fontSize, weight: .semibold)
        field.textColor = ink.withAlphaComponent(0.92)
        field.placeholderAttributedString = NSAttributedString(
            string: L10n.text("note.title_prompt"),
            attributes: [.font: field.font!, .foregroundColor: ink.withAlphaComponent(0.5)])
        if field.stringValue != text, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            field.stringValue = text
        }
        context.coordinator.requestFocus()
    }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        coordinator.generation &+= 1
        field.delegate = nil
        field.target = nil
        field.action = nil
        if coordinator.parent.bridge.titleTextField === field {
            coordinator.parent.bridge.titleTextField = nil
            coordinator.parent.bridge.titleFocusNoteID = nil
        }
    }
}
