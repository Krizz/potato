import AppKit
import CoreLocation
import Observation

@MainActor @Observable
final class LocationSharing: NSObject, @preconcurrency CLLocationManagerDelegate {
    static let title = "Share Location"
    static let detail = "Let AI request this Mac’s approximate location for tasks on your Mac or connected phone."

    private let defaults: UserDefaults
    private let key = "shareMacLocation"
    private var manager: CLLocationManager?
    private var pending: CheckedContinuation<String?, Never>?
    private var timeout: Task<Void, Never>?
    private var requestID = 0
    private(set) var enabled = false
    private(set) var blocked = false
    private(set) var requestingPermission = false
    var onDisable: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        if defaults.bool(forKey: key) { enable(requestPermission: false) }
    }

    var available: Bool {
        enabled && manager?.authorizationStatus == .authorizedAlways
    }

    func setEnabled(_ share: Bool) {
        if share {
            enable(requestPermission: true)
        } else {
            disable()
        }
    }

    private func enable(requestPermission: Bool) {
        let manager = manager ?? CLLocationManager()
        self.manager = manager
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        blocked = false
        switch manager.authorizationStatus {
        case .authorizedAlways:
            enabled = true
            defaults.set(true, forKey: key)
        case .notDetermined where requestPermission:
            enabled = true
            requestingPermission = true
            NSApp.activate()
            manager.requestWhenInUseAuthorization()
        default:
            blocked = manager.authorizationStatus != .notDetermined
            disable()
        }
    }

    private func disable() {
        let wasEnabled = enabled
        enabled = false
        requestingPermission = false
        defaults.removeObject(forKey: key)
        finish(nil)
        if wasEnabled { onDisable?() }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === self.manager else { return }
        let status = manager.authorizationStatus
        blocked = status == .denied || status == .restricted
        guard enabled, status != .notDetermined else { return }
        requestingPermission = false
        if status == .authorizedAlways { defaults.set(true, forKey: key) }
        else { disable() }
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    func current() async -> String? {
        guard available, let manager, !Task.isCancelled, pending == nil else { return nil }
        if let cached = manager.location, let text = Self.summary(cached) { return text }
        requestID += 1
        let id = requestID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending = continuation
                manager.requestLocation()
                timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    self?.finish(nil)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                if self?.requestID == id { self?.finish(nil) }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return finish(nil) }
        finish(available ? Self.summary(latest) : nil)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(nil)
    }

    private func finish(_ summary: String?) {
        guard let pending else { return }
        self.pending = nil
        timeout?.cancel()
        timeout = nil
        manager?.stopUpdatingLocation()
        pending.resume(returning: summary)
    }

    static func summary(_ location: CLLocation, now: Date = Date()) -> String? {
        let age = now.timeIntervalSince(location.timestamp)
        guard (-5...300).contains(age), location.horizontalAccuracy >= 0,
              location.horizontalAccuracy.isFinite, CLLocationCoordinate2DIsValid(location.coordinate) else { return nil }
        return String(format: "Approximate Mac location: latitude %.3f, longitude %.3f (accuracy about %.0f m).",
                      locale: Locale(identifier: "en_US_POSIX"), location.coordinate.latitude,
                      location.coordinate.longitude, max(100, location.horizontalAccuracy))
    }
}
