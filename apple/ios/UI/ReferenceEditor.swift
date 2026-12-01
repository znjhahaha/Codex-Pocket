import SwiftUI
import UIKit
import PocketCore

/// Native selection, dictation and keyboard editing; a Stash marker deletes as one unit.
struct ReferenceEditor: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String = "写点什么…"
    var minHeight: CGFloat = 44
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(); view.delegate = context.coordinator
        view.backgroundColor = .clear; view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true; view.isScrollEnabled = true
        view.textContainerInset = UIEdgeInsets(top: 10, left: 6, bottom: 10, right: 6)
        view.accessibilityLabel = placeholder; view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.text != text {
            let selection = view.selectedRange
            view.text = text
            view.selectedRange = NSRange(location: min(selection.location, (text as NSString).length), length: 0)
        }
        context.coordinator.decorate(view)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 300
        return CGSize(width: width, height: min(180, max(minHeight, uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)))
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ReferenceEditor
        init(_ parent: ReferenceEditor) { self.parent = parent }
        func textViewDidChange(_ view: UITextView) { parent.text = view.text; decorate(view) }
        func decorate(_ view: UITextView) {
            guard view.markedTextRange == nil else { return }
            let value = view.text ?? "", full = NSRange(location: 0, length: (value as NSString).length)
            view.textStorage.beginEditing()
            view.textStorage.addAttributes([.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label], range: full)
            view.textStorage.removeAttribute(.backgroundColor, range: full)
            if let regex = try? NSRegularExpression(pattern: #"\[Stash #\d{1,9}\]"#) {
                for match in regex.matches(in: value, range: full) { view.textStorage.addAttributes([.backgroundColor: UIColor(rgb: 0x70568D).withAlphaComponent(0.12), .foregroundColor: UIColor.secondaryLabel], range: match.range) }
            }
            view.textStorage.endEditing()
        }
        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard view.markedTextRange == nil, range.length > 0, let regex = try? NSRegularExpression(pattern: #"\[Stash #\d{1,9}\]"#) else { return true }
            let original = view.text ?? "", full = NSRange(location: 0, length: (original as NSString).length)
            var expanded = range
            for match in regex.matches(in: original, range: full) where NSIntersectionRange(match.range, range).length > 0 { expanded = NSUnionRange(expanded, match.range) }
            if expanded != range {
                view.text = (original as NSString).replacingCharacters(in: expanded, with: text)
                view.selectedRange = NSRange(location: expanded.location + (text as NSString).length, length: 0)
                textViewDidChange(view); return false
            }
            return true
        }
    }
}
