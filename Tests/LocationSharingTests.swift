import CoreLocation
import XCTest
@testable import potato

@MainActor
final class LocationSharingTests: XCTestCase {
    func testOffByDefaultWithoutPermissionOrModelTool() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sharing = LocationSharing(defaults: defaults)
        XCTAssertFalse(sharing.enabled)
        XCTAssertFalse(sharing.available)
        XCTAssertFalse(Tools.names(Tools.schema).contains("get_location"))
        let result = await sharing.current()
        XCTAssertNil(result)
        XCTAssertNil(defaults.object(forKey: "shareMacLocation"))
    }

    func testLocationPermissionAppliesWithOrWithoutPhone() async {
        for connected in [false, true] {
            for sharing in [false, true] {
                let tools = Tools.forTask(phone: connected, appleScript: false, location: sharing)
                let names = Tools.names(tools)
                XCTAssertEqual(names.contains("use_device"), connected)
                XCTAssertEqual(names.contains("get_location"), sharing)
            }
        }
    }

    func testSummaryLimitsPrecisionAndRejectsBadReadings() async {
        let now = Date()
        func summary(age: Double = 0, accuracy: Double = 10, latitude: Double = 12.345678) -> String? {
            let location = CLLocation(coordinate: .init(latitude: latitude, longitude: -45.678123),
                                      altitude: 799, horizontalAccuracy: accuracy, verticalAccuracy: 5,
                                      timestamp: now.addingTimeInterval(-age))
            return LocationSharing.summary(location, now: now)
        }
        XCTAssertEqual(summary(), "Approximate Mac location: latitude 12.346, longitude -45.678 (accuracy about 100 m).")
        XCTAssertTrue(summary(accuracy: 1500)?.contains("1500 m") == true)
        XCTAssertNil(summary(age: 301))
        XCTAssertNil(summary(age: -60))
        XCTAssertNil(summary(accuracy: -1))
        XCTAssertNil(summary(latitude: 91))
    }

    func testBothTaskProvidersAcceptOptionalToolAndResult() async throws {
        for direct in [true, false] {
            let client = ChatClient(apiKey: "test", model: "test", fastMode: { false }, reasoning: "low", direct: direct)
            let message = ["role": "tool", "tool_call_id": "test-location", "content": "synthetic location"]
            let request = try await client.makeRequest(messages: [message], tools: Tools.locationSchema)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            let items = try XCTUnwrap(body[direct ? "input" : "messages"] as? [[String: Any]])
            XCTAssertEqual(items.first?[direct ? "output" : "content"] as? String, "synthetic location")
            let tools = try XCTUnwrap(body["tools"] as? [[String: Any]])
            let tool = direct ? tools.first : tools.first?["function"] as? [String: Any]
            XCTAssertEqual(tool?["name"] as? String, "get_location")
        }
    }
}
