import Foundation

public struct ClaudeStatusLineSnapshot: Codable, Hashable, Sendable {
    public struct Limit: Codable, Hashable, Sendable {
        public let usedPercentage: Double
        public let resetsAt: Date?

        public init(usedPercentage: Double, resetsAt: Date?) {
            self.usedPercentage = usedPercentage
            self.resetsAt = resetsAt
        }
    }

    public let observedAt: Date
    public let fiveHour: Limit?
    public let sevenDay: Limit?
    public let sessionCostUSD: Decimal?

    public init(
        observedAt: Date,
        fiveHour: Limit?,
        sevenDay: Limit?,
        sessionCostUSD: Decimal?
    ) {
        self.observedAt = observedAt
        self.fiveHour = fiveHour
        self.sevenDay = sevenDay
        self.sessionCostUSD = sessionCostUSD
    }
}

public enum ClaudeStatusLineIngestor {
    public static func decode(_ data: Data, observedAt: Date = .now) throws -> ClaudeStatusLineSnapshot {
        let root: JSONValue
        do {
            root = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw UsageProviderError.invalidResponse("Claude Code sent an invalid status-line payload.")
        }

        return ClaudeStatusLineSnapshot(
            observedAt: observedAt,
            fiveHour: limit(root.value(at: ["rate_limits", "five_hour"])),
            sevenDay: limit(root.value(at: ["rate_limits", "seven_day"])),
            sessionCostUSD: decimal(root.value(at: ["cost", "total_cost_usd"]))
        )
    }

    private static func limit(_ value: JSONValue?) -> ClaudeStatusLineSnapshot.Limit? {
        guard let value, let used = value.double(at: ["used_percentage"]) else { return nil }
        return ClaudeStatusLineSnapshot.Limit(
            usedPercentage: used,
            resetsAt: FlexibleDateParser.date(from: value.value(at: ["resets_at"]))
        )
    }

    private static func decimal(_ value: JSONValue?) -> Decimal? {
        guard let raw = value?.stringValue else { return nil }
        return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
    }
}

public actor ClaudeStatusSnapshotStore {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
    }

    public func load() throws -> ClaudeStatusLineSnapshot? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        try SecureLocalFileWriter.hardenExistingFile(at: fileURL)
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ClaudeStatusLineSnapshot.self, from: data)
    }

    public func save(_ snapshot: ClaudeStatusLineSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try SecureLocalFileWriter.write(encoder.encode(snapshot), to: fileURL)
    }

    public func clear() throws {
        try SecureLocalFileWriter.removeItemIfPresent(at: fileURL)
    }

    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("QuotaGlance", isDirectory: true)
            .appendingPathComponent("claude-status.json")
    }
}

/// Whether Claude Code is currently configured to feed QuotaGlance's bridge.
///
/// Without this the provider could not tell two very different states apart — the bridge was never
/// connected, versus it is connected and Claude Code simply has not rendered a status line yet —
/// and told the user to go connect a bridge that was already wired up.
public enum ClaudeStatusBridgeWiring {
    /// The installed helper's file name, shared with the installer so the two cannot drift.
    public static let helperName = "quotaglance-claude-status"

    public static func isWired(settingsURL: URL = Self.defaultSettingsURL) -> Bool {
        guard
            let data = try? Data(contentsOf: settingsURL),
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let statusLine = root["statusLine"] as? [String: Any],
            let command = statusLine["command"] as? String
        else {
            return false
        }
        // Matched on the helper's name rather than a full path: the user may have moved
        // Application Support, and a chained command wraps the path in quotes.
        return command.contains(helperName)
    }

    public static var defaultSettingsURL: URL {
        URL.userHomeDirectory
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("settings.json")
    }
}

public struct AnthropicUsageProvider: UsageProvider, Sendable {
    public let id = ProviderID.anthropic
    private let statusStore: ClaudeStatusSnapshotStore
    private let staleAfter: TimeInterval

    public init(
        statusStore: ClaudeStatusSnapshotStore = ClaudeStatusSnapshotStore(),
        staleAfter: TimeInterval = 20 * 60
    ) {
        self.statusStore = statusStore
        self.staleAfter = staleAfter
    }

    static let bridgeNotConnected = "Connect the Claude Code status bridge in Settings to see personal quota."

    /// Claude Code runs a `statusLine` command only where it renders one — a terminal session. The
    /// desktop app shows its usage in its own UI and never invokes it, so a machine that only uses
    /// the app will sit here until `claude` is next run in a terminal.
    static let waitingForFirstRender = "Waiting for Claude Code to render a status line. Run claude in a terminal; the desktop app does not invoke status-line commands."

    public func fetch(context: ProviderContext) async -> ProviderUsageSnapshot {
        let adminKey = try? await context.credentials.read(.anthropicAdminKey)
        let organizationSpend: MoneyAmount?
        let costError: String?
        if let adminKey {
            do {
                organizationSpend = try await OrganizationCostFetchers.anthropic(
                    adminKey: adminKey,
                    http: context.http,
                    now: context.now
                )
                costError = nil
            } catch {
                organizationSpend = nil
                costError = error.localizedDescription
            }
        } else {
            organizationSpend = nil
            costError = nil
        }

        do {
            guard let snapshot = try await statusStore.load() else {
                let isWired = ClaudeStatusBridgeWiring.isWired()
                if let organizationSpend {
                    return ProviderUsageSnapshot(
                        provider: .anthropic,
                        fetchedAt: context.now,
                        source: .adminAPI,
                        plan: "API Organization",
                        spend: organizationSpend,
                        message: isWired ? Self.waitingForFirstRender : Self.bridgeNotConnected
                    )
                }
                return .unavailable(
                    provider: .anthropic,
                    // Wired means there is nothing for the user to connect — the card is waiting on
                    // Claude Code, not on them — so it must not read as an auth prompt.
                    status: isWired ? .unavailable : .authRequired,
                    message: isWired ? Self.waitingForFirstRender : Self.bridgeNotConnected,
                    at: context.now
                )
            }

            var windows: [UsageWindow] = []
            if let value = snapshot.fiveHour {
                windows.append(
                    UsageWindow(
                        id: "five-hour",
                        title: "5-hour window",
                        usedFraction: value.usedPercentage / 100,
                        resetsAt: value.resetsAt,
                        durationSeconds: 5 * 3600
                    )
                )
            }
            if let value = snapshot.sevenDay {
                windows.append(
                    UsageWindow(
                        id: "seven-day",
                        title: "Weekly",
                        usedFraction: value.usedPercentage / 100,
                        resetsAt: value.resetsAt,
                        durationSeconds: 7 * 86_400
                    )
                )
            }

            guard !windows.isEmpty else {
                return .unavailable(
                    provider: .anthropic,
                    status: .unavailable,
                    message: "Claude Code has not emitted quota data yet. It normally appears after the next Claude response.",
                    at: context.now
                )
            }

            let age = context.now.timeIntervalSince(snapshot.observedAt)
            let status: SnapshotStatus = age > staleAfter ? .cached : .live
            var message: String? = status == .cached
                ? "Claude quota was last observed \(relativeAge(age)) ago. It refreshes when Claude Code is active."
                : nil
            if let costError {
                message = [message, "API costs unavailable: \(costError)"].compactMap { $0 }.joined(separator: " ")
            }
            let sessionSpend = snapshot.sessionCostUSD.map { MoneyAmount(amount: $0, currencyCode: "USD") }
            var metrics: [ProviderMetric] = []
            if let sessionSpend, organizationSpend != nil {
                metrics.append(
                    ProviderMetric(
                        id: "session-cost",
                        title: "Claude session",
                        value: .money(sessionSpend),
                        detail: "Cost reported by the active Claude Code session."
                    )
                )
            }
            return ProviderUsageSnapshot(
                provider: .anthropic,
                fetchedAt: snapshot.observedAt,
                source: .statusLine,
                status: status,
                plan: "Claude Code",
                windows: windows,
                spend: organizationSpend ?? sessionSpend,
                metrics: metrics,
                message: message
            )
        } catch {
            return .unavailable(
                provider: .anthropic,
                status: .error,
                message: "Claude’s redacted status snapshot could not be read: \(error.localizedDescription)",
                at: context.now
            )
        }
    }

    private func relativeAge(_ age: TimeInterval) -> String {
        if age < 3600 { return "\(max(1, Int(age / 60)))m" }
        if age < 86_400 { return "\(Int(age / 3600))h" }
        return "\(Int(age / 86_400))d"
    }
}
