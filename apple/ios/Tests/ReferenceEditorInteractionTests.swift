import SwiftUI
import UIKit
import XCTest
@testable import CodexPocket

@MainActor final class ReferenceEditorInteractionTests: XCTestCase {
    func testProgrammaticDraftRestoreAndClearRefreshThePlaceholder() throws {
        var draft = ""
        let container = ReferenceEditorView(frame: CGRect(x: 0, y: 0, width: 320, height: 90))
        let view = container.textView
        let hint = try XCTUnwrap(view.subviews.compactMap { $0 as? UILabel }.first)
        let coordinator = ReferenceEditor(text: Binding(get: { draft }, set: { draft = $0 })).makeCoordinator()
        XCTAssertFalse(hint.isHidden)
        draft = "Keep this task follow-up"
        coordinator.syncText(view)
        XCTAssertEqual(view.text, draft)
        XCTAssertTrue(hint.isHidden, "Restoring a draft without typing must hide its hint")
        draft = ""
        coordinator.syncText(view)
        XCTAssertTrue(view.text.isEmpty)
        XCTAssertFalse(hint.isHidden, "Clearing a draft without typing must restore its hint")
    }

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

    func testResignRequestReleasesTheActualFirstResponderAndReopensTheSameSelection() async throws {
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
        XCTAssertTrue(changes.isEmpty, "Focus must not publish into SwiftUI during updateUIView")
        await drainFocusReport()
        XCTAssertEqual(changes, [true])

        coordinator.parent.resignFocusRequest = 1
        coordinator.syncInteraction(container)
        XCTAssertFalse(textView.isFirstResponder)
        await drainFocusReport()
        XCTAssertEqual(changes, [true, false])
        coordinator.parent.editable = false; coordinator.parent.exposedToAccessibility = false
        coordinator.syncInteraction(container)
        coordinator.parent.editable = true; coordinator.parent.exposedToAccessibility = true
        coordinator.parent.focusRequest = 2
        coordinator.syncInteraction(container)
        XCTAssertTrue(textView.isFirstResponder)
        await drainFocusReport()
        XCTAssertEqual(changes, [true, false, true])
        XCTAssertEqual(textView.text, "Draft survives history")
        XCTAssertEqual(textView.selectedRange, NSRange(location: 6, length: 8))
        coordinator.syncInteraction(container)
        await drainFocusReport()
        XCTAssertEqual(changes, [true, false, true], "An unchanged render must not replay focus requests")

        coordinator.parent.focusRequest = 3
        coordinator.syncInteraction(container)
        await drainFocusReport()
        XCTAssertEqual(changes, [true, false, true, true], "An already-focused editor must acknowledge a new restore request")
    }

    func testHostedEditorAcknowledgesFocusThenFoldsOnHistoryDrag() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let probe = EditorFocusProbe(), window = UIWindow(windowScene: scene)
        let host = UIHostingController(rootView: EditorFocusHarness(probe: probe))
        window.frame = scene.screen.bounds; window.rootViewController = host
        window.makeKeyAndVisible(); window.layoutIfNeeded()
        defer { window.endEditing(true); window.isHidden = true; previousKeyWindow?.makeKey() }

        let mounted = await eventually { self.editor(in: host.view) != nil }
        XCTAssertTrue(mounted)
        let container = try XCTUnwrap(editor(in: host.view)), textView = container.textView
        XCTAssertTrue(textView.isHidden)
        probe.restoreRequest += 1
        let focused = await eventually { probe.snapshot.focused && !probe.snapshot.restoringFocus && textView.isFirstResponder }
        XCTAssertTrue(focused, "@State must receive the native focus result after updateUIView")
        textView.insertText("Draft survives history")
        let typed = await eventually { probe.draft == "Draft survives history" }
        XCTAssertTrue(typed)
        textView.selectedRange = NSRange(location: 6, length: 8)

        probe.scrolling = true
        let folded = await eventually {
            probe.snapshot.resignRequest == 1 && !textView.isFirstResponder && textView.isHidden && container.accessibilityElementsHidden
        }
        XCTAssertTrue(folded, "The real representable must consume the history release request")
        XCTAssertEqual(textView.text, "Draft survives history")
        XCTAssertEqual(textView.selectedRange, NSRange(location: 6, length: 8))

        probe.scrolling = false; probe.restoreRequest += 1
        let reopened = await eventually { probe.snapshot.focused && !probe.snapshot.restoringFocus && textView.isFirstResponder && !textView.isHidden }
        XCTAssertTrue(reopened)
        XCTAssertTrue(editor(in: host.view) === container)
        XCTAssertEqual(textView.text, "Draft survives history")
        XCTAssertEqual(textView.selectedRange, NSRange(location: 6, length: 8))
    }

    private func drainFocusReport() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        return condition()
    }

    private func editor(in view: UIView) -> ReferenceEditorView? {
        if let editor = view as? ReferenceEditorView { return editor }
        for child in view.subviews { if let editor = editor(in: child) { return editor } }
        return nil
    }
}

@MainActor private final class EditorFocusProbe: ObservableObject {
    @Published var restoreRequest = 0
    @Published var scrolling = false
    var snapshot = ConversationComposerFocus()
    var draft = ""
}

private struct EditorFocusHarness: View {
    @ObservedObject var probe: EditorFocusProbe
    @State private var focus = ConversationComposerFocus()
    @State private var text = ""
    var body: some View {
        let compact = focus.compact(readingHistory: true, menuOpen: false)
        ReferenceEditor(text: Binding(get: { text }, set: { text = $0; probe.draft = $0 }),
                        onFocusChange: { focus.didFocus($0) }, focusRequest: focus.focusRequest, editable: !compact,
                        exposedToAccessibility: !compact, resignFocusRequest: focus.resignRequest)
            .frame(width: 320, height: 120)
            .onChange(of: probe.restoreRequest) { _, _ in focus.restore() }
            .onChange(of: probe.scrolling) { _, _ in reconcile() }
            .onChange(of: focus) { _, _ in probe.snapshot = focus; reconcile() }
    }
    private func reconcile() {
        var next = focus
        next.reconcile(readingHistory: true, transcriptScrolling: probe.scrolling, menuOpen: false)
        if next != focus { focus = next }
    }
}
