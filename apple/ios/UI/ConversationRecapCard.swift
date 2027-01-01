import SwiftUI
import PocketCore

/// What happened while the reader was away, said once as they come back. It is a layer over the head of the
/// transcript and no row of it: nothing the reader is reading moves when it comes or goes. `onJump` goes to the first
/// row not seen; nil where there is no such row to go to (Android `ConversationRecapCard`).
struct ConversationRecapCard: View {
    let summary: RecapSummary
    let waiting: Int
    let onJump: (() -> Void)?
    let onDismiss: () -> Void
    @State private var paths = false
    private var motion = PocketMotionPolicy()

    init(summary: RecapSummary, waiting: Int, onJump: (() -> Void)?, onDismiss: @escaping () -> Void) {
        self.summary = summary; self.waiting = waiting; self.onJump = onJump; self.onDismiss = onDismiss
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("你离开的 \(recapAway(summary.awayMillis))")
                    .pocketText(PType.titleSmall)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("conversation-recap-title")
                PocketIconButton(icon: "Close", label: "关闭", action: onDismiss)
                    .accessibilityIdentifier("conversation-recap-dismiss")
            }
            .padding(.leading, 12)
            VStack(alignment: .leading, spacing: 4) {
                if !summary.files.isEmpty {
                    Button {
                        withAnimation(motion.animation(PocketMotion.unfold)) { paths.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Text("改了 \(summary.files.count) 个文件").pocketText(PType.bodySmall)
                            PocketGlyph(icon: "ExpandMore", size: 16)
                                .rotationEffect(.degrees(paths ? 180 : 0))
                                .opacity(0.8)
                        }
                    }
                    .buttonStyle(PocketRowButtonStyle())
                    .accessibilityIdentifier("conversation-recap-files")
                    if paths {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(summary.files, id: \.self) { path in
                                    Text(path)
                                        .pocketText(PType.caption)
                                        .foregroundStyle(PColor.inkMuted)
                                        .lineLimit(1)
                                        .truncationMode(.head)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                        .frame(maxHeight: 132)
                        .accessibilityIdentifier("conversation-recap-paths")
                        .transition(.opacity)
                    }
                }
                ForEach(Array(recapLines(summary: summary, waiting: waiting).enumerated()), id: \.offset) { item in
                    Text(item.element).pocketText(PType.bodySmall)
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let onJump {
                Button(action: onJump) {
                    HStack(spacing: 6) {
                        PocketGlyph(icon: "ArrowDownward", size: 18)
                        Text("从这里看起").pocketText(PType.label).lineLimit(1)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(minHeight: PSpace.touch)
                }
                .buttonStyle(PocketRowButtonStyle())
                .accessibilityIdentifier("conversation-recap-jump")
            } else {
                Color.clear.frame(height: 10)
            }
        }
        .padding(.leading, 4).padding(.trailing, 4).padding(.top, 2).padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Opaque, and it takes what touches it: a tap on it is not a tap on the row under it.
        .background(PColor.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(PColor.line.opacity(0.7), lineWidth: 0.5).allowsHitTesting(false))
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("conversation-recap")
    }
}

/// Shows `ConversationRecapCard` while `summary` is not nil and fades it out once it is, keeping what it last said on
/// it while it leaves. The motion is skipped where motion is not allowed.
struct ConversationRecapLayer: View {
    let summary: RecapSummary?
    let waiting: Int
    let onJump: (() -> Void)?
    let onDismiss: () -> Void
    @State private var shown: RecapSummary?
    @State private var presented = false
    private var motion = PocketMotionPolicy()

    init(summary: RecapSummary?, waiting: Int, onJump: (() -> Void)?, onDismiss: @escaping () -> Void) {
        self.summary = summary; self.waiting = waiting; self.onJump = onJump; self.onDismiss = onDismiss
    }

    var body: some View {
        ZStack(alignment: .top) {
            if presented, let told = summary ?? shown {
                ConversationRecapCard(summary: told, waiting: waiting, onJump: onJump, onDismiss: onDismiss)
                    .transition(motion.allowed ? AnyTransition.opacity.combined(with: .offset(y: -24)) : .identity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .onChange(of: summary, initial: true) { _, value in
            if let value {
                shown = value
                if !presented { withAnimation(motion.animation(PocketMotion.entrance)) { presented = true } }
            } else if presented {
                withAnimation(motion.animation(PocketMotion.exit)) { presented = false }
            }
        }
    }
}
