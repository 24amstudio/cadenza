import Foundation

enum HostClipboardPreference {
    static let key = "shareClipboardWithRemotes"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true
    }
}
