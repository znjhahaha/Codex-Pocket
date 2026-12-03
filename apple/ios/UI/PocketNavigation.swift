import SwiftUI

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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.pocketBackAction) private var backAction

    var body: some View {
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
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 4)
    }
}

extension View {
    func pocketHeader<Title: View, Trailing: View>(back: Bool = true,
        @ViewBuilder title: () -> Title, @ViewBuilder trailing: () -> Trailing) -> some View {
        toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                PocketNavigationBar(back: back, title: title, trailing: trailing)
            }
    }
    func pocketNavigation<Trailing: View>(title: String, subtitle: String? = nil, back: Bool = true,
        @ViewBuilder trailing: () -> Trailing) -> some View {
        pocketHeader(back: back) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(PFont.titleLarge).foregroundStyle(PColor.ink)
                    .lineLimit(1).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("pocket-navigation-title")
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(PFont.bodySmall).foregroundStyle(PColor.muted).lineLimit(1)
                }
            }
        } trailing: { trailing() }
    }
    func pocketNavigation(title: String, subtitle: String? = nil, back: Bool = true) -> some View {
        pocketNavigation(title: title, subtitle: subtitle, back: back) { EmptyView() }
    }
}

struct PocketHomeDock: View {
    @Binding var selection: Int
    var assistant: () -> Void
    @Namespace private var pill
    private var motion = PocketMotionPolicy()
    private let tabs: [(Int, String, String, String)] = [
        (0, "会话", "bubble.left", "chats"), (1, "灵感", "lightbulb", "stash"), (3, "管理", "slider.horizontal.3", "devices")
    ]
    init(selection: Binding<Int>, assistant: @escaping () -> Void) {
        _selection = selection
        self.assistant = assistant
    }
    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(tabs, id: \.0) { tab in
                    let selected = selection == tab.0
                    Button {
                        withAnimation(motion.animation(PocketMotion.follow)) { selection = tab.0 }
                    } label: {
                        VStack(spacing: 2) {
                            Image(pocket: tab.2).resizable().scaledToFit().frame(width: 21, height: 21)
                            Text(tab.1).font(PFont.labelSmall)
                        }.foregroundStyle(selected ? PColor.onAccentSoft : PColor.muted)
                            .frame(maxWidth: .infinity).frame(minHeight: 58)
                            .background {
                                if selected { Capsule().fill(PColor.accentSoft).matchedGeometryEffect(id: "selection", in: pill) }
                            }.contentShape(Capsule())
                    }.buttonStyle(.plain)
                        .accessibilityIdentifier("home-tab-" + tab.3)
                        .accessibilityAddTraits(selected ? [.isSelected] : [])
                }
            }.padding(6).pocketGlass(in: Capsule(), dense: true)
            Button(action: assistant) {
                AssistantFace(lively: true).frame(width: 48, height: 48)
                    .frame(width: 60, height: 60).pocketGlass(in: Circle(), interactive: true)
            }.buttonStyle(.plain).accessibilityLabel("助理").accessibilityIdentifier("home-assistant")
        }.padding(.horizontal, 18).padding(.vertical, 10).accessibilityIdentifier("home-navigation")
    }
}
