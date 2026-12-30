import Foundation
import Observation
import QuotaCore
import WidgetKit

/// The iOS app's state.
///
/// It is deliberately much smaller than the Mac app's `AppModel`: there is no history, no
/// notification scheduling, and no local CLI integration, because a sandboxed device can only ever
/// reach a provider over HTTPS.
@MainActor
@Observable
final class MobileModel {
    private(set) var snapshots: [ProviderID: ProviderUsageSnapshot] = [:]
    private(set) var storedCredentials: Set<CredentialKey> = []
    private(set) var lastRefresh: Date?

    private let providers: [ProviderID: any UsageProvider]
    private let credentials: KeychainCredentialStore
    private let localCredentials: any LocalCredentialResolving
    private let http: any HTTPClient
    private let cache: SnapshotCache
    private var hasStarted = false
    private var refreshChain: Task<Void, Never>?

    init(
        credentials: KeychainCredentialStore = KeychainCredentialStore(),
        http: any HTTPClient = URLSessionHTTPClient(),
        cache: SnapshotCache = SnapshotCache()
    ) {
        let all: [any UsageProvider] = [
            OpenAIUsageProvider(),
            AnthropicUsageProvider(),
            KimiUsageProvider(),
        ] + BalanceProviderCatalog.providers()
        providers = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        self.credentials = credentials
        localCredentials = LocalCredentialResolver()
        self.http = http
        self.cache = cache
    }

    /// Providers worth showing on this device.
    ///
    /// Key-only providers always appear so they can be configured. The three that also read a Mac
    /// CLI session appear only once a key has been saved, otherwise the list would be padded with
    /// cards that can never resolve on iOS.
    var visibleProviders: [ProviderID] {
        ProviderID.allCases.enumerated()
            .filter { _, provider in
                provider.worksWithAPIKeyAlone
                    || provider.credentialFields.contains { storedCredentials.contains($0.key) }
            }
            // Cards with real numbers first, as on the Mac. The phone list runs well past one
            // screen, so the ones worth a glance must not sit below the fold.
            .sorted { ($0.element.displayRank(in: snapshots), $0.offset) < ($1.element.displayRank(in: snapshots), $1.offset) }
            .map(\.element)
    }

    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        await reloadStoredCredentials()
        if let cached = try? await cache.load() {
            for snapshot in cached {
                snapshots[snapshot.provider] = snapshot.cached()
            }
        }
        await refresh()
    }

    /// Refreshes every visible provider, one pass at a time.
    ///
    /// Passes queue rather than drop. Dropping was wrong: `saveCredential` refreshes so the new
    /// key's card fills in, and if a pass was already running that refresh returned immediately,
    /// leaving the card empty until the next manual pull.
    ///
    /// ponytail: strict chaining, so N rapid pulls run N passes. Coalesce the trailing ones only
    /// if that ever shows up as real traffic.
    func refresh() async {
        let previous = refreshChain
        let task = Task { @MainActor in
            await previous?.value
            await self.performRefresh()
        }
        refreshChain = task
        await task.value
    }

    private func performRefresh() async {
        let targets = visibleProviders.compactMap { providers[$0] }
        let credentials = credentials
        let localCredentials = localCredentials
        let http = http

        let fresh = await withTaskGroup(of: ProviderUsageSnapshot.self) { group in
            for provider in targets {
                group.addTask {
                    await provider.fetch(
                        context: ProviderContext(
                            configuration: ProviderConfiguration(provider: provider.id),
                            credentials: credentials,
                            localCredentials: localCredentials,
                            http: http
                        )
                    )
                }
            }
            var collected: [ProviderUsageSnapshot] = []
            for await snapshot in group {
                collected.append(snapshot)
            }
            return collected
        }

        for snapshot in fresh {
            // A failed refresh must not erase a good reading; keep showing the last one as cached.
            if snapshot.status == .error, let previous = snapshots[snapshot.provider], previous.status == .live {
                snapshots[snapshot.provider] = previous.cached(message: snapshot.message)
            } else {
                snapshots[snapshot.provider] = snapshot
            }
        }
        lastRefresh = .now
        try? await cache.save(fresh.filter { $0.status == .live })

        // Hand the widget the merged view, not just this round's results, so a provider that
        // failed to refresh keeps its last good number on the home screen.
        let shared = visibleProviders.compactMap { snapshots[$0] }
        SharedSnapshotStore.write(shared)
        WidgetCenter.shared.reloadAllTimelines()
    }

    func hasCredential(_ key: CredentialKey) -> Bool {
        storedCredentials.contains(key)
    }

    func saveCredential(_ value: String, for key: CredentialKey) async throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try await credentials.write(trimmed, for: key)
        await reloadStoredCredentials()
        await refresh()
    }

    func deleteCredential(_ key: CredentialKey) async throws {
        try await credentials.delete(key)
        snapshots[key.provider] = nil
        await reloadStoredCredentials()
        await refresh()
    }

    private func reloadStoredCredentials() async {
        var found: Set<CredentialKey> = []
        for key in CredentialKey.allCases {
            if let value = try? await credentials.read(key), !value.isEmpty {
                found.insert(key)
            }
        }
        storedCredentials = found
    }
}

private extension ProviderID {
    /// Ordering shared with the Mac app: live numbers first, never-connected last. Providers not
    /// yet fetched keep the declared order, so the list does not jump around during first load.
    func displayRank(in snapshots: [ProviderID: ProviderUsageSnapshot]) -> Int {
        switch snapshots[self]?.status {
        case .live: 0
        case .cached: 1
        // A provider that broke is one the user set up; that failure outranks the ones that were
        // never connected at all.
        case .error: 2
        case .unavailable: 3
        case .authRequired: 4
        case nil: 5
        }
    }
}
