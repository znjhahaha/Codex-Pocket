import SwiftUI
import PocketCore

/// The last two parts of a working directory: the project a reader recognises, not the whole path.
func terminalPlace(_ cwd: String) -> String {
    let parts = cwd.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: { $0 == "/" || $0 == "\\" }).filter { !$0.isEmpty }
    return parts.suffix(2).joined(separator: "/")
}

/// Commands a conversation left running are a capsule above the composer and, behind it, a panel: what each one is,
/// what it is printing now, how much of the computer it is using, and a way to stop it. The capsule appears only for
/// something that is still going after its turn, or that has been going a while; a command that is over in a moment
/// is the transcript's business.
struct TerminalsCapsuleSlot: View {
    let count: Int
    let onClick: () -> Void
    @State private var shown = 0
    private var motion = PocketMotionPolicy()
    init(count: Int, onClick: @escaping () -> Void) { self.count = count; self.onClick = onClick }
    var body: some View {
        Group {
            if count > 0 {
                TerminalsCapsule(count: Swift.max(count, shown), onClick: onClick)
                    .padding(.bottom, 6)
                    .transition(motion.allowed ? .opacity.combined(with: .scale(scale: 0.86)) : .opacity)
            }
        }
        .onChange(of: count) { _, next in if next > 0 { shown = next } }
        .animation(motion.animation(PocketMotion.state), value: count > 0)
    }
}

struct TerminalsCapsule: View {
    let count: Int
    let onClick: () -> Void
    var body: some View {
        Button(action: onClick) {
            HStack(spacing: 6) {
                PocketGlyph(icon: "Terminal", size: 16, working: true)
                Text("\(count)").font(PFont.label).monospacedDigit()
                Text("终端").pocketText(PType.label).lineLimit(1)
                TerminalPulse()
            }.foregroundStyle(PColor.ink)
                .padding(.leading, 11).padding(.trailing, 13).frame(minHeight: 36)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .pocketGlass(in: Capsule(), interactive: true, dense: true)
        .accessibilityIdentifier("terminals-capsule")
        .accessibilityLabel("\(count) 个终端在运行")
    }
}

/// The small light that says a process is alive: it breathes, and holds still when motion is off.
struct TerminalPulse: View {
    var alive = true
    private var motion = PocketMotionPolicy()
    @State private var breathing = false
    init(alive: Bool = true) { self.alive = alive }
    var body: some View {
        let breathingNow = alive && motion.allowed && breathing
        Circle().fill(alive ? PColor.positive : PColor.inkFaint)
            .frame(width: 7, height: 7)
            .opacity(breathingNow ? 1 : (alive && motion.allowed ? 0.35 : 1))
            .scaleEffect(breathingNow ? 1 : (alive && motion.allowed ? 0.8 : 1))
            .onAppear { if alive && motion.allowed { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { breathing = true } } }
            .accessibilityHidden(true)
    }
}

struct TerminalsSheet: View {
    @EnvironmentObject private var model: PocketModel
    private var chat: ThreadKey? { model.selected?.key }
    private var terminals: [RunningTerminal] {
        ConversationTerminals.shown(model.terminals, model.timeline, chat, model.terminals.readAt)
    }
    private var checked: Bool { model.terminals.chat == chat && model.terminals.supported == true }
    private var canStop: Bool {
        checked && model.online && model.supports(ConversationTerminals.stop) && model.selected?.conflict == false && !model.unresolved
    }
    private var subtitle: String? {
        if terminals.isEmpty { return nil }
        return checked ? "\(terminals.count) 个 · 留在电脑上继续运行" : "按对话记录 · 可能已经结束"
    }
    var body: some View {
        Group {
            if terminals.isEmpty { TerminalsEmptyView() }
            else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(terminals, id: \.processId) { terminal in
                            TerminalCard(terminal: terminal,
                                         command: ConversationTerminals.display(model.timeline, terminal),
                                         tail: ConversationTerminals.tail(model.timeline, terminal),
                                         stopping: model.terminals.stopping.contains(terminal.processId),
                                         canStop: canStop && terminal.listed,
                                         onStop: { model.stopTerminal(terminal.processId) })
                        }
                    }.padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 20)
                }.accessibilityIdentifier("terminals-list")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .pocketNavigation(title: "运行中的终端", subtitle: subtitle)
        .onAppear { model.watchTerminals(true) }
        .onDisappear { model.watchTerminals(false) }
    }
}

private struct TerminalsEmptyView: View {
    var body: some View {
        VStack(spacing: 10) {
            PocketGlyph(icon: "Terminal", size: 24).foregroundStyle(PColor.inkMuted)
                .frame(width: 52, height: 52).background(PColor.sunken, in: Circle())
            Text("没有在运行的终端").pocketText(PType.titleSmall)
            Text("Codex 留在后台的命令，比如开发服务器和监听任务，会出现在这里。")
                .pocketText(PType.bodySmall).foregroundStyle(PColor.inkMuted).multilineTextAlignment(.center)
        }.padding(.horizontal, 28).padding(.vertical, 28).frame(maxWidth: .infinity)
            .accessibilityIdentifier("terminals-empty")
    }
}

private struct TerminalCard: View {
    let terminal: RunningTerminal
    let command: String
    let tail: String
    let stopping: Bool
    let canStop: Bool
    let onStop: () -> Void
    @State private var confirming = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                PocketGlyph(icon: "Terminal", size: 16, working: !stopping)
                    .frame(width: 28, height: 28).background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.chip))
                    .foregroundStyle(PColor.ink)
                VStack(alignment: .leading, spacing: 3) {
                    Text(command.isEmpty ? "命令" : command).font(PFont.mono).foregroundStyle(PColor.ink).lineLimit(2)
                    HStack(spacing: 6) {
                        TerminalPulse(alive: terminal.listed && !stopping)
                        Text(stopping ? "正在停止" : terminal.listed ? "运行中" : "可能仍在运行")
                            .pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted)
                        let place = terminalPlace(terminal.cwd)
                        if !place.isEmpty {
                            Text("· \(place)").pocketText(PType.labelSmall).foregroundStyle(PColor.inkFaint).lineLimit(1)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            // Codex reports these only for some processes, and not at once: they open when the first figure comes.
            if terminal.cpuPercent != nil || terminal.rssKb != nil {
                HStack(spacing: 8) {
                    if let cpu = terminal.cpuPercent { TerminalMeter(label: "CPU", text: String(format: "%.0f%%", cpu)) }
                    if let kb = terminal.rssKb { TerminalMeter(label: "内存", text: ConversationTerminals.memory(kb)) }
                }
            }
            TerminalOutput(tail: tail)
            HStack {
                Spacer()
                if stopping {
                    ProgressView().controlSize(.small).frame(minHeight: 44).padding(.trailing, 14)
                } else if canStop {
                    Button {
                        if confirming { confirming = false; onStop() } else { confirming = true }
                    } label: {
                        Text(confirming ? "再点一次停止" : "停止").pocketText(PType.label).foregroundStyle(PColor.danger)
                            .padding(.horizontal, 8).frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("terminal-stop-\(terminal.processId)")
                        // The offer to confirm is withdrawn by itself: a second tap long afterwards should not stop anything.
                        .task(id: confirming) {
                            guard confirming else { return }
                            try? await Task.sleep(for: .seconds(4))
                            if !Task.isCancelled { confirming = false }
                        }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pocketPanel()
        .accessibilityIdentifier("terminal-\(terminal.processId)")
    }
}

private struct TerminalMeter: View {
    let label: String
    let text: String
    var body: some View {
        HStack(spacing: 5) {
            Text(label).pocketText(PType.labelSmall).foregroundStyle(PColor.inkMuted)
            Text(text).pocketText(PType.labelSmall).monospacedDigit().foregroundStyle(PColor.ink)
        }.padding(.horizontal, 9).padding(.vertical, 5)
            .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.chip))
    }
}

/// The end of the terminal's output, kept at its last line while the reader has not scrolled away from it.
private struct TerminalOutput: View {
    let tail: String
    var body: some View {
        Group {
            if tail.isEmpty {
                Text("还没有输出").pocketText(PType.labelSmall).foregroundStyle(PColor.inkFaint)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(tail).font(PFont.mono).foregroundStyle(PColor.inkMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12).padding(.vertical, 10)
                            .id("terminal-output-end")
                    }
                    .frame(maxHeight: 168)
                    .onAppear { proxy.scrollTo("terminal-output-end", anchor: .bottom) }
                    .onChange(of: tail) { _, _ in proxy.scrollTo("terminal-output-end", anchor: .bottom) }
                }
            }
        }
        .frame(minHeight: 44, alignment: .topLeading)
        .background(PColor.sunken, in: RoundedRectangle(cornerRadius: PRadii.control))
        .clipShape(RoundedRectangle(cornerRadius: PRadii.control))
        .accessibilityIdentifier("terminal-output")
    }
}
