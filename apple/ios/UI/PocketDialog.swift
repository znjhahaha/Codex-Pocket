import SwiftUI

extension View {
    func pocketDialog<Fields: View>(_ title: String, isPresented: Binding<Bool>, confirm: String, message: String? = nil, dismissLabel: String? = "取消",
        destructive: Bool = false, enabled: Bool = true, onConfirm: @escaping () -> Void, @ViewBuilder fields: @escaping () -> Fields) -> some View {
        modifier(PocketDialogModifier(title: title, isPresented: isPresented, confirm: confirm, message: message,
            dismissLabel: dismissLabel, destructive: destructive, enabled: enabled, onConfirm: onConfirm, fields: fields))
    }
    func pocketDialog(_ title: String, isPresented: Binding<Bool>, confirm: String, message: String? = nil, dismissLabel: String? = "取消",
        destructive: Bool = false, enabled: Bool = true, onConfirm: @escaping () -> Void) -> some View {
        pocketDialog(title, isPresented: isPresented, confirm: confirm, message: message, dismissLabel: dismissLabel, destructive: destructive, enabled: enabled, onConfirm: onConfirm) { EmptyView() }
    }
}

private struct PocketDialogModifier<Fields: View>: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    let confirm: String
    let message: String?
    let dismissLabel: String?
    let destructive: Bool
    let enabled: Bool
    let onConfirm: () -> Void
    @ViewBuilder let fields: () -> Fields
    @State private var mounted = false
    @State private var visible = false
    @State private var contentHeight: CGFloat = 0
    private var motion = PocketMotionPolicy()
    init(title: String, isPresented: Binding<Bool>, confirm: String, message: String?, dismissLabel: String?, destructive: Bool, enabled: Bool,
         onConfirm: @escaping () -> Void, @ViewBuilder fields: @escaping () -> Fields) {
        self.title = title; _isPresented = isPresented; self.confirm = confirm; self.message = message
        self.destructive = destructive; self.enabled = enabled; self.onConfirm = onConfirm; self.fields = fields
        self.dismissLabel = dismissLabel
    }
    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $mounted, onDismiss: { isPresented = false }) {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.opacity(visible ? 0.18 : 0).ignoresSafeArea()
                            .contentShape(Rectangle()).onTapGesture { isPresented = false }
                        VStack(alignment: .leading, spacing: 14) {
                            Text(title).pocketText(PType.titleLarge).accessibilityAddTraits(.isHeader)
                            ScrollView {
                                VStack(alignment: .leading, spacing: 10) {
                                    if let message { Text(message).pocketText(PType.body).foregroundStyle(PColor.muted) }
                                    fields()
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                            }.frame(height: min(max(0, contentHeight), max(48, geometry.size.height - 172)))
                                .scrollDismissesKeyboard(.interactively)
                            HStack(spacing: 12) {
                                Spacer(minLength: 0)
                                if let dismissLabel { Button(dismissLabel) { isPresented = false }.buttonStyle(PocketButtonStyle()) }
                                Button(confirm) { onConfirm(); isPresented = false }
                                    .buttonStyle(PocketButtonStyle(kind: destructive ? .danger : .primary)).disabled(!enabled)
                            }
                        }.padding(20).frame(maxWidth: 360).pocketGlass(in: RoundedRectangle(cornerRadius: 24), dense: true)
                            .scaleEffect(visible ? 1 : 0.92).opacity(visible ? 1 : 0).offset(y: visible ? 0 : 10)
                            .padding(12).accessibilityAddTraits(.isModal)
                    }.frame(width: geometry.size.width, height: geometry.size.height)
                }.presentationBackground(.clear).interactiveDismissDisabled()
                    .onAppear { withAnimation(motion.animation(PocketMotion.morph)) { visible = true } }
        }.onChange(of: isPresented, initial: true) { _, presented in
            if presented {
                var transaction = Transaction(); transaction.disablesAnimations = true
                withTransaction(transaction) { mounted = true }
            } else { withAnimation(motion.animation(PocketMotion.exit)) { visible = false } }
        }.task(id: isPresented) {
            if !isPresented && mounted {
                if motion.allowed { try? await Task.sleep(for: .milliseconds(140)) }
                if !Task.isCancelled && !isPresented {
                    var transaction = Transaction(); transaction.disablesAnimations = true
                    withTransaction(transaction) { mounted = false }
                }
            }
        }
    }
}
