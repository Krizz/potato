import AppKit
import XCTest
@testable import potato

final class PerformanceTests: XCTestCase {
    @MainActor
    func testReusesOnlyIdenticalFullResolutionFrames() async throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8,
                                             bytesPerRow: 96, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let rect = CGRect(x: 0, y: 0, width: 96, height: 64)
        let cache = FrameCache()
        defer { cache.clear() }
        let image = try XCTUnwrap(context.makeImage())
        let shot = Shot(image: image, frame: rect, full: image)
        let initial = try await cache.analyze(shot)
        let copy = try await cache.analyze(Shot(image: image, frame: rect, full: try XCTUnwrap(context.makeImage())))
        XCTAssertEqual(initial.text, copy.text)
        XCTAssertEqual(initial.jpeg, copy.jpeg)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 3, y: 5, width: 1, height: 1))
        let changed = try await cache.analyze(Shot(image: image, frame: rect, full: try XCTUnwrap(context.makeImage())))
        XCTAssertNotEqual(initial.text, changed.text)
        cache.clear()
        let fresh = try await cache.analyze(shot)
        XCTAssertNotEqual(initial.text, fresh.text)
    }

    func testMotionWaitsForReactionAndThenQuiet() {
        var motion = MotionWindow()
        let grace = Duration.milliseconds(300)
        XCTAssertFalse(motion.settled(at: .milliseconds(500), grace: grace))
        motion.record([20, 40], at: .milliseconds(20))
        XCTAssertFalse(motion.settled(at: .milliseconds(100), grace: grace))
        motion.record([21, 86], at: .milliseconds(110))
        XCTAssertFalse(motion.settled(at: .milliseconds(160), grace: grace))
        XCTAssertTrue(motion.settled(at: .milliseconds(190), grace: grace))
        motion.record([100, 86], at: .milliseconds(1495))
        XCTAssertTrue(motion.settled(at: .milliseconds(1500), grace: grace))
    }

    @MainActor
    func testHistoryRemovesMediaWithoutLosingAnswers() {
        let old: [[String: Any]] = [
            ["type": "text", "text": "Main task: “test”"],
            ["type": "text", "text": "The user answered: “Option B”"],
            ["type": "text", "text": "Screenshot of the Mac"],
            ["type": "image_url", "image_url": ["url": "large"]],
        ]
        let kept = Agent.historyParts(old, firstTurn: false, transcript: "")
        XCTAssertEqual(kept.compactMap { $0["text"] as? String }, ["The user answered: “Option B”"])
        let audio = Agent.answerContent(.audio(Data([1, 2])))
        let answer = Agent.historyParts(audio, firstTurn: false, transcript: "Option B")
        XCTAssertEqual(answer.compactMap { $0["text"] as? String }, ["Spoken answer or follow-up: Option B"])
    }

    func testShellPreservesBinaryFramesAndChecksExitStatus() async throws {
        let session = try ADBSession(path: "/bin/sh", arguments: [])
        defer { session.close() }
        let first = try await session.run("printf 'abc\\000\\n'")
        XCTAssertEqual(first, Data([97, 98, 99, 0, 10]))
        let second = try await session.run("head -c 131072 /dev/zero")
        XCTAssertEqual(second, Data(repeating: 0, count: 131072))
        do {
            _ = try await session.run("false")
            XCTFail("Expected failure")
        } catch PhoneError.failed { }
    }

    func testInvalidPhoneHeaderAndVideoFrames() async throws {
        do {
            _ = try await Phone.decodeRaw(Data(repeating: 255, count: 24))
            XCTFail("Expected invalid dimensions to fail")
        } catch PhoneError.badImage { }
        let detector = PhoneMotion.FrameDetector()
        XCTAssertFalse(detector.feed(Data([0, 0, 0])))
        XCTAssertTrue(detector.feed(Data([1, 0x65, 4])))
        XCTAssertTrue(detector.feed(Data([0, 0, 1, 0x41, 5])))
        XCTAssertFalse(detector.feed(Data([0, 0, 1, 0x67, 1])))
        XCTAssertFalse(detector.feed(Data("unsupported".utf8)))
    }
}
