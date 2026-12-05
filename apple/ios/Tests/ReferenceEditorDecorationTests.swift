import SwiftUI
import UIKit
import XCTest
import PocketCore
@testable import CodexPocket

@MainActor final class ReferenceEditorDecorationTests: XCTestCase {
    func testRepeatedDecorationDoesNotProcessTextStorageOrMoveSelection() throws {
        let text = "Read file.swift and [Stash #12]"
        let reference = try span("file.swift", in: text)
        let editor = ReferenceEditor(text: .constant(text), references: [reference])
        let coordinator = editor.makeCoordinator(), view = textView(text)
        let processing = StorageProcessing(); view.textStorage.delegate = processing
        view.selectedRange = NSRange(location: 3, length: 2)

        coordinator.decorate(view)
        XCTAssertGreaterThan(processing.attributeChanges, 0)
        XCTAssertNotNil(view.textStorage.attribute(.backgroundColor, at: reference.start, effectiveRange: nil))
        let stash = (text as NSString).range(of: "[Stash #12]")
        XCTAssertNotNil(view.textStorage.attribute(.backgroundColor, at: stash.location, effectiveRange: nil))
        processing.reset()
        coordinator.decorate(view)
        coordinator.decorate(view)
        XCTAssertEqual(processing.calls, 0, "An unchanged SwiftUI update must not invalidate TextKit layout")
        XCTAssertEqual(view.selectedRange, NSRange(location: 3, length: 2))
    }

    func testCharacterEditRefreshesAndThenBecomesIdle() throws {
        var text = "hello"
        let editor = ReferenceEditor(text: Binding(get: { text }, set: { text = $0 }))
        let coordinator = editor.makeCoordinator(), view = textView(text)
        let processing = StorageProcessing(); view.textStorage.delegate = processing
        coordinator.decorate(view)

        let insertion = NSRange(location: 5, length: 0)
        XCTAssertTrue(coordinator.textView(view, shouldChangeTextIn: insertion, replacementText: " [Stash #12]"))
        view.textStorage.replaceCharacters(in: insertion, with: " [Stash #12]")
        processing.reset()
        coordinator.textViewDidChange(view)
        XCTAssertEqual(text, "hello [Stash #12]")
        XCTAssertGreaterThan(processing.attributeChanges, 0)
        XCTAssertNotNil(view.textStorage.attribute(.backgroundColor, at: 6, effectiveRange: nil))
        processing.reset(); coordinator.decorate(view)
        XCTAssertEqual(processing.calls, 0)
    }

    func testSameCharactersAfterReplacementStillRestoreReferenceAttributes() throws {
        let text = "file.swift", reference = try span(text, in: text)
        let coordinator = ReferenceEditor(text: .constant(text), references: [reference]).makeCoordinator()
        let view = textView(text), processing = StorageProcessing()
        view.textStorage.delegate = processing
        coordinator.decorate(view)
        // A paste/undo may preserve the string but replace the attributed buffer.
        view.textStorage.setAttributedString(NSAttributedString(string: text, attributes: [.foregroundColor: UIColor.red]))
        processing.reset(); coordinator.textViewDidChange(view)
        XCTAssertGreaterThan(processing.attributeChanges, 0)
        XCTAssertNotNil(view.textStorage.attribute(.backgroundColor, at: 0, effectiveRange: nil))
        XCTAssertNotNil(view.textStorage.attribute(.paragraphStyle, at: 0, effectiveRange: nil))
        processing.reset(); coordinator.decorate(view)
        XCTAssertEqual(processing.calls, 0)
    }

    func testAddingAndRemovingReferenceWithSameTextRefreshesDecoration() throws {
        let text = "file.swift", reference = try span(text, in: text)
        let coordinator = ReferenceEditor(text: .constant(text)).makeCoordinator()
        let view = textView(text), processing = StorageProcessing()
        view.textStorage.delegate = processing; coordinator.decorate(view)
        XCTAssertNil(view.textStorage.attribute(.backgroundColor, at: 0, effectiveRange: nil))

        coordinator.parent.references = [reference]
        processing.reset(); coordinator.decorate(view)
        XCTAssertGreaterThan(processing.attributeChanges, 0)
        XCTAssertNotNil(view.textStorage.attribute(.backgroundColor, at: 0, effectiveRange: nil))
        processing.reset(); coordinator.decorate(view)
        XCTAssertEqual(processing.calls, 0)

        coordinator.parent.references = []
        coordinator.decorate(view)
        XCTAssertGreaterThan(processing.attributeChanges, 0)
        XCTAssertNil(view.textStorage.attribute(.backgroundColor, at: 0, effectiveRange: nil))
        processing.reset(); coordinator.decorate(view)
        XCTAssertEqual(processing.calls, 0)
    }

    func testThemeAndDynamicTypeChangesRefreshOnceWithActualTraits() throws {
        let text = "Body [Stash #12]"
        let coordinator = ReferenceEditor(text: .constant(text)).makeCoordinator()
        let view = textView(text), processing = StorageProcessing()
        view.textStorage.delegate = processing; coordinator.decorate(view)
        let light = try XCTUnwrap(view.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            .resolvedColor(with: view.traitCollection)
        let initialFont = try XCTUnwrap(view.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)

        view.traitOverrides.userInterfaceStyle = .dark
        // UIKit batches trait overrides. Flush that update before asking the
        // decorator to consume the view's effective environment.
        view.updateTraitsIfNeeded()
        XCTAssertEqual(view.traitCollection.userInterfaceStyle, .dark)
        processing.reset(); coordinator.decorate(view)
        XCTAssertGreaterThan(processing.attributeChanges, 0)
        let dark = try XCTUnwrap(view.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            .resolvedColor(with: view.traitCollection)
        XCTAssertFalse(light.isEqual(dark))
        processing.reset(); coordinator.decorate(view)
        XCTAssertEqual(processing.calls, 0)

        view.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        view.updateTraitsIfNeeded()
        XCTAssertEqual(view.traitCollection.preferredContentSizeCategory, .accessibilityExtraExtraExtraLarge)
        processing.reset(); coordinator.decorate(view)
        XCTAssertGreaterThan(processing.attributeChanges, 0)
        let largeFont = try XCTUnwrap(view.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertGreaterThan(largeFont.pointSize, initialFont.pointSize)
        processing.reset(); coordinator.decorate(view)
        XCTAssertEqual(processing.calls, 0)
    }

    func testCanonicallyEqualTextStillRefreshesDifferentUTF16Ranges() {
        let coordinator = ReferenceEditor(text: .constant("\u{00E9}")).makeCoordinator()
        let view = textView("\u{00E9}"), processing = StorageProcessing()
        view.textStorage.delegate = processing; coordinator.decorate(view)
        view.text = "e\u{0301}"
        processing.reset(); coordinator.decorate(view)
        XCTAssertGreaterThan(processing.attributeChanges, 0)
        XCTAssertEqual(view.textStorage.length, 2)
        XCTAssertNotNil(view.textStorage.attribute(.font, at: 1, effectiveRange: nil))
        processing.reset(); coordinator.decorate(view)
        XCTAssertEqual(processing.calls, 0)
    }

    func testCoordinatorDoesNotReuseDecorationForAnotherTextStorage() {
        let coordinator = ReferenceEditor(text: .constant("body")).makeCoordinator()
        let first = textView("body"), second = textView("body"), processing = StorageProcessing()
        coordinator.decorate(first)
        second.textStorage.delegate = processing
        coordinator.decorate(second)
        XCTAssertGreaterThan(processing.attributeChanges, 0)
        processing.reset(); coordinator.decorate(second)
        XCTAssertEqual(processing.calls, 0)
    }

    private func textView(_ text: String) -> UITextView {
        let view = UITextView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
        view.traitOverrides.userInterfaceStyle = .light
        view.traitOverrides.preferredContentSizeCategory = .large
        view.updateTraitsIfNeeded()
        view.text = text
        return view
    }
    private func span(_ label: String, in text: String) throws -> ReferenceSpan {
        let reference = try XCTUnwrap(CatalogReference(["type": "file", "name": .string(label), "path": .string("/project/" + label), "displayName": .string(label)]))
        let range = (text as NSString).range(of: label)
        let scope = ReferenceScope(key: ThreadKey(computer: "c", store: "s", thread: "t"), runtime: "r", cwd: "/project")
        return ReferenceSpan(start: range.location, end: range.location + range.length, reference: reference, scope: scope)
    }
}

private final class StorageProcessing: NSObject, NSTextStorageDelegate {
    private(set) var calls = 0
    private(set) var attributeChanges = 0
    func reset() { calls = 0; attributeChanges = 0 }
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions, range editedRange: NSRange, changeInLength delta: Int) {
        calls += 1
        if editedMask.contains(.editedAttributes) { attributeChanges += 1 }
    }
}
