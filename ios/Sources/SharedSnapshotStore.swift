import Foundation
import QuotaCore

/// The hand-off between the app and its widget.
///
/// The widget reads snapshots, never credentials. Keeping API keys out of the extension means the
/// widget needs no Keychain sharing and cannot make a provider call of its own — it renders only
/// what the app has already fetched.
enum SharedSnapshotStore {
    static let appGroup = "group.local.quotaglance"

    private static var fileURL: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("snapshots.json")
    }

    static func write(_ snapshots: [ProviderUsageSnapshot]) {
        guard let fileURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshots) else { return }
        // Not `.completeFileProtection`: the widget renders — and a background refresh runs —
        // while the device is locked, and complete protection makes both fail silently. This
        // matches the Keychain policy the credentials themselves use
        // (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func read() -> [ProviderUsageSnapshot] {
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ProviderUsageSnapshot].self, from: data)) ?? []
    }
}
