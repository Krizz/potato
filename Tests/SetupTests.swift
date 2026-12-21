import XCTest
@testable import potato

@MainActor
final class SetupTests: XCTestCase {
    private func withSetup(_ test: (SetupModel) -> Void) throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let previous = UserDefaults.standard.object(forKey: "setupStep")
        defer {
            UserDefaults.standard.set(previous, forKey: "setupStep")
            defaults.removePersistentDomain(forName: suite)
        }
        let model = SetupModel(phone: Phone(), connection: ModelConnection(defaults: defaults),
                               location: LocationSharing(defaults: defaults))
        model.step = .permissions
        test(model)
    }

    func testExtrasValidatesRelayBeforeSavingOrClearing() throws {
        try withSetup { model in
            var saved: [URL?] = []
            model.applyRelay = { saved.append($0); return true }
            XCTAssertNil(model.relayURL)
            model.relayAddress = "https://relay.example.org/#secret"
            XCTAssertNil(model.relayURL)
            XCTAssertFalse(model.saveRelay())
            XCTAssertNotNil(model.relayError)
            XCTAssertTrue(saved.isEmpty)
            model.relayAddress = " https://relay.example.org/ "
            XCTAssertEqual(model.relayURL, URL(string: "https://relay.example.org"))
            XCTAssertTrue(model.saveRelay())
            XCTAssertNil(model.relayError)
            XCTAssertEqual(model.relayAddress, "https://relay.example.org")
            model.relayAddress = ""
            XCTAssertNil(model.relayURL)
            XCTAssertTrue(model.saveRelay())
            XCTAssertEqual(saved, [URL(string: "https://relay.example.org"), nil])
            model.applyRelay = { _ in false }
            XCTAssertFalse(model.saveRelay())
            XCTAssertNotNil(model.relayError)
        }
    }

    func testScreenRecordingWaitsForMacOSBeforeOfferingSettings() async throws {
        let result = await Permission.screenRecording.request(requestScreenAccess: { false })
        XCTAssertEqual(result, .awaitingScreenAccess)
        try withSetup { model in
            var returns = 0
            model.permissionFinished = { returns += 1 }
            XCTAssertFalse(model.offersSettings(for: .screenRecording))
            model.requested(.screenRecording, result: result)
            model.refresh { $0 != .screenRecording }
            XCTAssertTrue(model.offersSettings(for: .screenRecording))
            XCTAssertFalse(model.offersSettings(for: .microphone))
            XCTAssertFalse(model.offersSettings(for: .accessibility))
            XCTAssertEqual(model.waitingForGrant, .screenRecording)
            XCTAssertFalse(model.permissionsReady)
            XCTAssertEqual(returns, 0)
            model.refresh { _ in true }
            model.refresh { _ in true }
            XCTAssertTrue(model.permissionsReady)
            XCTAssertNil(model.waitingForGrant)
            XCTAssertEqual(returns, 1)
        }
    }

    func testAlreadyGrantedScreenRecordingFinishesWithoutSettings() async {
        let result = await Permission.screenRecording.request(requestScreenAccess: { true })
        XCTAssertEqual(result, .finished)
    }

    func testMicrophonePromptReturnsOnceOnAllowOrDeny() throws {
        try withSetup { model in
            var returns = 0
            model.permissionFinished = { returns += 1 }
            for allowed in [false, true] {
                model.requested(.microphone, result: .finished)
                model.refresh { $0 == .microphone && allowed }
                XCTAssertEqual(model.granted[.microphone], allowed)
                XCTAssertEqual(model.step, .permissions)
                XCTAssertEqual(returns, allowed ? 2 : 1)
            }
        }
    }

    func testSettingsWaitsForRequestedPermissionAndReturnsOnlyOnce() throws {
        try withSetup { model in
            for permission in Permission.allCases {
                var returns = 0
                model.permissionFinished = { returns += 1 }
                model.requested(permission, result: .openedSettings)
                model.refresh { $0 != permission }
                XCTAssertEqual(returns, 0)
                model.refresh { _ in true }
                model.refresh { _ in true }
                XCTAssertEqual(returns, 1)
            }
        }
    }

    func testLeavingPermissionsIgnoresLateResults() throws {
        try withSetup { model in
            model.permissionFinished = { XCTFail("Setup should stay in the background") }
            model.requested(.accessibility, result: .openedSettings)
            model.step = .model
            model.requested(.microphone, result: .finished)
            model.refresh { _ in true }
        }
    }

    func testTrialRestoresSetupOnceWhenItsCommandFinishes() throws {
        try withSetup { model in
            model.step = .tryIt
            var returns = 0
            model.bringToFront = { returns += 1 }
            model.noteTalkKey()
            XCTAssertEqual(model.trial, .keyDetected)
            model.startTrial(runID: 8)
            model.finishTrial(runID: 7, message: "Other command")
            XCTAssertEqual(model.trial, .running(8))
            XCTAssertEqual(returns, 0)
            model.finishTrial(runID: 8, message: "Opened Safari")
            model.finishTrial(runID: 8, message: "Duplicate")
            XCTAssertEqual(model.trial, .done)
            XCTAssertEqual(returns, 1)
            model.noteTalkKey()
            XCTAssertEqual(model.trial, .keyDetected)
        }
    }

    func testTrialFailuresReturnWithRetryInsteadOfDone() throws {
        try withSetup { model in
            model.step = .tryIt
            var returns = 0
            model.bringToFront = { returns += 1 }
            for message in [nil, "Ignored", "Error: connection failed", "Gave up after 40 turns"] {
                model.noteTalkKey()
                model.startTrial(runID: 1)
                model.finishTrial(runID: 1, message: message)
                guard case .retry = model.trial else { return XCTFail("Expected retry") }
            }
            XCTAssertEqual(returns, 4)
        }
    }

    func testLeavingOrClosingTrialDoesNotReopenSetup() throws {
        try withSetup { model in
            model.bringToFront = { XCTFail("Setup should stay in the background") }
            model.step = .tryIt
            model.noteTalkKey()
            model.startTrial(runID: 2)
            model.step = .extras
            model.finishTrial(runID: 2, message: "Done")
            model.step = .tryIt
            model.noteTalkKey()
            model.startTrial(runID: 3)
            model.resetTrial()
            model.finishTrial(runID: 3, message: "Done")
            XCTAssertEqual(model.trial, .idle)
        }
    }
}
