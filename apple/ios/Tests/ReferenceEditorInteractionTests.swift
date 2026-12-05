import SwiftUI
import UIKit
import XCTest
@testable import CodexPocket

@MainActor final class ReferenceEditorInteractionTests: XCTestCase {
    func testCompactEditorLeavesNativeAccessibilityButRetainsItsTextAndSelection() {
        let container = ReferenceEditorView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
        let textView = container.textView
        let coordinator = ReferenceEditor(text: .constant("Draft survives history"), accessibilityID: "conversation-composer").makeCoordinator()
        coordinator.syncText(textView)
        textView.selectedRange = NSRange(location: 6, length: 8)
        coordinator.syncInteraction(container)
        XCTAssertTrue(textView.isAccessibilityElement)
        XCTAssertTrue((container.accessibilityElements?.first as? UITextView) === textView)

        coordinator.parent.editable = false
        coordinator.parent.exposedToAccessibility = false
        coordinator.syncInteraction(container)
        XCTAssertTrue(container.accessibilityElementsHidden)
        XCTAssertEqual(container.accessibilityElements?.count, 0)
        XCTAssertTrue(textView.isHidden)
        XCTAssertFalse(textView.isAccessibilityElement)
        XCTAssertTrue(textView.accessibilityElementsHidden)
        XCTAssertFalse(textView.isUserInteractionEnabled)
        XCTAssertFalse(textView.isEditable)
        XCTAssertEqual(textView.accessibilityIdentifier, "conversation-composer", "Hiding must not disguise the native editor by removing its identity")

        coordinator.parent.editable = true
        coordinator.parent.exposedToAccessibility = true
        coordinator.syncInteraction(container)
        XCTAssertTrue(container.textView === textView)
        XCTAssertFalse(textView.isHidden)
        XCTAssertFalse(container.accessibilityElementsHidden)
        XCTAssertTrue(textView.isAccessibilityElement)
        XCTAssertTrue(textView.isEditable)
        XCTAssertEqual(textView.text, "Draft survives history")
        XCTAssertEqual(textView.selectedRange, NSRange(location: 6, length: 8))
    }

    func testResignRequestReleasesTheActualFirstResponderAndReopensTheSameSelection() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene), controller = UIViewController()
        window.frame = scene.screen.bounds
        window.rootViewController = controller
        let container = ReferenceEditorView(frame: CGRect(x: 0, y: 100, width: 320, height: 120))
        controller.view.addSubview(container)
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        defer { container.textView.resignFirstResponder(); window.isHidden = true; previousKeyWindow?.makeKey() }

        var changes: [Bool] = []
        let coordinator = ReferenceEditor(text: .constant("Draft survives history"), onFocusChange: { changes.append($0) }).makeCoordinator()
        let textView = container.textView
        textView.delegate = coordinator
        coordinator.syncText(textView)
        textView.selectedRange = NSRange(location: 6, length: 8)
        coordinator.parent.focusRequest = 1
        coordinator.syncInteraction(container)
        XCTAssertTrue(textView.isFirstResponder)
        XCTAssertEqual(changes, [true])

        coordinator.parent.resignFocusRequest = 1
        coordinator.syncInteraction(container)
        XCTAssertFalse(textView.isFirstResponder)
        XCTAssertEqual(changes, [true, false])
        coordinator.parent.editable = false; coordinator.parent.exposedToAccessibility = false
        coordinator.syncInteraction(container)
        coordinator.parent.editable = true; coordinator.parent.exposedToAccessibility = true
        coordinator.parent.focusRequest = 2
        coordinator.syncInteraction(container)
        XCTAssertTrue(textView.isFirstResponder)
        XCTAssertEqual(changes, [true, false, true])
        XCTAssertEqual(textView.text, "Draft survives history")
        XCTAssertEqual(textView.selectedRange, NSRange(location: 6, length: 8))
        coordinator.syncInteraction(container)
        XCTAssertEqual(changes, [true, false, true], "An unchanged render must not replay focus requests")
    }
}
