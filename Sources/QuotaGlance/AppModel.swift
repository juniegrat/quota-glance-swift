import Foundation
import Observation
import QuotaCore
import ServiceManagement

@MainActor
@Observable
final class AppModel {
    private(set) var snapshots: [ProviderUsageSnapshot] = []
    private(set) var history: [UsageSample] = []
    private(set) var forecasts: [String: UsageForecast] = [:]
    private(set) var isRefreshing = false
    private(set) var isClearingLocalData = false
    private(set) var lastRefreshAttempt: Date?
    private(set) var globalError: String?
    private(set) var credentialPresence: Set<CredentialKey> = []
    private(set) var claudeBridgeState: ClaudeBridgeState = .available

    var settings: AppSettings {
        didSet {
            settingsStore.save(settings)
            restartRefreshLoopIfNeeded(oldValue: oldValue)
        }
    }

    private let providers: [any UsageProvider]
    private let credentials: any CredentialProviding
    private let localCredentials: any LocalCredentialResolving
    private let http: any HTTPClient
    private let historyStore: UsageHistoryStore
    private let cache: SnapshotCache
    private let settingsStore: AppSettingsStore
    private let claudeBridgeInstaller: ClaudeBridgeInstaller
    private let notificationService: QuotaNotificationService
    private var hasStarted = false
    private var isRequestingNotificationAuthorization = false
    private var refreshLoop: Task<Void, Never>?

    init(
        providers: [any UsageProvider] = [
            OpenAIUsageProvider(),
            AnthropicUsageProvider(),
            KimiUsageProvider(),
            HermesUsageProvider(),
        ] + BalanceProviderCatalog.providers(),
        credentials: any CredentialProviding = KeychainCredentialStore(),
        localCredentials: any LocalCredentialResolving = LocalCredentialResolver(),
        http: any HTTPClient = URLSessionHTTPClient(),
        historyStore: UsageHistoryStore = UsageHistoryStore(),
        cache: SnapshotCache = SnapshotCache(),
        settingsStore: AppSettingsStore = AppSettingsStore(),
        claudeBridgeInstaller: ClaudeBridgeInstaller = ClaudeBridgeInstaller(),
        notificationService: QuotaNotificationService = QuotaNotificationService()
    ) {
        self.providers = providers
        self.credentials = credentials
        self.localCredentials = localCredentials
        self.http = http
        self.historyStore = historyStore
        self.cache = cache
        self.settingsStore = settingsStore
        self.claudeBridgeInstaller = claudeBridgeInstaller
        self.notificationService = notificationService
        settings = settingsStore.load()
        claudeBridgeState = claudeBridgeInstaller.state
    }

    var enabledSnapshots: [ProviderUsageSnapshot] {
        let enabled = Set(settings.providers.filter(\.isEnabled).map(\.provider))
        return snapshots
            .filter { enabled.contains($0.provider) }
            .sortedForDisplay()
    }

    var minimumRemainingPercent: Int? {
        enabledSnapshots.compactMap(\.remainingPercent).min()
    }

    var menuBarSymbol: String {
        guard let remaining = minimumRemainingPercent else { return "gauge.with.dots.needle.0percent" }
        switch remaining {
        case ..<10: return "gauge.with.dots.needle.100percent"
        case ..<25: return "gauge.with.dots.needle.67percent"
        case ..<60: return "gauge.with.dots.needle.50percent"
        default: return "gauge.with.dots.needle.33percent"
        }
    }

    var menuBarAccessibilityLabel: String {
        if isRefreshing { return "QuotaGlance is refreshing usage" }
        if let remaining = minimumRemainingPercent {
            return "QuotaGlance, lowest remaining quota \(remaining) percent"
        }
        return "QuotaGlance, usage unavailable"
    }

    func start() async {
        guard !hasStarted else { return }
        hasStarted = true

        let launchAtLoginIsEnabled = SMAppService.mainApp.status == .enabled
        if settings.launchAtLogin != launchAtLoginIsEnabled {
            settings.launchAtLogin = launchAtLoginIsEnabled
        }

        // An app update ships a new bridge helper; without this, Claude Code keeps running the one
        // copied at connect time. Failing is not worth surfacing — the old helper still works.
        try? claudeBridgeInstaller.refreshInstalledHelper()
        claudeBridgeState = claudeBridgeInstaller.state

        do {
            let cached = try await cache.load()
            if !cached.isEmpty {
                snapshots = cached.map { $0.cached(message: "Showing the last successful refresh.") }
            }
            history = try await historyStore.all()
        } catch {
            globalError = "Saved usage could not be loaded: \(error.localizedDescription)"
        }

        await refreshCredentialPresence()
        await refresh()
        scheduleRefreshLoop()
    }

    func refresh() async {
        guard !isRefreshing, !isClearingLocalData else { return }
        isRefreshing = true
        globalError = nil
        lastRefreshAttempt = .now
        defer { isRefreshing = false }

        let enabledConfigurations = settings.providers.filter(\.isEnabled)
        let providerByID = Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0) })
        var next: [ProviderUsageSnapshot] = []

        await withTaskGroup(of: ProviderUsageSnapshot.self) { group in
            for configuration in enabledConfigurations {
                guard let provider = providerByID[configuration.provider] else {
                    group.addTask {
                        .unavailable(
                            provider: configuration.provider,
                            status: .unavailable,
                            message: "This provider adapter is not installed yet."
                        )
                    }
                    continue
                }

                let context = ProviderContext(
                    configuration: configuration,
                    credentials: credentials,
                    localCredentials: localCredentials,
                    http: http
                )
                group.addTask {
                    await provider.fetch(context: context)
                }
            }

            for await snapshot in group {
                next.append(snapshot)
            }
        }

        let previous = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.provider, $0) })
        snapshots = next.map { snapshot in
            if snapshot.status == .error || snapshot.status == .unavailable,
               let cached = previous[snapshot.provider],
               !cached.windows.isEmpty
            {
                return cached.cached(message: snapshot.message)
            }
            return snapshot
        }
        .sortedForDisplay()

        for snapshot in snapshots where snapshot.status == .live {
            try? await historyStore.record(snapshot)
        }
        try? await cache.save(snapshots)
        history = (try? await historyStore.all()) ?? history
        rebuildForecasts()
        await refreshCredentialPresence()
        await deliverQuotaNotificationsIfEnabled()
    }

    func configuration(for provider: ProviderID) -> ProviderConfiguration {
        settings.providers.first { $0.provider == provider }
            ?? ProviderConfiguration(provider: provider)
    }

    func updateConfiguration(_ configuration: ProviderConfiguration) {
        if let index = settings.providers.firstIndex(where: { $0.provider == configuration.provider }) {
            settings.providers[index] = configuration
        } else {
            settings.providers.append(configuration)
        }
        Task { await refresh() }
    }

    func saveCredential(_ value: String, for key: CredentialKey) async throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try await credentials.write(trimmed, for: key)
        credentialPresence.insert(key)
        await refresh()
    }

    func deleteCredential(_ key: CredentialKey) async throws {
        try await credentials.delete(key)
        credentialPresence.remove(key)
        await refresh()
    }

    func hasCredential(_ key: CredentialKey) -> Bool {
        credentialPresence.contains(key)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            settings.launchAtLogin = enabled
        } catch {
            globalError = "Launch at login could not be changed: \(error.localizedDescription)"
            settings.launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    func installClaudeBridge() throws {
        try claudeBridgeInstaller.install()
        claudeBridgeState = claudeBridgeInstaller.state
        Task { await refresh() }
    }

    func uninstallClaudeBridge() throws {
        try claudeBridgeInstaller.uninstall()
        claudeBridgeState = claudeBridgeInstaller.state
        Task { await refresh() }
    }

    func clearLocalUsageData() async throws {
        guard !isRefreshing, !isClearingLocalData else {
            throw LocalDataError.busy
        }
        isClearingLocalData = true
        defer { isClearingLocalData = false }

        try await cache.clear()
        try await historyStore.clear()
        try await ClaudeStatusSnapshotStore().clear()
        try await notificationService.clear()
        snapshots = []
        history = []
        forecasts = [:]
        lastRefreshAttempt = nil
    }

    func forecast(provider: ProviderID, windowID: String) -> UsageForecast? {
        forecasts["\(provider.rawValue).\(windowID)"]
    }

    private func refreshCredentialPresence() async {
        var found: Set<CredentialKey> = []
        for key in CredentialKey.allCases where (try? await credentials.read(key)) != nil {
            found.insert(key)
        }
        credentialPresence = found
    }

    private func rebuildForecasts() {
        var next: [String: UsageForecast] = [:]
        let now = Date.now
        for snapshot in snapshots {
            for window in snapshot.windows {
                let matching = history.filter {
                    $0.provider == snapshot.provider && $0.windowID == window.id
                }
                if let forecast = ForecastEngine.forecast(samples: matching, current: window, now: now),
                   forecast.confidence != .low
                {
                    next["\(snapshot.provider.rawValue).\(window.id)"] = forecast
                }
            }
        }
        forecasts = next
    }

    private func scheduleRefreshLoop() {
        refreshLoop?.cancel()
        let interval = settings.refreshInterval
        refreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await self?.refresh()
            }
        }
    }

    private func restartRefreshLoopIfNeeded(oldValue: AppSettings) {
        if hasStarted, settings.refreshInterval != oldValue.refreshInterval {
            scheduleRefreshLoop()
        }

        if settings.notificationsEnabled, !oldValue.notificationsEnabled {
            Task { [weak self] in
                await self?.authorizeAndEnableNotifications()
            }
        }
    }

    private func authorizeAndEnableNotifications() async {
        guard !isRequestingNotificationAuthorization else { return }
        isRequestingNotificationAuthorization = true
        defer { isRequestingNotificationAuthorization = false }

        do {
            let authorized = try await notificationService.requestAuthorization()
            guard settings.notificationsEnabled else { return }
            guard authorized else {
                settings.notificationsEnabled = false
                globalError = "Quota notifications are disabled in System Settings."
                return
            }
            await deliverQuotaNotificationsIfEnabled()
        } catch {
            guard settings.notificationsEnabled else { return }
            settings.notificationsEnabled = false
            globalError = "Quota notification permission could not be requested: \(error.localizedDescription)"
        }
    }

    private func deliverQuotaNotificationsIfEnabled() async {
        guard settings.notificationsEnabled else { return }
        do {
            _ = try await notificationService.deliverAlerts(
                for: snapshots,
                thresholdPercent: settings.warningThreshold
            )
        } catch {
            globalError = "Quota notification could not be delivered: \(error.localizedDescription)"
        }
    }
}

private enum LocalDataError: LocalizedError {
    case busy

    var errorDescription: String? {
        "Wait for the current refresh to finish, then clear local data again."
    }
}

extension [ProviderUsageSnapshot] {
    /// Cards carrying real numbers first, so the menu panel does not have to be scrolled past
    /// providers that have nothing to report. The fixed provider order breaks ties inside each
    /// group, which keeps the list from reshuffling on every refresh.
    fileprivate func sortedForDisplay() -> Self {
        sorted {
            ($0.displayRank, $0.provider.sortIndex) < ($1.displayRank, $1.provider.sortIndex)
        }
    }
}

extension ProviderUsageSnapshot {
    fileprivate var displayRank: Int {
        switch status {
        case .live: 0
        case .cached: 1
        // A provider that broke is still one the user set up, and the failure is worth seeing
        // before the ones that were never connected at all.
        case .error: 2
        case .unavailable: 3
        case .authRequired: 4
        }
    }
}

extension ProviderID {
    fileprivate var sortIndex: Int {
        switch self {
        case .openAI: 0
        case .anthropic: 1
        case .kimi: 2
        case .hermes: 3
        case .openRouter: 4
        case .deepSeek: 5
        case .vercelAIGateway: 6
        case .elevenLabs: 7
        case .stripe: 8
        case .twilio: 9
        case .brightData: 10
        case .xai: 11
        }
    }
}
