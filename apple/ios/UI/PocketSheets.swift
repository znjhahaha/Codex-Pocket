import SwiftUI
import UIKit

final class PocketSheetContext: ObservableObject {
    @Published var depth = 1
    @Published var contentHeight: CGFloat = 0
    @Published var headerHeight: CGFloat = 66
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
    private var height: CGFloat {
        let maximum = (UIScreen.main.bounds.height - 80) * fraction
        return context.contentHeight > 0 ? min(maximum, context.contentHeight + context.headerHeight + 16) : maximum
    }
    var body: some View {
        content.environment(\.pocketSheetContext, context)
            .frame(maxWidth: 360, maxHeight: .infinity)
            .pocketGlass(in: RoundedRectangle(cornerRadius: 28), dense: true)
            .clipShape(RoundedRectangle(cornerRadius: 28))
            .accessibilityElement(children: .contain).accessibilityIdentifier("pocket-sheet-panel")
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .presentationBackground { Color.clear }.presentationCornerRadius(0)
            .presentationDragIndicator(.hidden).presentationDetents([.height(height)])
    }
}

extension View {
    /// Report the scroll content's natural size, so a short Android sheet wraps
    /// its rows and a long one scrolls within the requested maximum height.
    func pocketSheetContent() -> some View { modifier(PocketSheetMeasurement(header: false)) }
    func pocketSheet<Content: View>(isPresented: Binding<Bool>, fraction: CGFloat = 0.55, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping () -> Content) -> some View {
        sheet(isPresented: isPresented, onDismiss: onDismiss) { PocketSheetSurface(fraction: fraction, content: content) }
    }
    func pocketSheet<Item: Identifiable, Content: View>(item: Binding<Item?>, fraction: CGFloat = 0.55, onDismiss: (() -> Void)? = nil, @ViewBuilder content: @escaping (Item) -> Content) -> some View {
        sheet(item: item, onDismiss: onDismiss) { item in PocketSheetSurface(fraction: fraction) { content(item) } }
    }
}

private struct PocketSheetMeasurement: ViewModifier {
    let header: Bool
    @Environment(\.pocketSheetContext) private var context
    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            guard let context, height > 0 else { return }
            if header { if abs(context.headerHeight - height) > 0.5 { context.headerHeight = height } }
            else if abs(context.contentHeight - height) > 0.5 { context.contentHeight = height }
        }
    }
}

struct PocketSheetNavigationBar<Title: View, Trailing: View>: View {
    @ObservedObject var context: PocketSheetContext
    let back: Bool
    @ViewBuilder let title: Title
    @ViewBuilder let trailing: Trailing
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        bar.modifier(PocketSheetMeasurement(header: true))
    }
    @ViewBuilder private var bar: some View {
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
