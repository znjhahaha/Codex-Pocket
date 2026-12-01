import SwiftUI

enum PocketAccessibilityFixture {
    // Exercises Pocket's custom fallbacks without overriding read-only system
    // accessibility values. Native-control accessibility is verified on device.
    static var reducedEffects: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--ui-testing") &&
            ProcessInfo.processInfo.arguments.contains("--large-text-reduced-effects")
        #else
        false
        #endif
    }
}

extension View {
    @ViewBuilder func pocketAccessibilityFixture() -> some View {
        #if DEBUG
        if PocketAccessibilityFixture.reducedEffects {
            self.dynamicTypeSize(.accessibility2)
        } else { self }
        #else
        self
        #endif
    }
}
