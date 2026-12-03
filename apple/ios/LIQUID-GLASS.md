# Pocket appearance on iPhone

The iPhone app follows the Android app's visual design. Colors, MiSans font files, type scale, icons, rounded controls, page headers and the three-part home dock come from Pocket. SwiftUI and UIKit supply native navigation state, text input, keyboard handling, accessibility, scrolling and system integrations.

`PocketNavigation.swift` draws the page headers and the home dock (会话, 灵感, 管理, with a separate assistant button). NavigationStack owns pushed destinations. The assistant opens as its own full-screen destination. The chat hides the home dock while reading a conversation.

`PocketTypography.swift`, `PocketControls.swift` and `PocketKit.swift` define the shared appearance. MiSans regular, medium, semibold and bold are the same files bundled by Android, with their license. Native TextField, SecureField, Toggle and Button retain their behavior with Pocket drawing. Settings groups use `PSection`. UIKit reference and note editors retain selection, marked text and keyboard input with Pocket text metrics.

`PocketGlass.swift` uses UIKit backdrop diffusion under Pocket's own tint, contour and highlights. UIKit's blur intensity approximates Android's blur; it does not expose the same lens refraction. Reduced transparency, increased contrast and Pocket's reduced-effects fixture use an opaque Pocket surface. Custom motion respects reduced motion and low power.

System-owned interfaces such as document import, photo access, sharing and keyboard controls retain their platform behavior. The app's own page layout and controls keep Pocket's appearance on both iOS 26 and iOS 18.

## Verification

`apple/ios/Tests/test_kit_android_parity.py` checks shared tokens and font resources against the Android source. `PocketKitTests` checks registered fonts, Dynamic Type scaling, icon assets and control dimensions in the app. These checks do not replace render inspection.

`scripts/apple/test-ios.sh` builds and tests with Xcode 26.2, then runs the same simulator products on iOS 18.5. `NativeChromeUITests` exercises the home destinations, model selection, note references, keyboard input and large text with reduced custom effects, retaining screenshots for review. On December 3, candidate `5950c2b` passed four of five iOS 18 chrome cases; all ten retained PNGs were inspected. Input clears the home dock, the system tab bar is hidden, and model/note selection and large-text tutorial controls work. Candidate `e87d5b4` passed native swipe-back on iOS 26 in `47080707998`; its after-swipe screenshot shows the home page and restored dock. Final run `47082797320` passed all 74 iOS 26 and 54 iOS 18 cases; all 48 and 23 retained screenshots respectively were inspected, including light/dark input, large text, nested navigation, native back and editor/assistant flows.

The large-text fixture uses accessibility size 2. Device VoiceOver, system accessibility settings and real keyboard/IME behavior still need acceptance on an iPhone. Native swipe-back passed both simulator runtimes.
