import AppKit
import XCTest
@testable import potato

final class ResultCardTests: XCTestCase {
    func testComparisonKeepsValuesAndDetailsInConversation() throws {
        let card = try XCTUnwrap(ResultCard(arguments: """
        {"layout":"comparison","title":"Routes","subtitle":"Friday","items":[
         {"label":"Direct","value":"€120","detail":"3 hours","url":"https://www.example.org/fare"},
         {"label":"One stop","value":"€99","url":"file:///tmp/test"}]}
        """))
        XCTAssertEqual(card.summary, "Routes\nFriday\nDirect · €120 · 3 hours\nOne stop · €99")
        XCTAssertEqual(card.items.first?.display(literal: false).links.first?.sourceDomain, "example.org")
        XCTAssertTrue(card.items[1].display(literal: false).links.isEmpty)
    }

    func testNoProgressOrMalformedCards() {
        for payload in [
            #"{"layout":"progress","title":"Working","items":[{"label":"Search"}]}"#,
            #"{"layout":"list","title":"List","items":[]}"#,
            #"{"layout":"answer","title":"Answer","items":[{"label":"  "}]}"#,
            #"{"layout":"code","title":"Command"}"#
        ] {
            XCTAssertNil(ResultCard(arguments: payload))
        }
        XCTAssertNil(ResultCard(markdown: "I opened a tab."))
        XCTAssertNil(ResultCard(markdown: "One sentence\n- Just one thing"))
    }

    func testMarkdownHeadlinesAndNumberedInstructions() throws {
        let card = try XCTUnwrap(ResultCard(markdown: """
        ## Today’s headlines

        - **First story** ([example.org](https://www.example.org/path))
        - Another story
        """))
        XCTAssertEqual(card.layout, .list)
        XCTAssertEqual(card.title, "Today’s headlines")
        let first = card.items[0].display(literal: false)
        XCTAssertEqual(first.label, "First story")
        XCTAssertEqual(first.links.first?.absoluteString, "https://www.example.org/path")
        XCTAssertEqual(card.items.last?.display(literal: false).label, "Another story")
        let steps = try XCTUnwrap(ResultCard(markdown: "1. Open Settings\n2. Choose Wi-Fi"))
        XCTAssertEqual(steps.layout, .steps)
        XCTAssertEqual(steps.items.map(\.label), ["Open Settings", "Choose Wi-Fi"])
    }

    func testCodeKeepsIndentation() throws {
        let card = try XCTUnwrap(ResultCard(markdown: "~~~swift\nif ready {\n    run()\n}\n~~~"))
        XCTAssertEqual(card.layout, .code)
        XCTAssertEqual(card.items.first?.label, "if ready {\n    run()\n}")
    }

    func testListKeepsTrailingNoteAndSourceOnSeparateLine() throws {
        let card = try XCTUnwrap(ResultCard(markdown: """
        ## Headlines
        - First story
        ([example.org](https://www.example.org/path))
        - Another story

        Also on screen
        """))
        XCTAssertEqual(card.items.count, 3)
        XCTAssertEqual(card.items.first?.display(literal: false).links.count, 1)
        XCTAssertEqual(card.items.last?.label, "Also on screen")
    }

    func testCodeDoesNotTurnMarkdownIntoLinks() throws {
        let item = ResultCard.Item(label: "  [Example](https://example.com)")
        XCTAssertEqual(item.display(literal: true).label, item.label)
        XCTAssertTrue(item.display(literal: true).links.isEmpty)
    }

    @MainActor
    func testNotchHeightAndScrolling() throws {
        let items = (1...9).map { "- Story \($0) ([example.org](https://example.org/\($0)))" }
        let card = try XCTUnwrap(ResultCard(markdown: items.joined(separator: "\n")))
        let question = Question(text: card.summary, image: nil, options: [], result: card)
        let presenter = QuestionCard()
        let short = presenter.makeBody(question, width: 332, expanded: false)
        let long = presenter.makeBody(question, width: 332, expanded: true)
        XCTAssertEqual(short.frame.width, 332, accuracy: 1)
        XCTAssertGreaterThan(short.frame.height, 160)
        XCTAssertLessThan(short.frame.height, 320)
        XCTAssertGreaterThan(long.frame.height, short.frame.height)
        let scroll = try XCTUnwrap(QuestionCard.constrained(long, height: 320) as? NSScrollView)
        XCTAssertEqual(scroll.frame.height, 320)
        XCTAssertTrue(scroll.documentView === long)
        XCTAssertTrue(QuestionCard.constrained(short, height: 320) === short)
    }
}
