import SwiftUI
import UIKit
import PocketCore

/// Native selection, dictation and keyboard editing; a Stash marker deletes as one unit.
struct ReferenceEditor: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String = "写点什么…"
    var minHeight: CGFloat = 44
    var references: [ReferenceSpan] = []
    var onReferenceEdit: ((String, ReferenceTextEdit?) -> Void)?
    var maxHeight: CGFloat = 180
    var contentInsets: UIEdgeInsets? = nil
    var onFocusChange: ((Bool) -> Void)? = nil
    var focusRequest = 0
    var editable = true
    var onTextFrame: ((CGRect) -> Void)? = nil
    var exposedToAccessibility = true
    var accessibilityID: String? = nil
    var resignFocusRequest = 0
    func makeUIView(context: Context) -> ReferenceEditorView {
        let container = ReferenceEditorView(frame: .zero)
        let view = container.textView; view.delegate = context.coordinator
        view.backgroundColor = .clear; view.font = PFont.uiBody; view.textColor = UIColor(PColor.ink); view.tintColor = UIColor(PColor.accent)
        view.adjustsFontForContentSizeCategory = true; view.isScrollEnabled = true
        view.textContainerInset = contentInsets ?? UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        if contentInsets != nil { view.textContainer.lineFragmentPadding = 0 }
        view.accessibilityLabel = placeholder; view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        (view as? PocketComposerTextView)?.placeholder = placeholder
        container.exposeEditor(exposedToAccessibility)
        view.accessibilityIdentifier = accessibilityID
        return container
    }
    func updateUIView(_ container: ReferenceEditorView, context: Context) {
        let view = container.textView
        context.coordinator.parent = self
        context.coordinator.syncText(view)
        context.coordinator.decorate(view)
        (view as? PocketComposerTextView)?.placeholder = placeholder
        (view as? PocketComposerTextView)?.onTextFrame = onTextFrame
        context.coordinator.syncInteraction(container)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ReferenceEditorView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        return CGSize(width: width, height: min(maxHeight, max(minHeight, uiView.textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)))
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ReferenceEditor
        var pendingEdit: (before: String, edit: ReferenceTextEdit)?
        var displayedText: String
        var focusRequest = 0
        private var resignFocusRequest = 0
        private var focusReportQueued = false
        private struct Decoration: Equatable {
            let storage: ObjectIdentifier
            // Swift String equality normalizes Unicode; UITextView ranges do not.
            let text: [UInt16]
            let references: [NSRange]
            let traits: UITraitCollection
        }
        private var decoration: Decoration?
        init(_ parent: ReferenceEditor) { self.parent = parent; displayedText = parent.text }
        func syncInteraction(_ container: ReferenceEditorView) {
            let view = container.textView, selection = container.textView.selectedRange
            let focusRequested = focusRequest != parent.focusRequest || resignFocusRequest != parent.resignFocusRequest
            if resignFocusRequest != parent.resignFocusRequest {
                resignFocusRequest = parent.resignFocusRequest
                view.resignFirstResponder()
            }
            if !parent.exposedToAccessibility, view.isFirstResponder { view.resignFirstResponder() }
            if view.isEditable != parent.editable { view.isEditable = parent.editable }
            if view.isSelectable != parent.editable { view.isSelectable = parent.editable }
            container.exposeEditor(parent.exposedToAccessibility)
            view.accessibilityIdentifier = parent.accessibilityID
            if focusRequest != parent.focusRequest {
                focusRequest = parent.focusRequest
                if focusRequest > 0, parent.editable, parent.exposedToAccessibility { view.becomeFirstResponder() }
            }
            // UIKit may collapse a selection when focus/editability changes.
            // The retained field reopens at the same selection, like Composer.kt.
            let start = min(selection.location, view.textStorage.length)
            let kept = NSRange(location: start, length: min(selection.length, view.textStorage.length - start))
            if view.selectedRange != kept { view.selectedRange = kept }
            if focusRequested { reportFocus(view) }
        }
        func textViewDidBeginEditing(_ view: UITextView) { reportFocus(view) }
        func textViewDidEndEditing(_ view: UITextView) { reportFocus(view) }
        private func reportFocus(_ view: UITextView) {
            guard parent.onFocusChange != nil, !focusReportQueued else { return }
            focusReportQueued = true
            // A focus request runs inside updateUIView. Deliver its actual
            // result after that SwiftUI update, including an already-focused
            // editor which does not send another didBeginEditing delegate call.
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self else { return }
                self.focusReportQueued = false
                guard let view else { return }
                self.parent.onFocusChange?(view.isFirstResponder)
            }
        }
        func syncText(_ view: UITextView) {
            displayedText = parent.text
            if !(view.text ?? "").utf16.elementsEqual(displayedText.utf16) {
                pendingEdit = nil; decoration = nil
                let caret = min(view.selectedRange.location, displayedText.utf16.count)
                view.text = displayedText
                view.selectedRange = NSRange(location: caret, length: 0)
                // Restoring/clearing a draft does not call textViewDidChange,
                // and an unchanged hint string does not trigger its observer.
                (view as? PocketComposerTextView)?.refreshPlaceholder()
            }
        }
        func textViewDidChange(_ view: UITextView) {
            // A replacement can keep the same characters while UIKit changes
            // their attributes (paste, undo, or committing marked text).
            decoration = nil
            let pending = pendingEdit
            pendingEdit = nil
            if let changed = parent.onReferenceEdit {
                // A picker or another window may have changed the model before UIKit
                // delivers this edit. Its old buffer must not replace that newer draft.
                guard (pending?.before ?? displayedText).utf16.elementsEqual(parent.text.utf16) else {
                    syncText(view); decorate(view); return
                }
                displayedText = view.text ?? ""
                changed(displayedText, pending?.edit)
            }
            else { parent.text = view.text }
            decorate(view); (view as? PocketComposerTextView)?.refreshPlaceholder()
        }
        func decorate(_ view: UITextView) {
            guard view.markedTextRange == nil else { decoration = nil; return }
            let value = view.text ?? "", full = NSRange(location: 0, length: (value as NSString).length)
            let ranges = ReferenceDraft(text: value, spans: parent.references).spans.map(\.range)
            let next = Decoration(storage: ObjectIdentifier(view.textStorage), text: Array(value.utf16), references: ranges, traits: view.traitCollection)
            guard decoration != next else { return }
            // Publish before the batch: storage processing may itself request layout.
            decoration = next
            view.textStorage.beginEditing()
            view.textStorage.addAttributes(PFont.uiAttributes(PType.body, compatibleWith: view.traitCollection), range: full)
            view.textStorage.addAttribute(.foregroundColor, value: UIColor(PColor.ink), range: full)
            view.textStorage.removeAttribute(.backgroundColor, range: full)
            if let regex = try? NSRegularExpression(pattern: #"\[Stash #\d{1,9}\]"#) {
                for match in regex.matches(in: value, range: full) { view.textStorage.addAttributes([.backgroundColor: UIColor(PColor.accent).withAlphaComponent(0.12), .foregroundColor: UIColor(PColor.muted)], range: match.range) }
            }
            for range in ranges {
                view.textStorage.addAttributes([.backgroundColor: UIColor(PColor.accent).withAlphaComponent(0.12), .foregroundColor: UIColor(PColor.accent)], range: range)
            }
            view.textStorage.endEditing()
        }
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            pendingEdit = (view.text ?? "", ReferenceTextEdit(start: range.location, end: range.location + range.length, inserted: text))
            guard view.markedTextRange == nil, range.length > 0, let regex = try? NSRegularExpression(pattern: #"\[Stash #\d{1,9}\]"#) else { return true }
            let original = view.text ?? "", full = NSRange(location: 0, length: (original as NSString).length)
            var expanded = range
            for match in regex.matches(in: original, range: full) where NSIntersectionRange(match.range, range).length > 0 { expanded = NSUnionRange(expanded, match.range) }
            if expanded != range {
                pendingEdit = (original, ReferenceTextEdit(start: expanded.location, end: expanded.location + expanded.length, inserted: text))
                view.text = (original as NSString).replacingCharacters(in: expanded, with: text)
                view.selectedRange = NSRange(location: expanded.location + (text as NSString).length, length: 0)
                textViewDidChange(view); return false
            }
            return true
        }
    }
}

/// Keep a native accessibility boundary below SwiftUI's representable root.
/// Opacity/SwiftUI semantics alone leave UITextView's native AX peer exposed.
final class ReferenceEditorView: UIView {
    let textView: UITextView = PocketComposerTextView(frame: .zero, textContainer: nil)
    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        addSubview(textView)
        exposeEditor(true)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func exposeEditor(_ exposed: Bool) {
        accessibilityElementsHidden = !exposed
        accessibilityElements = exposed ? [textView] : []
        textView.isAccessibilityElement = exposed
        textView.accessibilityElementsHidden = !exposed
        textView.isUserInteractionEnabled = exposed
        textView.isHidden = !exposed
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        textView.frame = bounds
    }
}

private final class PocketComposerTextView: UITextView {
    private let hint = UILabel()
    var onTextFrame: ((CGRect) -> Void)?
    var placeholder = "" { didSet { if placeholder != oldValue { refreshPlaceholder() } } }
    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        hint.isUserInteractionEnabled = false; hint.isAccessibilityElement = false
        hint.numberOfLines = 1; addSubview(hint)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func refreshPlaceholder() {
        hint.text = placeholder; hint.font = font; hint.textColor = UIColor(PColor.muted)
        hint.isHidden = !text.isEmpty; setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let left = textContainerInset.left + textContainer.lineFragmentPadding
        hint.frame = CGRect(x: left, y: textContainerInset.top, width: max(0, bounds.width - left - textContainerInset.right), height: font?.lineHeight ?? 22)
        if let window {
            onTextFrame?(convert(CGRect(x: left, y: textContainerInset.top, width: max(0, bounds.width - left - textContainerInset.right), height: bounds.height), to: window))
        }
    }
}
