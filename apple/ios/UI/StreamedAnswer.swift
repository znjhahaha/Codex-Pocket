import SwiftUI
import PocketCore

/// A reply that is still being written is let out at a speed that follows how much has arrived, so a burst reads as
/// writing and a steady stream is shown as it comes (Android `rememberStreamedText` in `StreamPace.kt`). A reply
/// that was already complete when first seen, and one first seen part way through, are shown whole: only what
/// arrives while the row is on screen is paced. With motion off the whole text is always shown.
struct StreamedAnswer: View {
    let text: String
    let streaming: Bool
    /// Whose widget a `pocket_ui` block in this reply is drawn for.
    var widget: WidgetOwner? = nil
    @State private var pace: StreamPace?
    @State private var prefix = ""
    private var motion = PocketMotionPolicy()

    init(text: String, streaming: Bool, widget: WidgetOwner? = nil) { self.text = text; self.streaming = streaming; self.widget = widget }

    private struct Step: Equatable { let text: String; let streaming: Bool }
    private var step: Step { Step(text: text, streaming: streaming) }

    private var displayed: String {
        guard let pace, pace.position < text.count, text.hasPrefix(prefix) else { return text }
        return prefix
    }

    var body: some View {
        let answer = AnswerDirectives.parse(displayed)
        Group {
            if let parts = answer.commentParts {
                CodeCommentPlainText(parts: parts) { MarkdownView(text: $0, widget: widget, writing: streaming) }
            } else {
                MarkdownView(text: answer.text, widget: widget, writing: streaming)
            }
        }
        .task(id: step) { await follow(text, streaming: streaming) }
    }

    private func follow(_ target: String, streaming live: Bool) async {
        guard motion.allowed else { pace = nil; prefix = target; return }
        // A finished reply that was never seen being written has nothing to pace.
        guard pace != nil || live else { return }
        var current = pace ?? StreamPace(shown: target.count)
        if pace == nil { pace = current; prefix = target; return }
        if !target.hasPrefix(prefix) {
            // Rewritten rather than continued (a reconnect read it again): there is nothing to carry on from.
            current.reset(length: target.count)
            pace = current; prefix = target
            return
        }
        while !Task.isCancelled, current.position < target.count {
            current.advance(target: target.count, seconds: 1.0 / 60.0, finishing: !live)
            prefix = StreamText.cut(target, current.position)
            pace = current
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        }
    }
}
