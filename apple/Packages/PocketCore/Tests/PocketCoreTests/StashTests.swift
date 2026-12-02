import XCTest
@testable import PocketCore

final class StashTests: XCTestCase {
    func testNoteLinksResolveTitlesAndIDsWithoutConfusingDraftMarkersOrTags() {
        let notes = [
            StashNote(id: 1, body: "Me"), StashNote(id: 2, body: "Garden"),
            StashNote(id: 3, body: "周末去看展"), StashNote(id: 4, body: "Hidden")
        ]
        let text = "🌱 [[ garden ]] #3 [[周末去看展]] #2 #1 [[Me]] [Stash #4] ##4 &#4 a#4 #4ever #标签 #999"
        XCTAssertEqual(StashText.linkedNotes(in: text, notes: notes, excluding: 1).map(\.id), [2, 3])
    }
    func testNoteCompletionReplacesOnlyTheQueryAtTheUTF16Caret() throws {
        let text = "🎨 [[花 后文"
        let caret = NSRange(location: "🎨 [[花".utf16.count, length: 0)
        let query = try XCTUnwrap(StashText.linkQuery(in: text, selection: caret))
        XCTAssertEqual(query.text, "花")
        let result = try XCTUnwrap(query.completing(with: StashNote(id: 2, body: "花园"), in: text))
        XCTAssertEqual(result.text, "🎨 [[花园]] 后文")
        XCTAssertEqual(result.caret, "🎨 [[花园]] ".utf16.count)
        XCTAssertNil(query.completing(with: StashNote(id: 2, body: "花园"), in: "new text"))
        for finished in ["[[花]]", "[[花\n", "[[" + String(repeating: "花", count: 41)] {
            XCTAssertNil(StashText.linkQuery(in: finished, selection: NSRange(location: finished.utf16.count, length: 0)))
        }
        XCTAssertNil(StashText.linkQuery(in: text, selection: NSRange(location: caret.location, length: 1)))
    }
    func testCardPreviewHidesAttachmentPathsButKeepsAdjacentWordsAndOrdinaryLinks() {
        let body = "A thought ![photo](12/p.png) remains\n[voice](12/voice.m4a)\nRead [the guide](https://example.com)"
        XCTAssertEqual(StashText.preview(body), "A thought  remains\nRead [the guide](https://example.com)")
        XCTAssertEqual(StashText.title(body), "A thought  remains")
        XCTAssertEqual(StashText.preview("![photo](12/p.png)\n[file](12/file.pdf)"), "")
    }
    func testCardExcerptOmitsTitleAndStandaloneTagsWhileKeepingProse() {
        XCTAssertEqual(StashText.cardExcerpt("# Heading\nBring the #garden list\n#work #ideas"), "Bring the #garden list")
        XCTAssertEqual(StashText.cardExcerpt("Just a thought"), "")
        let long = String(repeating: "a", count: 81)
        XCTAssertEqual(StashText.cardExcerpt(long + "\nNext"), "a\nNext")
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
