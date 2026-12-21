import Foundation
import os

extension Logger {
    /// For what the user says and what the model writes or types: shown as <private> in the system log
    /// unless Detailed Logs is switched on for debugging.
    func content(_ label: String, _ text: String) {
        if UserDefaults.standard.bool(forKey: "detailedLogs") {
            info("\(label, privacy: .public) \(text, privacy: .public)")
        } else {
            info("\(label, privacy: .public) \(text, privacy: .private)")
        }
    }
}
