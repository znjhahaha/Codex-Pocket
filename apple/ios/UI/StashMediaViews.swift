import SwiftUI

/// StashEditorParts.kt's recording/dictation strip replaces the tools in place.
struct StashVoiceControls: View {
    @ObservedObject var audio: NoteAudio
    @ObservedObject var dictation: StashDictation
    let done: () -> Void
    let cancel: () -> Void
    @State private var levels: [CGFloat] = []
    private var motion = PocketMotionPolicy()
    init(audio: NoteAudio, dictation: StashDictation, done: @escaping () -> Void, cancel: @escaping () -> Void) {
        self.audio = audio; self.dictation = dictation; self.done = done; self.cancel = cancel
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { clock in
            let elapsed = audio.recording ? audio.elapsed : dictation.startedAt.map { clock.date.timeIntervalSince($0) } ?? 0
            HStack(spacing: 10) {
                Circle().fill(PColor.danger).frame(width: 9, height: 9)
                    .opacity(motion.allowed ? 1 - 0.65 * abs((elapsed.truncatingRemainder(dividingBy: 1.4) / 0.7) - 1) : 1)
                Text(StashMediaTime.label(elapsed)).pocketText(PType.bodySmall).foregroundStyle(PColor.muted)
                if audio.recording {
                    Canvas { drawing, size in
                        let samples = Array(levels.suffix(Int(size.width / 5)))
                        for (index, level) in samples.enumerated() {
                            let x = size.width - CGFloat(samples.count - index) * 5 + 2.5
                            let reach = (3 + level * (size.height - 3)) / 2
                            var path = Path(); path.move(to: CGPoint(x: x, y: size.height / 2 - reach)); path.addLine(to: CGPoint(x: x, y: size.height / 2 + reach))
                            drawing.stroke(path, with: .color(PColor.ink.opacity(0.35 + 0.65 * Double(index) / Double(max(1, samples.count)))), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        }
                    }.frame(height: 28).frame(maxWidth: .infinity).accessibilityHidden(true)
                } else {
                    Text(dictation.partial.isEmpty ? "正在听，说吧" : String(dictation.partial.suffix(40)))
                        .pocketText(PType.bodySmall).foregroundStyle(dictation.partial.isEmpty ? PColor.faint : PColor.ink)
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                }
                PocketIconButton(icon: "Close", label: audio.recording ? "不要这段录音" : "停止听写", action: cancel)
                    .accessibilityIdentifier("stash-voice-cancel")
                Button(action: done) {
                    PocketGlyph(icon: "Check", size: 18).foregroundStyle(PColor.onSolid)
                        .frame(width: 38, height: 38).background(PColor.solid, in: Circle()).frame(width: 48, height: 48)
                }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel(audio.recording ? "存下这段录音" : "完成听写").accessibilityIdentifier("stash-voice-done")
            }.padding(.leading, 14).padding(.trailing, 4).background(PColor.sunken, in: RoundedRectangle(cornerRadius: 22))
        }.accessibilityIdentifier("stash-voice-bar")
            .task(id: audio.recording) {
                guard audio.recording else { return }
                while !Task.isCancelled && audio.recording {
                    levels.append(audio.meter()); if levels.count > 100 { levels.removeFirst() }
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                }
            }
    }
}

enum StashMediaTime {
    static func label(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds))
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}
