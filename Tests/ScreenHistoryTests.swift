import XCTest
@testable import potato

final class ScreenHistoryTests: XCTestCase {
    func testSwitchingBackAndForthWarnsThenStopsDespiteMinorChanges() {
        var history = ScreenHistory()
        for turn in 0...6 {
            let first = turn.isMultiple(of: 2)
            var signature = [UInt8](repeating: first ? 30 : 170, count: 1440)
            signature[turn] = 255
            let text = (0..<50).map { "Row \($0) @\(turn),100" }.joined(separator: "\n") + "\nClock \(turn)"
            history.record(title: "", signature: signature, text: text)
            XCTAssertEqual(history.decision, turn < 4 ? .proceed : turn < 6 ? .warn : .stop)
            if turn == 4 { XCTAssertTrue(history.context.contains("1 → 2 → 1 → 2 → 1")) }
        }
    }

    func testChangingCourseAfterWarningClearsCycle() {
        var history = ScreenHistory()
        for title in ["A", "B", "A", "B", "A"] {
            history.record(title: title, signature: [20], text: nil)
        }
        XCTAssertEqual(history.decision, .warn)
        for title in ["Results", "A", "B", "New page"] {
            history.record(title: title, signature: [20], text: nil)
            XCTAssertEqual(history.decision, .proceed)
        }
    }

    func testSameLayoutWithDifferentContentIsProgress() {
        var history = ScreenHistory()
        for page in 0..<18 {
            let text = (0..<12).map { "Page \(page) item \($0)" }.joined(separator: "\n")
            history.record(title: "Results", signature: [100], text: text)
            XCTAssertEqual(history.decision, .proceed)
        }
    }

    func testRepeatedCapturesDoNotCountAsSwitches() {
        var history = ScreenHistory()
        for _ in 0..<15 {
            history.record(title: "Document", signature: [80, 90], text: "Title")
            XCTAssertEqual(history.decision, .proceed)
        }
    }

    func testLongerCycleStopsWithInterveningWaits() {
        var history = ScreenHistory()
        for title in ["A", "B", "C", "A", "A", "B", "C", "A", "B", "C", "A"] {
            history.record(title: title, signature: [100], text: nil)
        }
        XCTAssertEqual(history.decision, .stop)
    }

    func testContextKeepsOnlyTwoEarlierViewsWithoutOldCoordinates() {
        var history = ScreenHistory()
        for title in ["First", "Second", "Third", "Fourth"] {
            history.record(title: title, signature: [0], text: "\(title) data @125,72")
        }
        XCTAssertFalse(history.context.contains("First"))
        XCTAssertTrue(history.context.contains("Second data"))
        XCTAssertTrue(history.context.contains("Third data"))
        XCTAssertTrue(history.context.contains("Fourth"))
        XCTAssertFalse(history.context.contains("@125,72"))
    }
}
