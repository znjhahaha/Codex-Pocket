import Foundation
import PocketCore

extension PocketModel {
    /// Android `WidgetOwner(repo, thread, message)`: what a widget saves is kept per computer, and what the reader
    /// adopts joins the draft while that conversation is in front and is not being edited.
    func widgetOwner(thread: ThreadKey, message: String) -> WidgetOwner {
        WidgetOwner(location: computer?.id ?? "", thread: thread, message: message, adopt: widgetAdopt(thread))
    }

    /// The composer's "交互式回答" entry: puts the hint into the draft so the next reply may carry a widget.
    func adoptWidgetHint() {
        guard let chat = selected else { return }
        widgetOwner(thread: chat.key, message: "").adopt(PocketWidget.hint)
    }

    /// What a widget adopts joins the draft, unless the conversation moved on or a message is being edited.
    private nonisolated func widgetAdopt(_ thread: ThreadKey) -> (String) -> Void {
        { [weak self] text in
            MainActor.assumeIsolated {
                guard let self, self.selected?.key == thread, self.edit == nil else { return }
                let before = self.draft
                let joined = [before, text].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
                self.updateDraft(joined)
            }
        }
    }
}
