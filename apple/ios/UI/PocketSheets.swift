import SwiftUI

final class PocketSheetContext: ObservableObject {
    @Published var depth = 1
}
private struct PocketSheetContextKey: EnvironmentKey { static let defaultValue: PocketSheetContext? = nil }
extension EnvironmentValues {
    var pocketSheetContext: PocketSheetContext? {
        get { self[PocketSheetContextKey.self] }
        set { self[PocketSheetContextKey.self] = newValue }
    }
}

/// Keep native presentation, keyboard avoidance and dismiss semantics, while the
/// panel uses Android PSheet's 360pt maximum width, 8pt inset and 28pt contour.
private struct PocketSheetSurface<Content: View>: View {
    let fraction: CGFloat
    @ViewBuilder let content: Content
    @StateObject private var context = PocketSheetContext()
    var body: some View {
        content.environment(\.pocketSheetContext, context)
            .frame(maxWidth: 360, maxHeight: .infinity)
            .pocketGlass(in: RoundedRectangle(cornerRadius: 28), dense: true)
            .clipShape(RoundedRectangle(cornerRadius: 28)).padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .presentationBackground(.clear).presentationCornerRadius(0)
            .presentationDragIndicator(.hidden).presentationDetents([.fraction(fraction)])
    }
}

extension View {
    func pocketSheet<Content: View>(isPresented: Binding<Bool>, fraction: CGFloat = 0.55, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) { PocketSheetSurface(fraction: fraction, content: content) }
    }
    func pocketSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, fraction: CGFloat = 0.55, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        sheet(item: item, onDismiss: onDismiss) { item in PocketSheetSurface(fraction: fraction) { content(item) } }
    }
}

struct PocketSheetNavigationBar<Title: View, Trailing: View>: View {
    @ObservedObject var context: PocketSheetContext
    let back: Bool
    @ViewBuilder let title: Title
    @ViewBuilder let trailing: Trailing
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if context.depth > 1 {
            HStack(spacing: 8) {
                if back { PocketIconButton(icon: "ArrowBack", label: "返回") { dismiss() }.accessibilityIdentifier("pocket-back") }
                title.frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }.frame(minHeight: 48).padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 4)
        } else {
            VStack(spacing: 0) {
                Capsule().fill(PColor.line).frame(width: 36, height: 4).padding(.top, 8).padding(.bottom, 2)
                HStack(spacing: 8) {
                    title.frame(maxWidth: .infinity, alignment: .leading)
                    trailing
                    Button { dismiss() } label: {
                        PocketGlyph(icon: "Close", size: 15).foregroundStyle(PColor.muted)
                            .frame(width: 30, height: 30).background(PColor.fillStrong, in: Circle()).frame(width: 48, height: 48)
                    }.buttonStyle(PocketRowButtonStyle()).accessibilityLabel("关闭").accessibilityIdentifier("pocket-back")
                }.padding(.leading, 20).padding(.trailing, 6).padding(.bottom, 4)
            }
        }
    }
}
