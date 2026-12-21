import XCTest
@testable import potato

final class WirelessADBTests: XCTestCase {
    func testQRTargetsOnlyThisPairingSession() throws {
        let qr = WirelessADB.QR()
        XCTAssertNotEqual(qr, WirelessADB.QR())
        XCTAssertEqual(qr.payload, "WIFI:T:ADB;S:\(qr.name);P:\(qr.password);;")
        XCTAssertTrue(qr.name.hasPrefix("studio-"))
        let services = """
        List of discovered mdns services
        studio-other  _adb-tls-pairing._tcp  192.0.2.1:33333
        adb-phone-1   _adb-tls-pairing._tcp  192.0.2.2:43210
        \(qr.name)    _adb-tls-connect._tcp  192.0.2.3:12345
        \(qr.name)    _adb-tls-pairing._tcp. 192.0.2.3:54321
        """
        XCTAssertEqual(WirelessADB.pairingEndpoint(in: services, name: qr.name)?.address, "192.0.2.3:54321")
        XCTAssertEqual(WirelessADB.pairingEndpoint(in: services, name: qr.name.uppercased())?.address, "192.0.2.3:54321")
        XCTAssertEqual(WirelessADB.pairingEndpoint(in: services, name: nil)?.address, "192.0.2.2:43210")
        XCTAssertNil(WirelessADB.pairingEndpoint(in: services, name: "unrelated"))
        XCTAssertNil(WirelessADB.pairingEndpoint(in: services + "\nadb-b _adb-tls-pairing._tcp 192.0.2.4:54321", name: nil))
    }

    func testQRDiscoveryWithEmptyADBOutput() async throws {
        let adb = WirelessADB(path: "/usr/bin/true")
        let name = WirelessADB.QR().name
        let type = "_adb-tls-pairing._tcp"
        let service = Process()
        service.executableURL = URL(fileURLWithPath: "/usr/bin/dns-sd")
        service.arguments = ["-lo", "-R", name, type, "local.", "49997"]
        service.standardOutput = FileHandle.nullDevice
        try service.run()
        defer { service.terminate(); service.waitUntilExit() }
        let address = try await adb.waitForService(name: name, type: type, until: Date().addingTimeInterval(5))
        XCTAssertTrue(address?.address.hasSuffix(":49997") == true)
        let expired = try await adb.waitForService(name: name, type: type, until: .distantPast)
        XCTAssertNil(expired)
    }

    func testManualEntry() {
        for invalid in ["", "192.0.2.1", "192.0.2.1:0", "192.0.2.1:65536", "host:42", "-a", "192.0.2.1:42 abc"] {
            XCTAssertNil(WirelessADB.Endpoint(invalid))
        }
        XCTAssertEqual(WirelessADB.Endpoint(" 192.0.2.2:1234 ")?.address, "192.0.2.2:1234")
        XCTAssertNotNil(WirelessADB.Endpoint("[2001:db8::1]:54321"))
        XCTAssertTrue(WirelessADB.validCode("012345"))
        XCTAssertFalse(WirelessADB.validCode("1234567"))
        XCTAssertFalse(WirelessADB.validCode("12345a"))
    }

    func testUSBPreferenceAndWirelessFallback() throws {
        let serial = "adb-abc123-xyz._adb-tls-connect._tcp"
        let wifi = "\(serial) device model:Pixel_9 transport_id:2"
        let usb = "abc123 device usb:1 model:Pixel_9 transport_id:3"
        let both = PhoneListing(wifi + "\n" + usb)
        XCTAssertEqual(both.connection().device?.serial, "abc123")
        XCTAssertEqual(both.status(for: both.connection()), "Pixel-9 · USB + Wi-Fi")
        XCTAssertEqual(both.connection(preferred: serial).device?.serial, "abc123")
        XCTAssertEqual(both.connection(preferred: serial, inUse: true).device?.serial, serial)
        let wireless = PhoneListing(wifi).connection(preferred: "abc123")
        XCTAssertEqual(wireless.status, "Pixel-9 · Wi-Fi")
        XCTAssertEqual(PhoneListing(wifi + "\nother device usb:1").connection(preferred: serial), wireless)
        let endpoint = try XCTUnwrap(WirelessADB.Endpoint("192.0.2.1:12345"))
        XCTAssertTrue(endpoint.matches(try XCTUnwrap(wireless.device), guid: "adb-abc123-xyz"))
        XCTAssertFalse(endpoint.matches(try XCTUnwrap(wireless.device), guid: "adb-other"))
        XCTAssertTrue(endpoint.matches(PhoneDevice(serial: "192.0.2.1:23456", model: "Pixel"), guid: nil))
    }

    func testOnlyReportsLiveWirelessConnections() {
        let usb = "abc123 device usb:1 model:Pixel_9"
        let offline = PhoneListing("\(usb)\nadb-abc123-xyz._adb-tls-connect._tcp offline\nemulator-5554 device")
        XCTAssertEqual(offline.status(for: offline.connection()), "Pixel-9 · USB")
        let other = PhoneListing("\(usb)\nadb-other-xyz._adb-tls-connect._tcp device model:Pixel_8")
        XCTAssertEqual(other.status(for: other.connection()), "Pixel-9 · USB · Pixel-8 on Wi-Fi")
        let ip = PhoneListing("192.0.2.1:44002 device model:Pixel_9")
        XCTAssertEqual(ip.status(for: ip.connection()), "Pixel-9 · Wi-Fi")
    }

    func testWirelessFailuresDistinguishNetworkAndPairingProblems() {
        typealias Failure = WirelessADB.Failure
        XCTAssertEqual(Failure.diagnose("Operation timed out", pairing: true), .unreachable)
        XCTAssertEqual(Failure.diagnose("No route to host", pairing: false), .unreachable)
        XCTAssertEqual(Failure.diagnose("", pairing: true, timedOut: true), .unreachable)
        XCTAssertEqual(Failure.diagnose("Connection refused", pairing: true), .refused)
        XCTAssertEqual(Failure.diagnose("Operation not permitted", pairing: false), .denied)
        XCTAssertEqual(Failure.diagnose("Failed to pair", pairing: true), .pairing)
    }

    func testPairingSecretGoesThroughStdinAndConnectUsesSeparatePort() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try """
        #!/bin/sh
        case "$*" in
          "mdns services")
            echo 'adb-test _adb-tls-pairing._tcp 192.0.2.1:33001'
            echo 'adb-other _adb-tls-connect._tcp 192.0.2.2:55003'
            echo 'adb-test _adb-tls-connect._tcp. 192.0.2.1:44002' ;;
          "pair 192.0.2.1:33001")
            read -r code
            [ "$code" = 012345 ] || exit 1
            echo 'Enter pairing code: Successfully paired to 192.0.2.1:33001 [guid=adb-test]' ;;
          "connect 192.0.2.1:44002") echo 'connected to 192.0.2.1:44002' ;;
          "pair 192.0.2.1:33002") echo 'failed to connect: Operation timed out' >&2; exit 1 ;;
          *) echo 'failed to connect' ;;
        esac
        """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let adb = WirelessADB(path: file.path)
        let service = try await adb.discover(name: nil)
        let pairing = try XCTUnwrap(service)
        let guid = try await adb.pair(pairing, password: "012345")
        XCTAssertEqual(guid, "adb-test")
        try await adb.connectPairedDevice(guid: XCTUnwrap(guid))
        do {
            try await adb.connect(pairing)
            XCTFail("adb can report a failed connection with exit status zero")
        } catch WirelessADB.Failure.connection {}
        do {
            _ = try await adb.pair(XCTUnwrap(WirelessADB.Endpoint("192.0.2.1:33002")), password: "012345")
            XCTFail("adb errors on stderr should be classified")
        } catch WirelessADB.Failure.unreachable {}
    }
}
