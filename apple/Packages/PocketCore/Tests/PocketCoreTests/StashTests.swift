import XCTest
@testable import PocketCore

final class StashTests: XCTestCase {
    func testCardPreviewHidesAttachmentPathsButKeepsAdjacentWordsAndOrdinaryLinks() {
        let body = "A thought ![photo](12/p.png) remains\n[voice](12/voice.m4a)\nRead [the guide](https://example.com)"
        XCTAssertEqual(StashText.preview(body), "A thought  remains\nRead [the guide](https://example.com)")
        XCTAssertEqual(StashText.title(body), "A thought  remains")
        XCTAssertEqual(StashText.preview("![photo](12/p.png)\n[file](12/file.pdf)"), "")
    }
    func testTaskIgnoresFencedCodeAndCompletesOnlyTaskNotes() {
        let body = "```\n- [ ] example\n```\n- [ ] real"
        XCTAssertEqual(StashText.tasks(body).map(\.words), ["real"])
        var note = StashNote(id: 1, body: "- [ ] one\n- [x] two")
        note.toggle(line: 0); XCTAssertTrue(note.done)
        note.toggle(line: 1); XCTAssertFalse(note.done)
        var mixed = StashNote(id: 2, body: "Keep this\n- [ ] task")
        mixed.toggle(line: 1); XCTAssertFalse(mixed.done)
    }
    func testHandoffCarriesBodyOnceWithoutReplacingDraftToken() {
        let note = StashNote(id: 12, body: "Ship the client\n- [ ] Check pairing")
        let draft = "Please do [Stash #12] and review [Stash #12]"
        let wire = StashText.wire(draft, notes: [note])
        XCTAssertEqual(wire.components(separatedBy: "灵感 #12：").count, 2)
        XCTAssertTrue(wire.contains("> - [ ] Check pairing"))
        XCTAssertFalse(StashText.displayed(wire).contains("> - [ ]"))
        XCTAssertEqual(StashText.markers(draft), [12])
    }
    func testQuickCaptureAndTagsPreserveAttachments() {
        let body = StashText.quick("[] Buy milk\n![photo](1/p.png)\nCall home #生活", todo: true)
        XCTAssertEqual(StashText.tasks(body).count, 2)
        XCTAssertEqual(StashText.attachments(body).first?.path, "1/p.png")
        XCTAssertEqual(StashText.tags(body), ["生活"])
        XCTAssertTrue(StashText.tags("# Header #12 &#no https://a/#no").isEmpty)
        // Notes are Markdown source, not HTML-decoded text. Match Android's literal boundary rule.
        XCTAssertEqual(StashText.tags("&amp;#no"), ["no"])
    }
}
