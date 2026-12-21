import XCTest
@testable import potato

final class PhoneTests: XCTestCase {
    func testSplitAndCombinedDeviceUpdates() throws {
        let listings = ["abc\tunauthorized\n", "abc device model:SM_M356B\n", "", "abc offline\n", "abc device\n"]
        let bytes = Data(listings.map { String(format: "%04x", $0.utf8.count) + $0 }.joined().utf8)
        for split in 0...bytes.count {
            var stream = ADBDeviceStream()
            let first = try stream.append(bytes.prefix(split))
            let second = try stream.append(bytes.dropFirst(split))
            XCTAssertEqual(first + second, listings)
        }
        XCTAssertEqual(listings.map { PhoneListing($0).connection() }, [
            .unauthorized, .connected(PhoneDevice(serial: "abc", model: "SM-M356B")), .disconnected,
            .offline, .connected(PhoneDevice(serial: "abc", model: "Android phone")),
        ])
    }

    func testKeepAuthorizedPhoneWhenOrderChanges() {
        let listing = "a offline\nb device model:Pixel_9\nc unauthorized\nd device model:Pixel_8\n"
        let phones = PhoneListing(listing)
        XCTAssertEqual(phones.connection().device?.serial, "b")
        XCTAssertEqual(phones.connection(preferred: "d").device?.serial, "d")
        XCTAssertEqual(phones.connection(preferred: "c").device?.serial, "b")
    }

    func testMalformedUpdateFailsInsteadOfLeavingLastPhoneConnected() {
        var stream = ADBDeviceStream()
        XCTAssertThrowsError(try stream.append(Data("oops".utf8)))
    }
}

final class PhoneServerTests: XCTestCase {
    func testForwardIsReleasedOnSuccessFailureAndCancellation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let adb = directory.appendingPathComponent("adb")
        try """
        #!/bin/sh
        case "$*" in
          "-s test forward tcp:0 localabstract:sample") touch "$0.active"; echo 12345 ;;
          "-s test forward --remove tcp:12345") rm "$0.active" ;;
          *) exit 1 ;;
        esac
        """.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: adb.path)
        for outcome in 0...2 {
            let task = Task {
                try await PhoneServer.withForward(adb: adb.path, serial: "test", socket: "sample") { port in
                    XCTAssertEqual(port, 12345)
                    XCTAssertTrue(FileManager.default.fileExists(atPath: adb.path + ".active"))
                    if outcome == 1 { throw PhoneError.timeout }
                    if outcome == 2 {
                        withUnsafeCurrentTask { $0?.cancel() }
                        try Task.checkCancellation()
                    }
                }
            }
            do {
                try await task.value
                XCTAssertEqual(outcome, 0)
            } catch PhoneError.timeout {
                XCTAssertEqual(outcome, 1)
            } catch is CancellationError {
                XCTAssertEqual(outcome, 2)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: adb.path + ".active"))
        }
    }

    func testSplitsAnnexBOnThreeAndFourByteStartCodes() {
        let stream: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65, 4, 5]
        XCTAssertEqual(PhoneServer.nalUnits(stream), [[0x67, 1, 2], [0x68, 3], [0x65, 4, 5]])
        XCTAssertEqual(PhoneServer.nalUnits([1, 2, 3]), [])
    }

    func testEncodesTouchBigEndian() {
        XCTAssertEqual(PhoneServer.message("T", PhoneServer.bytes(258)), [UInt8(ascii: "T"), 0, 0, 1, 2])
        XCTAssertEqual(PhoneServer.bytes(-1), [255, 255, 255, 255])
    }
}
