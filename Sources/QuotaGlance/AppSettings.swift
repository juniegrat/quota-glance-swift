import Foundation
import QuotaCore

struct AppSettings: Codable, Equatable {
    var refreshInterval: TimeInterval = 5 * 60
    var launchAtLogin = false
    // Off by default so macOS authorization is requested only after an explicit user opt-in.
    var notificationsEnabled = false
    var warningThreshold = 20
    // Anthropic starts in manual mode because automatic means reading Claude Code's own
    // credential file — a boundary the app keeps until the user opts in. See AppSettingsStore.
    var providers = ProviderID.allCases.map {
        ProviderConfiguration(
            provider: $0,
            authenticationMode: $0 == .anthropic ? .manual : .automatic
        )
    }
}

@MainActor
struct AppSettingsStore {
    private let defaults: UserDefaults
    private let key = "app-settings-v1"
    private let notificationOptInKey = "notification-opt-in-v1"
    private let claudeSessionOptInKey = "claude-session-opt-in-v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> AppSettings {
        guard
            let data = defaults.data(forKey: key),
            let settings = try? JSONDecoder().decode(AppSettings.self, from: data)
        else {
            return AppSettings()
        }

        var normalized = settings
        // Versions before notification authorization shipped with alerts enabled by default.
        // Treat that legacy value as off unless a later version recorded an explicit opt-in.
        if normalized.notificationsEnabled, !defaults.bool(forKey: notificationOptInKey) {
            normalized.notificationsEnabled = false
        }
        for provider in ProviderID.allCases where !normalized.providers.contains(where: { $0.provider == provider }) {
            normalized.providers.append(
                ProviderConfiguration(
                    provider: provider,
                    authenticationMode: provider == .anthropic ? .manual : .automatic
                )
            )
        }
        // Settings saved before the Claude session option existed encoded the shared `.automatic`
        // default. Treat that as off, the same way legacy notification settings are treated.
        if
            !defaults.bool(forKey: claudeSessionOptInKey),
            let index = normalized.providers.firstIndex(where: { $0.provider == .anthropic })
        {
            normalized.providers[index].authenticationMode = .manual
        }
        return normalized
    }

    func save(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        if settings.notificationsEnabled {
            defaults.set(true, forKey: notificationOptInKey)
        }
        if settings.providers.contains(where: {
            $0.provider == .anthropic && $0.authenticationMode == .automatic
        }) {
            defaults.set(true, forKey: claudeSessionOptInKey)
        }
        defaults.set(data, forKey: key)
    }
}
