# Pocket appearance on iPhone

The iPhone app follows the Android app's visual design. Colors, MiSans font files, type scale, icons, rounded controls, page headers and the three-part home dock come from Pocket. SwiftUI and UIKit supply native navigation state, text input, keyboard handling, accessibility, scrolling and system integrations.

`PocketNavigation.swift` draws the page headers and the home dock (会话, 灵感, 管理, with a separate assistant button). NavigationStack owns pushed destinations. The assistant opens as its own full-screen destination. The chat hides the home dock while reading a conversation.

`PocketTypography.swift`, `PocketControls.swift` and `PocketKit.swift` define the shared appearance. MiSans regular, medium, semibold and bold are the same files bundled by Android, with their license. Native TextField, SecureField, Toggle and Button retain their behavior with Pocket drawing. Settings groups use `PSection`. UIKit reference and note editors retain selection, marked text and keyboard input with Pocket text metrics.

`PocketGlass.swift` uses UIKit backdrop diffusion under Pocket's own tint, contour and highlights. UIKit's blur intensity approximates Android's blur; it does not expose the same lens refraction. Reduced transparency, increased contrast and Pocket's reduced-effects fixture use an opaque Pocket surface. Custom motion respects reduced motion and low power.

System-owned interfaces such as document import, photo access, sharing and keyboard controls retain their platform behavior. The app's own page layout and controls keep Pocket's appearance on both iOS 26 and iOS 18.

## Verification

`apple/ios/Tests/test_kit_android_parity.py` checks shared tokens and font resources against the Android source. `PocketKitTests` checks registered fonts, Dynamic Type scaling, icon assets and control dimensions in the app. These checks do not replace render inspection.

`scripts/apple/test-ios.sh` builds and tests with Xcode 26.2, then runs the same simulator products on iOS 18.5. `NativeChromeUITests` exercises the home destinations, model selection, note references, keyboard input and large text with reduced custom effects, retaining screenshots for review. The December 3 style revision still needs candidate-specific simulator results and screenshot inspection; earlier Liquid Glass results cover earlier source only.

The large-text fixture uses accessibility size 2. Device VoiceOver, system accessibility settings, swipe-back and real keyboard/IME behavior also need acceptance on an iPhone.
