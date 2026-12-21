import AppKit
import AVFoundation
import ScreenCaptureKit

@MainActor
enum Permission: CaseIterable {
    case screenRecording, accessibility, microphone

    var title: String {
        switch self {
        case .accessibility: "Accessibility (mouse and keyboard)"
        case .screenRecording: "Screen Recording"
        case .microphone: "Microphone"
        }
    }

    var isGranted: Bool {
        switch self {
        case .accessibility: AXIsProcessTrusted()
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    private var settingsPane: String {
        switch self {
        case .accessibility: "Privacy_Accessibility"
        case .screenRecording: "Privacy_ScreenCapture"
        case .microphone: "Privacy_Microphone"
        }
    }

    enum RequestResult { case finished, awaitingScreenAccess, openedSettings }

    @discardableResult
    func request(requestScreenAccess: () async -> Bool = {
        _ = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return CGPreflightScreenCaptureAccess()
    }) async -> RequestResult {
        switch self {
        case .accessibility:
            if AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) { return .finished }
        case .screenRecording:
            return await requestScreenAccess() ? .finished : .awaitingScreenAccess
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                return .finished
            }
        }
        return openSettings() ? .openedSettings : .finished
    }

    @discardableResult
    func openSettings() -> Bool {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsPane)") else { return false }
        return NSWorkspace.shared.open(url)
    }

    static var missing: [Permission] { allCases.filter { !$0.isGranted } }

    static func relaunch(at path: String = Bundle.main.bundlePath) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.5; /usr/bin/open \"$0\"", path]
        try? process.run()
        NSApp.terminate(nil)
    }
}
