import SwiftUI
import UIKit
import PocketCore

/// How long a marked row keeps its tint before it fades.
let transcriptMarkMilliseconds = 900

/// The row a find or a search has brought the reader to, tinted for a moment so that it is seen among the others.
@MainActor final class TranscriptMark: ObservableObject {
    @Published private(set) var row: String?
    /// Counts the marks, so the same row marked again is tinted again.
    @Published private(set) var serial = 0
    func show(_ key: String) { row = key; serial += 1 }
    func clear() { row = nil }
}

/// Plays the mark behind the row `key`: the tint comes in, stays a moment and fades. Only the marked row draws it.
private struct ConversationRowMark: ViewModifier {
    @ObservedObject var mark: TranscriptMark
    let key: String
    @State private var level: Double = 0
    private var motion = PocketMotionPolicy()

    init(mark: TranscriptMark, key: String) { self.mark = mark; self.key = key }

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(PColor.accentSoft)
                    .padding(.horizontal, -8).padding(.vertical, -4)
                    .opacity(level)
                    .allowsHitTesting(false)
            }
            .onChange(of: mark.row) { _, row in if row != key { level = 0 } }
            .task(id: mark.serial) {
                guard mark.row == key else { return }
                let serial = mark.serial
                withAnimation(motion.animation(PocketMotion.entrance)) { level = 1 }
                do { try await Task.sleep(for: .milliseconds(transcriptMarkMilliseconds)) } catch { return }
                guard !Task.isCancelled, mark.serial == serial else { return }
                withAnimation(motion.animation(PocketMotion.exit)) { level = 0 }
                do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
                if !Task.isCancelled, mark.serial == serial { mark.clear() }
            }
    }
}

extension View {
    /// The tint behind this row while [mark] names [key].
    func transcriptMark(_ mark: TranscriptMark, key: String) -> some View { modifier(ConversationRowMark(mark: mark, key: key)) }
}

/// A find in the open conversation, as its page and its menu share it: whether the bar is open. What is typed and
/// found is read by the bar alone, never by the page.
@MainActor final class ConversationFindState: ObservableObject {
    @Published private(set) var open = false
    /// Counts the openings: each one takes the field's focus.
    @Published private(set) var opened = 0
    func show() { open = true; opened += 1 }
    func close() { open = false }
}

/// The messages that say `query`, as one reading of the conversation found them.
struct FindRead: Equatable {
    let query: String
    let matches: [FindMatch]
}

/// What the bar keeps: what is typed and what the conversation said to it.
@MainActor final class ConversationFindTyping: ObservableObject {
    @Published var text = ""
    /// What the conversation was last read through for and what was found, as the reading left it; nil while nothing is looked for.
    @Published var read: FindRead?
    @Published var result = FindResult()
    /// The reader asked to look further back: reading older pages and their end are said only then.
    @Published var asked = false
    /// The opening whose field took the focus: the bar coming back does not raise the keyboard again by itself.
    var focused = 0
}

private struct FindReading: Equatable {
    let query: String?
    let rows: [FindRow]
}

/// Finds words in the open conversation: a field, how many messages say them and which one the reader is at, the way
/// to the one before and after, and, where the phone has not read the whole conversation, the way to look further
/// back (`more`, `reading`, `exhausted`, `onOlder`). The messages are those of `rows`; they are read through once
/// typing has paused, and again as the rows change. `onGo` takes the reader to a row; `top` names the first row on
/// screen, where a new find begins.
struct ConversationFindBar: View {
    let find: ConversationFindState
    let rows: [ConversationRow]
    let keys: [String]
    let top: () -> String?
    let more: Bool
    let reading: Bool
    let exhausted: Bool
    let onOlder: () -> Void
    let onGo: (String) -> Void
    @StateObject private var typing = ConversationFindTyping()
    @State private var said: FindOlder = .none
    @State private var lastQuery: String?
    @FocusState private var focused: Bool
    private var motion = PocketMotionPolicy()

    init(find: ConversationFindState, rows: [ConversationRow], keys: [String], top: @escaping () -> String?, more: Bool, reading: Bool, exhausted: Bool,
         onOlder: @escaping () -> Void, onGo: @escaping (String) -> Void) {
        self.find = find; self.rows = rows; self.keys = keys; self.top = top; self.more = more; self.reading = reading
        self.exhausted = exhausted; self.onOlder = onOlder; self.onGo = onGo
    }

    private var query: String? { ConversationFinds.query(typing.text) }
    private var older: FindOlder {
        guard query != nil else { return .none }
        return ConversationFinds.older(more: more, reading: reading, exhausted: exhausted, asked: typing.asked)
    }

    /// Takes up what the conversation was read through for: the reader keeps the message they are at under the same
    /// words, and goes to the nearest match when the words are new or the message is gone.
    private func adopt(_ read: FindRead?) {
        let old = typing.result
        let next: FindResult
        if let read {
            let matches = read.matches
            let first = top().flatMap { keys.firstIndex(of: $0) } ?? 0
            next = ConversationFinds.found(old: old, query: read.query, matches: matches) {
                ConversationFinds.nearest(matches: matches, keys: keys, first: first)
            }
        } else {
            next = FindResult()
        }
        typing.result = next
        if ConversationFinds.moves(old: old, next: next, asked: typing.asked), let row = next.match?.row { onGo(row) }
    }

    private func step(_ forward: Bool) {
        let next = ConversationFinds.step(typing.result, forward: forward)
        typing.result = next
        if let row = next.match?.row { onGo(row) }
    }

    private func close() {
        focused = false
        typing.text = ""
        find.close()
    }

    var body: some View {
        let result = typing.result
        let current = query
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                TextField("在对话中查找", text: $typing.text)
                    .focused($focused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { if !result.matches.isEmpty { step(true) } }
                    .pocketTextField(bare: true)
                    .padding(.leading, 16).padding(.trailing, 8)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .accessibilityLabel("在对话中查找")
                    .accessibilityIdentifier("conversation-find-field")
                if current != nil, !result.query.isEmpty {
                    Group {
                        if result.matches.isEmpty {
                            Text("无结果").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).lineLimit(1)
                        } else {
                            Text("\(result.current + 1)/\(result.matches.count)")
                                .pocketText(PType.labelSmall).monospacedDigit().foregroundStyle(PColor.muted).lineLimit(1)
                                .accessibilityLabel("第 \(result.current + 1) 个，共 \(result.matches.count) 个")
                        }
                    }
                    .padding(.leading, 8)
                    .accessibilityIdentifier("conversation-find-count")
                }
                PocketIconButton(icon: "ExpandLess", label: "上一个", action: { step(false) })
                    .disabled(result.matches.isEmpty)
                    .accessibilityIdentifier("conversation-find-previous")
                PocketIconButton(icon: "ExpandMore", label: "下一个", action: { step(true) })
                    .disabled(result.matches.isEmpty)
                    .accessibilityIdentifier("conversation-find-next")
                PocketIconButton(icon: "Close", label: "关闭", action: close)
                    .accessibilityIdentifier("conversation-find-close")
            }
            if older != .none {
                HStack(spacing: 0) {
                    if said == .exhausted {
                        Text("已查到最早的记录").pocketText(PType.labelSmall).foregroundStyle(PColor.muted).lineLimit(1)
                            .padding(.leading, 12).padding(.top, 2).padding(.bottom, 12)
                            .accessibilityIdentifier("conversation-find-exhausted")
                    } else {
                        Button {
                            typing.asked = true
                            onOlder()
                        } label: {
                            HStack(spacing: 6) {
                                if said == .reading {
                                    ProgressView().controlSize(.mini).tint(PColor.muted).frame(width: 16, height: 16)
                                        .accessibilityIdentifier("conversation-find-reading")
                                } else {
                                    PocketGlyph(icon: "ArrowUpward", size: 16)
                                }
                                Text("继续向前查找").pocketText(PType.label)
                            }
                            .foregroundStyle(PColor.muted)
                        }
                        .buttonStyle(PocketRowButtonStyle())
                        .disabled(said != .offered)
                        .padding(.leading, 4).padding(.bottom, 6)
                        .accessibilityIdentifier("conversation-find-older")
                    }
                    Spacer(minLength: 0)
                }.padding(.trailing, 12)
            }
        }
        .padding(.horizontal, 0).padding(.vertical, 2)
        .background(PColor.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(PColor.line.opacity(0.7), lineWidth: 0.5).allowsHitTesting(false))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-find-bar")
        .onChange(of: older) { _, value in if value != .none { said = value } }
        .onChange(of: typing.read) { _, read in adopt(read) }
        .task(id: FindReading(query: query, rows: rows.map { FindRow(id: $0.id, items: $0.items, folded: $0.processID != nil) })) {
            let reading = FindReading(query: query, rows: rows.map { FindRow(id: $0.id, items: $0.items, folded: $0.processID != nil) })
            guard let wanted = reading.query else {
                lastQuery = nil
                typing.read = nil
                return
            }
            if wanted != lastQuery {
                lastQuery = wanted
                do { try await Task.sleep(for: .milliseconds(ConversationFinds.debounceMilliseconds)) } catch { return }
            }
            let rows = reading.rows
            let found = await Task.detached(priority: .userInitiated) { ConversationFinds.matches(rows: rows, query: wanted) }.value
            guard !Task.isCancelled else { return }
            typing.read = FindRead(query: wanted, matches: found)
        }
        .task(id: find.opened) {
            guard find.open, typing.focused != find.opened else { return }
            typing.focused = find.opened
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            if !Task.isCancelled { focused = true }
        }
    }
}
