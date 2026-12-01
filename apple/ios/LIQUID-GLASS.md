# Native Liquid Glass

The iPhone app uses the system's navigation layer: four SwiftUI `Tab` destinations in `TabView`, native navigation toolbars, menus and sheets. On iOS 26 the SDK supplies Liquid Glass to these components. Chat hides the main tab bar while reading a conversation, and restores it on return to the session list.

`PocketGlass.swift` applies the native `glassEffect` to the conversation/assistant composer, Stash quick-capture bar and return-to-latest control. The input bars float with a margin around their rounded surface. The effect is not added to message bubbles, Markdown or note cards. Pocket's text, icons and adaptive colors remain the content layer.

The app still supports iOS 18. Native navigation follows that system's style; custom floating bars fall back to regular material. Reduced transparency or increased contrast uses an opaque Pocket surface and visible border for custom controls. Native controls retain the system's accessibility adaptations.

The December 1 follow-up selects broader Apple-native controls for iPhone while retaining the existing Mac implementation. `PocketButtonStyle` now delegates to SwiftUI `glass`/`glassProminent`, with native bordered styles on older systems. Settings, Assistant settings, schedule editing, default folder, pairing/SSH setup, new conversation and model controls use native `Form`/`Section`. Models use a navigation Picker, efforts and permission choices use inline Pickers; note references, child tasks and project directories use native Lists. The conversation directory uses native `List` and a project `Picker`; note cards and content groupings use `GroupBox`. Action rows and menus use SF Symbols. Native pickers, toggles, date controls, alerts, sheets and UIKit editors keep their system behavior. Brand marks and specialized conversation/note content remain app-specific.

## Build and acceptance

- [x] Select the installed Xcode 26.2 SDK in the iPhone job; keep minimum deployment target 18.0.
- [x] Select iOS 26.2 explicitly rather than taking the first listed simulator.
- [x] Use native tabs/toolbars and limited custom glass surfaces.
- [x] Replace drawn action buttons/settings groups with system button styles, Form, Section and GroupBox.
- [ ] Run the complete app/UI suite on iOS 26.2 and inspect retained light/dark/keyboard screenshots.
- [ ] Run the same binary's app tests and native-navigation smoke cases on iOS 18.5.

The CI script `scripts/apple/test-ios.sh` produces separate `apple-tests.xcresult` and `apple-tests-compat.xcresult` bundles. `NativeChromeUITests` checks tab destinations and captures the floating controls with the keyboard present. This is a simulator rendering checkpoint; device accessibility and signed distribution remain separate acceptance work.

The large-text fixture sets Dynamic Type to accessibility size 2 and exercises Pocket's opaque custom surfaces and disabled custom motion. SwiftUI's system reduce-motion, reduce-transparency and contrast values are read-only; the fixture does not alter native controls' system accessibility settings. Those system adaptations still require device acceptance.

## Primary references checked December 1, 2026

- Apple: https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass
- Apple: https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views
- Apple: https://developer.apple.com/documentation/swiftui/view/glasseffect(_:in:)
- GitHub runner inventory: https://github.com/actions/runner-images/blob/main/images/macos/macos-15-Readme.md

The runner inventory lists Xcode 26.2 with the iOS 26.2 SDK/runtime and the iOS 18.5 compatibility runtime. Native glass APIs are guarded at iOS 26.0 availability; no compatibility-design opt-out key is set.
