import SwiftUI
import UIKit

private struct PocketBackActionKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}
extension EnvironmentValues {
    var pocketBackAction: (() -> Void)? {
        get { self[PocketBackActionKey.self] }
        set { self[PocketBackActionKey.self] = newValue }
    }
}

/// Native navigation owns the destination and swipe-back; Pocket owns the visible chrome.
struct PocketNavigationBar<Title: View, Trailing: View>: View {
    var back = true
    @ViewBuilder var title: Title
    @ViewBuilder var trailing: Trailing
    var insideSheet = true
    var horizontal: CGFloat = 20
    var top: CGFloat = 8
    var bottom: CGFloat = 4
    @Environment(\.dismiss) private var dismiss
    @Environment(\.pocketBackAction) private var backAction
    @Environment(\.pocketSheetContext) private var sheet

    var body: some View {
        if insideSheet, let sheet {
            PocketSheetNavigationBar(context: sheet, back: back, title: title, trailing: trailing)
        } else {
        HStack(spacing: 8) {
            if back {
                PocketIconButton(icon: "arrow.left", label: "返回") {
                    if let backAction { backAction() } else { dismiss() }
                }.accessibilityIdentifier("pocket-back")
            }
            title.frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .frame(minHeight: 48)
        .padding(.horizontal, horizontal).padding(.top, top).padding(.bottom, bottom)
        }
    }
}

extension View {
    func pocketHeader<Title: View, Trailing: View>(back: Bool = true, horizontal: CGFloat = 20, top: CGFloat = 8, bottom: CGFloat = 4,
        @ViewBuilder title: () -> Title, @ViewBuilder trailing: () -> Trailing) -> some View {
        toolbar(.hidden, for: .navigationBar)
            .pocketTransitions()
            .safeAreaInset(edge: .top, spacing: 0) {
                PocketNavigationBar(back: back, title: title, trailing: trailing, horizontal: horizontal, top: top, bottom: bottom)
            }
    }
    func pocketNavigation<Trailing: View>(title: String, subtitle: String? = nil, back: Bool = true,
        @ViewBuilder trailing: () -> Trailing) -> some View {
        pocketHeader(back: back) {
            PocketNavigationTitle(title: title, subtitle: subtitle)
        } trailing: { trailing() }
    }
    func pocketNavigation(title: String, subtitle: String? = nil, back: Bool = true) -> some View {
        pocketNavigation(title: title, subtitle: subtitle, back: back) { EmptyView() }
    }
}

private struct PocketNavigationTitle: View {
    let title: String
    let subtitle: String?
    @Environment(\.pocketSheetContext) private var sheet
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).pocketText(sheet?.depth == 1 ? PType.title : PType.titleLarge).foregroundStyle(PColor.ink)
                .lineLimit(1).accessibilityAddTraits(.isHeader).accessibilityIdentifier("pocket-navigation-title")
            if let subtitle, !subtitle.isEmpty { Text(subtitle).pocketText(PType.bodySmall).foregroundStyle(PColor.muted).lineLimit(1) }
        }
    }
}

struct PocketHomeDock: View {
    @Binding var selection: Int
    var assistant: () -> Void
    @State private var taps = [0, 0, 0]
    @State private var cheer = 0
    private var motion = PocketMotionPolicy()
    private let tabs: [(Int, String, String, String)] = [
        (0, "会话", "ChatBubbleOutline", "chats"), (1, "灵感", "Lightbulb", "stash"), (3, "管理", "Devices", "devices")
    ]
    init(selection: Binding<Int>, assistant: @escaping () -> Void) { _selection = selection; self.assistant = assistant }
    private var tabIndex: Binding<Int> {
        Binding(get: { tabs.firstIndex { $0.0 == selection } ?? 0 }, set: { index in
            taps[index] += 1
            selection = tabs[index].0
        })
    }
    var body: some View {
        HStack(spacing: 10) {
            PocketSlideRow(selection: tabIndex, count: 3, height: 58, radius: 29, lift: 0.05,
                           tint: PColor.accentSoft, identifiers: tabs.map { "home-tab-" + $0.3 }) { index, selected in
                VStack(spacing: 2) {
                    PocketGlyph(icon: tabs[index].2, size: 21, trigger: taps[index])
                        .scaleEffect(selected && motion.allowed ? 1.04 : 1)
                        .offset(y: selected && motion.allowed ? -1 : 0)
                    Text(tabs[index].1).pocketText(PType.labelSmall)
                }.foregroundStyle(selected ? PColor.onAccentSoft : PColor.muted)
            }.padding(6).pocketGlass(in: Capsule(), dense: true)
            Button { cheer += 1; assistant() } label: {
                PocketAssistantDisc(cheer: cheer)
            }.buttonStyle(PocketAssistantButtonStyle())
                .pocketMorphSource("assistant", radius: 30, picture: false)
                .accessibilityLabel("助理").accessibilityIdentifier("home-assistant")
        }.padding(.horizontal, 18).padding(.vertical, 10)
    }
}

private struct PocketAssistantDisc: View {
    let cheer: Int
    @Environment(\.pocketIconPressed) private var pressed
    var body: some View {
        AssistantFace(lively: true, size: 40, held: pressed, cheer: cheer, tint: PColor.onAccentSoft)
            .frame(width: 46, height: 46)
            .background(RadialGradient(colors: [PColor.accentSoft, PColor.accentSoft.opacity(0.72)], center: .init(x: 0.35, y: 0.3), startRadius: 0, endRadius: 41.4), in: Circle())
            .frame(width: 60, height: 60).background(PColor.sunken, in: Circle())
            .overlay(Circle().strokeBorder(LinearGradient(colors: [PColor.accent.opacity(0.55), PColor.line], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
    }
}
private struct PocketAssistantButtonStyle: ButtonStyle {
    private var motion = PocketMotionPolicy()
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.environment(\.pocketIconPressed, configuration.isPressed)
            .scaleEffect(configuration.isPressed && motion.allowed ? 0.9 : 1)
            .animation(motion.animation(configuration.isPressed ? PocketMotion.press : PocketMotion.release), value: configuration.isPressed)
    }
}
