import SwiftUI

extension View {
    @ViewBuilder func pocketAccessibilityFixture() -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing"),
           ProcessInfo.processInfo.arguments.contains("--large-text-reduced-effects") {
            self.dynamicTypeSize(.accessibility2)
                .environment(\.accessibilityReduceTransparency, true)
                .environment(\.accessibilityReduceMotion, true)
                .environment(\.colorSchemeContrast, .increased)
        } else { self }
        #else
        self
        #endif
    }
}
