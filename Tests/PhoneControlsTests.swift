import XCTest
@testable import potato

@MainActor
final class PhoneControlsTests: XCTestCase {
    private let live = PhoneControls()
    private let stream = AsyncStream<PhoneUIEvent>.makeStream()

    private func map(_ items: [(Int32, String)], app: String = "test", focused: Bool = false,
                     truncated: Bool = false) -> PhoneMap {
        let controls = items.map { id, label in
            PhoneMap.Control(id: id, label: label, role: id == 1 ? "field" : "Button",
                             state: "", focused: focused && id == 1, x: 10, y: 20)
        }
        return PhoneMap(app: app, controls: controls, lines: [], truncated: truncated)
    }

    private func begin(_ first: PhoneMap) {
        live.start { [stream] in stream.stream }
        stream.continuation.yield(.snapshot(first))
    }

    func testSequenceValidation() async {
        let valid: [[String: Any]] = [["control": 0], ["type": "Match"], ["wait_for": "Matching item"], ["press": "Matching item"]]
        XCTAssertEqual(PhoneStep.parse(valid), [.press(0), .type("Match"), .waitFor("Matching item"), .pressLabel("Matching item")])
        XCTAssertNil(PhoneStep.parse([["control": true]]))
        XCTAssertNil(PhoneStep.parse([["control": 0.1]]))
        XCTAssertNil(PhoneStep.parse([["control": 0], ["control": 1]]))
        XCTAssertNil(PhoneStep.parse([["press": "Unknown"]]))
        XCTAssertNil(PhoneStep.parse([["control": 0], ["type": "send\n"]]))
        XCTAssertNil(PhoneStep.parse(valid + valid))
        XCTAssertNil(PhoneStep.parse([["control": 0, "type": "skip"]]))
    }

    func testFirstObservationWaitsForStartupAndStopClearsSession() async throws {
        let seen = map([(1, "Search")])
        live.start { [stream] in
            await Task.yield()
            stream.continuation.yield(.snapshot(seen))
            return stream.stream
        }
        try await live.waitForObservation()
        XCTAssertEqual(live.current?.controls.first?.id, 1)
        live.stop()
        XCTAssertFalse(live.isListening)
        XCTAssertNil(live.current)
        XCTAssertNil(live.recent())
    }

    func testImmediateSwitchBackSkipsHelperLaunch() async {
        live.start {
            XCTFail("Cancelled device switch should not open a helper")
            return nil
        }
        live.stop()
        await Task.yield()
        XCTAssertFalse(live.isListening)
    }

    func testSequenceWaitsForFocusAndResult() async throws {
        let seen = map([(1, "Search")])
        begin(seen)
        defer { live.stop() }
        var actions: [Int32] = []
        let result = try await live.run([.press(0), .type("Match"), .waitFor("Matching item"), .pressLabel("Matching item")],
                                        seen: seen) { id, text in
            actions.append(id)
            self.stream.continuation.yield(.refreshing)
            if actions.count == 1 {
                self.stream.continuation.yield(.snapshot(self.map([(1, "Search")], focused: true)))
            } else if actions.count == 2 {
                XCTAssertEqual(text, "Match")
                self.stream.continuation.yield(.snapshot(self.map([(7, "Matching item")])))
            }
            return true
        }
        XCTAssertEqual(result, "ok")
        XCTAssertEqual(actions, [1, 1, 7])
    }

    func testIndexCannotRetargetAfterRefresh() async throws {
        let seen = map([(1, "Search")])
        begin(map([(19, "Search")]))
        defer { live.stop() }
        let result = try await live.run([.press(0)], seen: seen) { _, _ in XCTFail(); return true }
        XCTAssertTrue(result.hasPrefix("error:"))
    }

    func testRejectsAmbiguousIncompleteAndCrossAppResults() async throws {
        let seen = map([(2, "Next")])
        for next in [map([(3, "One"), (4, "ONE")]), map([(3, "One")], truncated: true), map([(3, "One")], app: "other")] {
            let session = PhoneControls()
            let events = AsyncStream<PhoneUIEvent>.makeStream()
            session.start { events.stream }
            defer { session.stop() }
            events.continuation.yield(.snapshot(seen))
            var actions = 0
            let result = try await session.run([.press(0), .pressLabel("One")], seen: seen) { _, _ in
                actions += 1
                events.continuation.yield(.snapshot(next))
                return true
            }
            XCTAssertEqual(actions, 1)
            XCTAssertTrue(result.contains("step 2"))
        }
    }

    func testTakeoverCancelsWaitWithoutTyping() async throws {
        let seen = map([(1, "Search")])
        begin(seen)
        defer { live.stop() }
        let pressed = expectation(description: "pressed")
        let task = Task {
            try await live.run([.press(0), .type("Match")], seen: seen) { _, text in
                XCTAssertNil(text)
                pressed.fulfill()
                return true
            }
        }
        await fulfillment(of: [pressed], timeout: 1)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError { }
    }

    func testFailedPressIsNeverRetried() async throws {
        let seen = map([(1, "Search")])
        begin(seen)
        defer { live.stop() }
        var count = 0
        let result = try await live.run([.press(0), .type("Match")], seen: seen) { _, _ in
            count += 1
            return false
        }
        XCTAssertEqual(count, 1)
        XCTAssertTrue(result.contains("step 1"))
    }

    func testNeverPressesANonFieldBeforeTyping() async throws {
        let seen = map([(2, "Submit")])
        begin(seen)
        defer { live.stop() }
        let result = try await live.run([.press(0), .type("Match")], seen: seen) { _, _ in XCTFail(); return true }
        XCTAssertTrue(result.contains("step 1"))
    }

    func testRefreshKeepsLabelsBrieflyButCannotActOnTheOldMap() async throws {
        let seen = map([(1, "Search")])
        begin(seen)
        defer { live.stop() }
        _ = try await live.snapshot(timeout: .seconds(1))
        stream.continuation.yield(.refreshing)
        let deadline = ContinuousClock.now + .seconds(1)
        while live.current != nil && ContinuousClock.now < deadline { await Task.yield() }
        let stale = try await live.snapshot(timeout: .zero)
        XCTAssertNil(stale)
        XCTAssertEqual(live.recent()?.controls.first?.id, 1)
        XCTAssertNil(live.recent(at: .now + .seconds(1)))
        let task = Task {
            try await live.run([.press(0)], seen: seen) { _, _ in XCTFail("Replayed an old target"); return true }
        }
        await Task.yield()
        stream.continuation.yield(.snapshot(map([(4, "Back")])))
        let result = try await task.value
        XCTAssertTrue(result.hasPrefix("error:"))
        let fresh = try await live.snapshot(timeout: .seconds(1))
        XCTAssertEqual(fresh?.controls.first?.id, 4)
        XCTAssertNil(live.recent())
    }

    func testBusyWindowPreviewsNeedAConfirmedMapBeforePress() async throws {
        let seen = map([(7, "Next")])
        live.start { [stream] in stream.stream }
        defer { live.stop() }
        stream.continuation.yield(.preview(seen))
        let deadline = ContinuousClock.now + .seconds(1)
        while live.recent() == nil && ContinuousClock.now < deadline { await Task.yield() }
        XCTAssertNil(live.current)
        XCTAssertEqual(live.recent()?.controls.first?.label, "Next")
        let task = Task {
            try await live.run([.press(0)], seen: seen) { id, _ in
                XCTAssertEqual(self.live.current?.controls.first?.id, id)
                return true
            }
        }
        await Task.yield()
        stream.continuation.yield(.snapshot(seen))
        let result = try await task.value
        XCTAssertEqual(result, "ok")
        stream.continuation.yield(.reset)
        let limit = ContinuousClock.now + .seconds(1)
        while live.current != nil && ContinuousClock.now < limit { await Task.yield() }
        XCTAssertNil(live.current)
        XCTAssertNil(live.recent())
    }

    func testAccessibilityEventsShortenWaitWithoutIgnoringVideoMotion() async {
        let start = ContinuousClock.now
        let event = start + .milliseconds(10)
        let now = start + .milliseconds(65)
        XCTAssertFalse(PhoneMotion.settled(after: start, frame: event, event: nil, now: now))
        XCTAssertTrue(PhoneMotion.settled(after: start, frame: nil, event: event, now: now))
        XCTAssertFalse(PhoneMotion.settled(after: start, frame: now, event: event, now: now))
        XCTAssertFalse(PhoneMotion.settled(after: start, frame: nil, event: start - .seconds(1), now: now))
        XCTAssertTrue(PhoneMotion.settled(after: start, frame: event, event: nil, now: now + .milliseconds(50)))
    }

    func testMapCoordinatesAndOCRCoverage() async throws {
        let json = #"{"app":"test","controls":[{"id":2,"role":"Button","label":"Next","x":40,"y":100,"state":"","focused":false}],"lines":[["Total",20,60]],"truncated":false}"#
        let seen = try JSONDecoder().decode(PhoneMap.self, from: Data(json.utf8))
        let image = try XCTUnwrap(CGContext(data: nil, width: 60, height: 100, bitsPerComponent: 8, bytesPerRow: 60,
                                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)?.makeImage())
        let shot = Shot(image: image, frame: CGRect(x: 0, y: 0, width: 120, height: 200))
        XCTAssertEqual(seen.describe(shot), "[0] Button “Next” @20,50\nTotal @10,30")
        XCTAssertEqual(seen.describe(shot, preview: true), "[0] Button “Next”")
        XCTAssertFalse(seen.enoughText)
        let full = map([(1, "A"), (2, "B"), (3, "C"), (4, "D"), (5, "E")])
        XCTAssertTrue(full.enoughText)
        let cache = FrameCache()
        let analysis = try await cache.analyze(shot, recognizeText: !full.enoughText)
        let text = await analysis.text.value
        let jpeg = await analysis.jpeg.value
        XCTAssertNil(text)
        XCTAssertFalse(jpeg.isEmpty)
    }
}
