import AppKit
import XCTest
@testable import potato

final class NotchGlowTests: XCTestCase {
    func testSpringRespondsQuicklyOvershootsAndSettlesAtBothRefreshRates() {
        for fps in [60, 120] {
            var spring = NotchGlow.Spring()
            var peak: CGFloat = 0
            for frame in 1...fps {
                spring.advance(toward: 1, by: 1 / Double(fps))
                if frame == fps / 10 { XCTAssertGreaterThan(spring.size, 0.9) }
                peak = max(peak, spring.size)
            }
            XCTAssertTrue((1.12...1.18).contains(peak))
            XCTAssertEqual(spring.size, 1)
            XCTAssertEqual(spring.velocity, 0)
        }
    }

    func testReversingMidSpringPreservesMomentum() {
        var spring = NotchGlow.Spring()
        spring.advance(toward: 1, by: 0.05)
        let before = spring.size
        spring.advance(toward: 0, by: 1.0 / 120)
        XCTAssertGreaterThan(spring.size, before)
        spring.advance(toward: 0, by: 1)
        XCTAssertEqual(spring.size, 0)
    }

    func testGlowTracksPhysicalNotchRegardlessOfPanelPadding() {
        let notch = NotchGlow.Housing(anchor: CGRect(x: 663.5, y: 950, width: 185, height: 32), isIsland: false)
        for padding: CGFloat in [16, 22, 40] {
            let panel = CGRect(x: 663.5 - padding, y: 950 - padding, width: 185 + 2 * padding, height: 32 + padding)
            let local = notch.glowPath(in: panel).boundingBoxOfPath
            let screen = local.offsetBy(dx: panel.minX, dy: panel.minY)
            XCTAssertEqual(screen.minX, 662, accuracy: 0.001)
            XCTAssertEqual(screen.maxX, 850, accuracy: 0.001)
            XCTAssertEqual(screen.minY, 948.5, accuracy: 0.001)
            XCTAssertGreaterThan(screen.maxY, 982)
        }
    }

    func testCompactIslandAtBothDisplaySizesAndScaledResolution() {
        for size in [CGSize(width: 1512, height: 993), CGSize(width: 1736, height: 1133)] {
            for scale: CGFloat in [1, 1.25] {
                let frame = CGRect(x: -2000, y: 80, width: size.width * scale, height: size.height * scale)
                let housing = NotchGlow.Housing.island(on: frame)
                let pill = housing.glowRect
                let panel = pill.insetBy(dx: -22, dy: -22)
                let glow = housing.glowPath(in: panel).boundingBoxOfPath
                XCTAssertEqual(glow.offsetBy(dx: panel.minX, dy: panel.minY), pill.insetBy(dx: -1.5, dy: -1.5))
                XCTAssertEqual(housing.anchor.maxY, frame.maxY)
                XCTAssertEqual(pill.midX, frame.midX)
                XCTAssertEqual(pill.width, 60 * scale)
                XCTAssertEqual(pill.height, 32 * scale)
                XCTAssertEqual(frame.maxY - pill.maxY, 8 * scale)
                let outline = housing.outline(in: pill)
                XCTAssertEqual(outline.boundingBoxOfPath, pill)
                XCTAssertTrue(outline.contains(CGPoint(x: pill.midX, y: pill.midY)))
                XCTAssertFalse(outline.contains(CGPoint(x: pill.minX + 1, y: pill.maxY - 1)))
            }
        }
    }

    func testNotchStillOpensAtTopEdge() {
        let rect = CGRect(x: 663.5, y: 950, width: 185, height: 32)
        let notch = NotchGlow.Housing(anchor: rect, isIsland: false)
        XCTAssertEqual(notch.glowRect, rect)
        let path = notch.outline(in: rect)
        XCTAssertEqual(path.currentPoint, CGPoint(x: rect.maxX, y: rect.maxY + 2))
        XCTAssertEqual(path.boundingBoxOfPath.minY, rect.minY, accuracy: 0.001)
    }
}
