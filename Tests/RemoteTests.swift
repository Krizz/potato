import CryptoKit
import XCTest
@testable import potato

@MainActor
final class RemoteTests: XCTestCase {
    private let key = SymmetricKey(data: Data(0..<32))

    func testPairingCodeConnectsBothDevicesToTheConfiguredRelay() throws {
        let relay = try XCTUnwrap(RemotePairing.relayURL(" https://RELAY.example.org:8443/ "))
        let mac = RemotePairing(relay: relay, key: key)
        let phone = try XCTUnwrap(RemotePairing.parse(mac.link.absoluteString))
        XCTAssertEqual(phone.relay.absoluteString, "https://relay.example.org:8443")
        XCTAssertEqual(phone.key.data, key.data)
        let room = "wss://relay.example.org:8443/ws/\(RemoteWire.room(key))"
        XCTAssertEqual(mac.socket(role: "mac").absoluteString, room + "?role=mac")
        XCTAssertEqual(phone.socket(role: "phone").absoluteString, room + "?role=phone")
        XCTAssertEqual(RemotePairing.relayURL("https://relay.example.org:443/"), RemotePairing.relayURL("https://relay.example.org"))
    }

    func testRelayRejectsInvalidAddressesAndPairingCodes() {
        for invalid in ["", "http://example.org", "https://", "https://user@example.org", "https://example.org:65536",
                        "https://example.org/ws", "https://example.org?token=a", "https://example.org#key", "https://a b"] {
            XCTAssertNil(RemotePairing.relayURL(invalid), invalid)
            XCTAssertNil(RemotePairing.parse(invalid + "#" + RemoteWire.encode(key.data)), invalid)
        }
        XCTAssertNil(RemotePairing.parse("https://example.org"))
        XCTAssertNil(RemotePairing.parse("https://example.org#invalid"))
    }

    func testMatchesThePhonePageWireFormat() throws {
        XCTAssertEqual(RemoteWire.encode(Data(0..<32)), "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")
        XCTAssertEqual(RemoteWire.decode("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"), Data(0..<32))
        XCTAssertEqual(RemoteWire.room(key), "19ba2ba8d5c97af09f0696121eda3c07")
        // Sealed by WebCrypto in relay/public/app.js's format.
        let frame = try XCTUnwrap(Data(base64Encoded: "ZGVmZ2hpamtsbW5vMzm4FBaEdKQcEjeHtABI0WC2JDC6W8VEl+GceMuTlXikxWKpKDChJpyRGx3RYL6gdDe63QI4NEalhc2lhKOJqHztqGX0cRlK+wqDY1/lRYMXWmLISG9SaiKLl2sr8DsfwxSV"))
        let sent = Date(timeIntervalSince1970: 1_766_000_000)
        let message = try XCTUnwrap(RemoteWire.open(frame, key: key, from: "phone", now: sent))
        XCTAssertEqual(message["tool"] as? String, "run_task")
        XCTAssertEqual(message["task"] as? String, "Open Notes")
    }

    func testRejectsForgedEchoedAndStaleFrames() throws {
        let frame = try XCTUnwrap(RemoteWire.seal(["tool": "stop_task", "question": nil as String? as Any], key: key, from: "phone"))
        XCTAssertNotNil(RemoteWire.open(frame, key: key, from: "phone"))
        XCTAssertNil(RemoteWire.open(frame, key: key, from: "mac"))
        XCTAssertNil(RemoteWire.open(frame, key: SymmetricKey(size: .bits256), from: "phone"))
        XCTAssertNil(RemoteWire.open(frame, key: key, from: "phone", now: Date().addingTimeInterval(120)))
        var tampered = frame
        tampered[tampered.count - 1] ^= 1
        XCTAssertNil(RemoteWire.open(tampered, key: key, from: "phone"))
        XCTAssertNil(RemoteWire.decode("AAECAw"))
    }

    func testDecodesPhoneAACToWAV() throws {
        let tone = (0..<16_000).map { Int16(8000 * sin(Double($0) * 2 * .pi * 440 / 16_000)) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let wav = folder.appendingPathComponent("tone.wav"), aac = folder.appendingPathComponent("tone.m4a")
        try SpeechGate.wav(tone).write(to: wav)
        let convert = Process()
        convert.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        convert.arguments = ["-f", "m4af", "-d", "aac@16000", wav.path, aac.path]
        try convert.run()
        convert.waitUntilExit()

        let samples = SpeechGate.samples(try XCTUnwrap(Remote.wav(fromAudio: Data(contentsOf: aac))))
        XCTAssertEqual(Double(samples.count), 16_000, accuracy: 1600)
        XCTAssertGreaterThan(SpeechGate.rms(samples), 3000)
        XCTAssertNil(Remote.wav(fromAudio: Data("not audio".utf8)))
    }

    func testPhoneStatusDropsMenuSymbols() {
        XCTAssertEqual(Remote.status("🎙 Heard you"), "")
        XCTAssertEqual(Remote.status("▶ Open Notes"), "Open Notes")
        XCTAssertEqual(Remote.status("Clicking “Send”"), "Clicking “Send”")
        XCTAssertEqual(Remote.status("Idle"), "Idle")
    }
}
