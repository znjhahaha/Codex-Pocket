import SwiftUI

enum PRadii {
    static let chip: CGFloat = 10
    static let control: CGFloat = 16
    static let field: CGFloat = 18
    static let card: CGFloat = 20
    static let panel: CGFloat = 24
    static let sheet: CGFloat = 28
}

enum PSpace {
    static let hair: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 20
    static let xxl: CGFloat = 24
    static let touch: CGFloat = 48
}

enum PocketButtonKind { case primary, secondary, ghost, danger }

/// Button keeps activation, keyboard focus and accessibility; only its drawing changes.
struct PocketButtonStyle: ButtonStyle {
    var primary = false
    private var kind: PocketButtonKind = .secondary
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    private var motion = PocketMotionPolicy()

    init(primary: Bool = false) { self.primary = primary }
    init(kind: PocketButtonKind) { self.kind = kind; primary = kind == .primary }

    func makeBody(configuration: Configuration) -> some View {
        let danger = kind == .danger || configuration.role == .destructive
        let fill = !enabled ? PColor.fillStrong : danger ? PColor.danger : primary ? PColor.solid : kind == .ghost ? Color.clear : PColor.sunken
        let ink = !enabled ? PColor.inkMuted : danger ? PColor.onDanger : primary ? PColor.onSolid : PColor.ink
        configuration.label.pocketText(PType.label)
            .environment(\.pocketIconPressed, configuration.isPressed && enabled)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(minHeight: 50)
            .foregroundStyle(ink)
            .background {
                Capsule().fill(fill)
                    .overlay(Capsule().fill(ink.opacity(configuration.isPressed && enabled ? (contrast == .increased ? 0.16 : 0.08) : 0)))
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed && motion.allowed ? 0.96 : 1)
            .animation(motion.animation(configuration.isPressed ? PocketMotion.press : PocketMotion.release), value: configuration.isPressed)
    }
}

/// Row buttons do not acquire the platform's tint, padding or capsule.
struct PocketRowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    private var motion = PocketMotionPolicy()

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.pocketIconPressed, configuration.isPressed && enabled)
            .foregroundStyle(configuration.role == .destructive ? PColor.danger : enabled ? PColor.ink : PColor.inkMuted)
            .background(RoundedRectangle(cornerRadius: PRadii.control, style: .circular)
                .fill(PColor.ink.opacity(configuration.isPressed && enabled ? (contrast == .increased ? 0.16 : 0.08) : 0)))
            .scaleEffect(configuration.isPressed && motion.allowed ? 0.985 : 1)
            .animation(motion.animation(configuration.isPressed ? PocketMotion.press : PocketMotion.release), value: configuration.isPressed)
    }
}

struct PocketIconButton: View {
    let icon: String
    let label: String
    var solid: Bool = false
    let action: () -> Void
    @State private var taps = 0

    var body: some View {
        Button { taps += 1; action() } label: {
            PocketGlyph(icon: icon, trigger: taps)
                .frame(width: PSpace.touch, height: PSpace.touch)
                .accessibilityHidden(true)
        }
        .buttonStyle(PocketIconButtonStyle(solid: solid))
        .accessibilityLabel(label)
    }
}

private struct PocketIconButtonStyle: ButtonStyle {
    let solid: Bool
    @Environment(\.isEnabled) private var enabled
    private var motion = PocketMotionPolicy()

    init(solid: Bool) { self.solid = solid }

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        let ink = solid ? PColor.onSolid : PColor.ink
        configuration.label
            .foregroundStyle(enabled ? ink : PColor.inkMuted.opacity(0.6))
            .background {
                if solid { Circle().fill(enabled ? PColor.solid : PColor.fillStrong) }
                else { Color.clear.pocketGlass(in: Circle(), interactive: true, clear: true) }
            }
            .overlay(Circle().fill(ink.opacity(configuration.isPressed && enabled ? 0.08 : 0)).allowsHitTesting(false))
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed && motion.allowed ? (solid ? 0.92 : 0.96) : 1)
            .animation(motion.animation(configuration.isPressed ? PocketMotion.press : PocketMotion.release), value: configuration.isPressed)
    }
}

/// Pocket drawing for a native TextField/SecureField. pocketTextField connects
/// this surface and its native editor to one focus binding.
struct PocketTextFieldStyle: TextFieldStyle {
    var bare = false
    var focused: Bool? = nil
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var nativeFocused
    private var motion = PocketMotionPolicy()

    init(bare: Bool = false, focused: Bool? = nil) {
        self.bare = bare
        self.focused = focused
    }

    func _body(configuration: TextField<Self._Label>) -> some View {
        let active = focused ?? nativeFocused
        configuration.textFieldStyle(.plain).pocketText(PType.body)
            .foregroundStyle(enabled ? PColor.ink : PColor.inkMuted)
            .tint(PColor.accent)
            .padding(bare ? 0 : 15)
            .frame(maxWidth: .infinity, minHeight: bare ? 0 : 54, alignment: .leading)
            .background {
                if !bare {
                    RoundedRectangle(cornerRadius: PRadii.field, style: .circular).fill(PColor.sunken)
                        .overlay(RoundedRectangle(cornerRadius: PRadii.field, style: .circular)
                            .strokeBorder(active ? PColor.accent.opacity(0.7) : PColor.line.opacity(0.5), lineWidth: 1))
                        .allowsHitTesting(false)
                }
            }
            .animation(motion.animation(PocketMotion.color), value: active)
    }
}

extension View {
    /// Apply to one native field, after any padding that belongs to its touch area.
    func pocketTextField(bare: Bool = false) -> some View {
        modifier(PocketOwnedTextFieldFocus(bare: bare))
    }

    /// Use the caller's binding here instead of adding a second .focused modifier.
    func pocketTextField(focus: FocusState<Bool>.Binding, bare: Bool = false) -> some View {
        modifier(PocketTextFieldFocus(focus: focus, bare: bare))
    }
}

private struct PocketOwnedTextFieldFocus: ViewModifier {
    let bare: Bool
    @FocusState private var focus: Bool

    init(bare: Bool) { self.bare = bare }

    func body(content: Content) -> some View {
        content.modifier(PocketTextFieldFocus(focus: $focus, bare: bare))
    }
}

private struct PocketTextFieldFocus: ViewModifier {
    let focus: FocusState<Bool>.Binding
    let bare: Bool
    @Environment(\.isEnabled) private var enabled

    init(focus: FocusState<Bool>.Binding, bare: Bool) {
        self.focus = focus
        self.bare = bare
    }

    func body(content: Content) -> some View {
        content
            .textFieldStyle(PocketTextFieldStyle(bare: bare, focused: focus.wrappedValue))
            .focused(focus)
            .background {
                // Only the space outside the native editor handles this tap. Text
                // selection, caret placement and secure entry stay with the field.
                Color.clear.contentShape(Rectangle())
                    .onTapGesture {
                        if enabled && !focus.wrappedValue { focus.wrappedValue = true }
                    }
                    .allowsHitTesting(enabled)
                    .accessibilityHidden(true)
            }
    }
}

struct PocketToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        PocketToggleBody(configuration: configuration)
    }
}

private struct PocketToggleBody: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.isEnabled) private var enabled
    @Environment(\.layoutDirection) private var direction
    @GestureState private var travel: CGFloat? = nil
    private var motion = PocketMotionPolicy()

    init(configuration: ToggleStyleConfiguration) { self.configuration = configuration }

    private var position: CGFloat { travel ?? (configuration.isOn ? 1 : 0) }

    var body: some View {
        HStack(spacing: 12) {
            Button { configuration.isOn.toggle() } label: {
                configuration.label.pocketText(PType.body).frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 48).contentShape(Rectangle())
            }.buttonStyle(PocketSwitchButtonStyle())
            // The track handles one continuous touch, so a drag cannot also activate
            // the label's Button. Vertical movement remains available to the scroll view.
            PocketSwitchTrack(position: position, dragging: travel != nil)
                .simultaneousGesture(DragGesture(minimumDistance: 0)
                    .updating($travel) { value, state, transaction in
                        guard enabled else { return }
                        transaction.animation = nil
                        let delta = abs(value.translation.width) >= abs(value.translation.height)
                            ? value.translation.width * (direction == .rightToLeft ? -1 : 1) : 0
                        state = min(1, max(0, (configuration.isOn ? 1 : 0) + delta / 17))
                    }
                    .onEnded { value in
                        guard enabled else { return }
                        if abs(value.translation.width) < 4 && abs(value.translation.height) < 4 {
                            configuration.isOn.toggle()
                        } else if abs(value.translation.width) > abs(value.translation.height) {
                            let sign: CGFloat = direction == .rightToLeft ? -1 : 1
                            let velocity = value.velocity.width * sign
                            let end = (configuration.isOn ? CGFloat(1) : 0) + value.translation.width * sign / 17
                            configuration.isOn = abs(velocity) > 400 ? velocity > 0 : end > 0.5
                        }
                    })
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .animation(travel == nil ? motion.animation(PocketMotion.state) : nil, value: position)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

private struct PocketSwitchButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(enabled ? PColor.ink : PColor.inkMuted)
    }
}

private struct PocketSwitchTrack: View {
    let position: CGFloat
    let dragging: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.layoutDirection) private var direction
    private var motion = PocketMotionPolicy()

    init(position: CGFloat, dragging: Bool) { self.position = position; self.dragging = dragging }

    var body: some View {
        let at = min(1, max(0, position))
        let extra: CGFloat = dragging && motion.allowed ? 5 : 0
        let offset = -8.5 + extra / 2 + (17 - extra) * at
        ZStack {
            Capsule().fill(PColor.fillStrongest)
                .overlay(Capsule().fill(PColor.solid).opacity(at))
                .frame(width: 44, height: 27).opacity(enabled ? 1 : 0.4)
            Capsule().fill(PColor.surface)
                .overlay(Capsule().fill(PColor.onSolid).opacity(at))
                .frame(width: 21 + extra, height: 21)
                .offset(x: offset * (direction == .rightToLeft ? -1 : 1))
                .opacity(enabled ? 1 : 0.7)
        }
        .frame(width: 52, height: 48).contentShape(Rectangle())
        .animation(motion.animation(dragging ? PocketMotion.press : PocketMotion.release), value: dragging)
        .accessibilityHidden(true)
    }
}
