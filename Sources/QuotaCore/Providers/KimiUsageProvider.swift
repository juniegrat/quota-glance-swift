import Foundation

public struct KimiUsageProvider: UsageProvider, Sendable {
    public let id = ProviderID.kimi

    private let membershipEndpoint: URL
    private let balanceEndpoint: URL

    public init(
        membershipEndpoint: URL = URL(string: "https://api.kimi.com/coding/v1/usages")!,
        balanceEndpoint: URL = URL(string: "https://api.moonshot.ai/v1/users/me/balance")!
    ) {
        self.membershipEndpoint = membershipEndpoint
        self.balanceEndpoint = balanceEndpoint
    }

    public func fetch(context: ProviderContext) async -> ProviderUsageSnapshot {
        let membershipCredential: ProviderCredential?
        do {
            if let explicit = try await context.credentials.read(.kimiAccessToken) {
                membershipCredential = ProviderCredential(accessToken: explicit)
            } else if context.configuration.authenticationMode == .automatic {
                membershipCredential = try await context.localCredentials.resolve(for: .kimi)
            } else {
                membershipCredential = nil
            }
        } catch {
            return .unavailable(
                provider: .kimi,
                status: .error,
                message: error.localizedDescription,
                at: context.now
            )
        }

        if let membershipCredential, membershipCredential.isExpired(relativeTo: context.now) {
            return .unavailable(
                provider: .kimi,
                status: .authRequired,
                message: "The Kimi Code CLI session has expired. Run Kimi /login or save a Kimi Code key.",
                at: context.now
            )
        }

        let platformKey = try? await context.credentials.read(.kimiAPIKey)
        guard membershipCredential != nil || platformKey != nil else {
            return .unavailable(
                provider: .kimi,
                status: .authRequired,
                message: "Save a Kimi Code key, or sign in with the Kimi Code CLI.",
                at: context.now
            )
        }

        var membership: KimiMembershipData?
        var balance: KimiPlatformBalance?
        var errors: [String] = []

        await withTaskGroup(of: KimiPartialResult.self) { group in
            if let membershipCredential {
                group.addTask {
                    do {
                        let value = try await fetchMembership(
                            credential: membershipCredential,
                            endpoint: membershipEndpoint,
                            http: context.http,
                            now: context.now
                        )
                        return .membership(value)
                    } catch {
                        return .failure(error.localizedDescription)
                    }
                }
            }
            if let platformKey {
                group.addTask {
                    do {
                        let value = try await fetchBalance(
                            apiKey: platformKey,
                            endpoint: balanceEndpoint,
                            http: context.http
                        )
                        return .balance(value)
                    } catch {
                        return .failure(error.localizedDescription)
                    }
                }
            }

            for await result in group {
                switch result {
                case let .membership(value): membership = value
                case let .balance(value): balance = value
                case let .failure(message): errors.append(message)
                }
            }
        }

        guard membership != nil || balance != nil else {
            let message = errors.first ?? "Kimi usage is unavailable."
            let status: SnapshotStatus = message.localizedCaseInsensitiveContains("auth")
                || message.localizedCaseInsensitiveContains("credential") ? .authRequired : .error
            return .unavailable(provider: .kimi, status: status, message: message, at: context.now)
        }

        var metrics = membership?.metrics ?? []
        if let balance {
            metrics.append(contentsOf: balance.metrics)
        }
        let message = errors.isEmpty ? membership?.message : "Partial refresh: \(errors.joined(separator: " "))"
        let source: SnapshotSource = membershipCredential == nil ? .apiKey
            : context.configuration.authenticationMode == .automatic ? .localSession : .apiKey

        return ProviderUsageSnapshot(
            provider: .kimi,
            fetchedAt: context.now,
            source: source,
            plan: membership?.plan ?? (balance == nil ? nil : "Moonshot API"),
            windows: membership?.windows ?? [],
            spend: membership?.monthlySpend,
            credits: membership?.boosterCredits,
            metrics: metrics,
            message: message
        )
    }

    private func fetchMembership(
        credential: ProviderCredential,
        endpoint: URL,
        http: any HTTPClient,
        now: Date
    ) async throws -> KimiMembershipData {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.data(for: request)
        try ProviderResponseValidator.validate(response, data: data)
        return try KimiUsageParser.parseMembership(data, now: now)
    }

    private func fetchBalance(
        apiKey: String,
        endpoint: URL,
        http: any HTTPClient
    ) async throws -> KimiPlatformBalance {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.data(for: request)
        try ProviderResponseValidator.validate(response, data: data)
        return try KimiUsageParser.parseBalance(data)
    }
}

private enum KimiPartialResult: Sendable {
    case membership(KimiMembershipData)
    case balance(KimiPlatformBalance)
    case failure(String)
}

struct KimiMembershipData: Sendable, Equatable {
    let plan: String?
    let windows: [UsageWindow]
    let monthlySpend: MoneyAmount?
    let boosterCredits: CreditBalance?
    let metrics: [ProviderMetric]
    let message: String?
}

struct KimiPlatformBalance: Sendable, Equatable {
    let metrics: [ProviderMetric]
}

enum KimiUsageParser {
    static func parseMembership(_ data: Data, now: Date) throws -> KimiMembershipData {
        let root: JSONValue
        do {
            root = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw UsageProviderError.invalidResponse("Kimi returned usage data in an unsupported format.")
        }

        var windows: [UsageWindow] = []
        if let summary = root.value(at: ["usage"]), let window = parseWindow(summary, index: 0, now: now, fallbackTitle: "Weekly quota") {
            windows.append(window)
        }
        if let limits = root.value(at: ["limits"])?.arrayValue {
            for (index, item) in limits.enumerated() {
                if let window = parseWindow(item, index: index + 1, now: now, fallbackTitle: nil) {
                    windows.append(window)
                }
            }
        }

        var seen: Set<String> = []
        windows = windows.filter { seen.insert($0.id).inserted }

        let wallet = root.value(at: ["boosterWallet"])
        let boosterCredits = parseBoosterCredits(wallet)
        let monthlySpend = parseCentsMoney(
            wallet?.value(at: ["monthlyUsed", "priceInCents"]),
            currency: wallet?.string(at: ["monthlyUsed", "currency"]) ?? "USD"
        )

        var metrics: [ProviderMetric] = []
        let capEnabled = wallet?.bool(at: ["monthlyChargeLimitEnabled"]) ?? false
        if capEnabled, let cap = parseCentsMoney(
            wallet?.value(at: ["monthlyChargeLimit", "priceInCents"]),
            currency: wallet?.string(at: ["monthlyChargeLimit", "currency"]) ?? "USD"
        ) {
            metrics.append(
                ProviderMetric(
                    id: "extra-usage-cap",
                    title: "Extra Usage cap",
                    value: .money(cap),
                    detail: "Monthly safety limit for Kimi Extra Usage."
                )
            )
        } else if wallet != nil {
            metrics.append(
                ProviderMetric(
                    id: "extra-usage-cap",
                    title: "Extra Usage cap",
                    value: .text("Uncapped"),
                    detail: "No monthly Extra Usage cap is enabled."
                )
            )
        }

        let plan = root.firstString(at: [
            ["plan", "name"], ["membership", "name"], ["subscription", "name"], ["planName"],
        ]) ?? (windows.isEmpty ? nil : "Kimi Code")

        let message: String? = windows.isEmpty
            ? "Kimi responded, but no membership quota windows were present."
            : nil
        return KimiMembershipData(
            plan: plan,
            windows: windows,
            monthlySpend: monthlySpend,
            boosterCredits: boosterCredits,
            metrics: metrics,
            message: message
        )
    }

    static func parseBalance(_ data: Data) throws -> KimiPlatformBalance {
        let root: JSONValue
        do {
            root = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw UsageProviderError.invalidResponse("Moonshot returned balance data in an unsupported format.")
        }

        if let status = root.bool(at: ["status"]), !status {
            let message = root.firstString(at: [["message"], ["error"], ["scode"]])
                ?? "Moonshot rejected the balance request."
            throw UsageProviderError.invalidResponse(message)
        }
        let value = root.value(at: ["data"]) ?? root
        let fields: [(String, String, String)] = [
            ("api-available", "API balance", "available_balance"),
            ("api-voucher", "Voucher balance", "voucher_balance"),
            ("api-cash", "Cash balance", "cash_balance"),
        ]
        let metrics = fields.compactMap { id, title, field -> ProviderMetric? in
            guard let decimal = decimal(value.value(at: [field])) else { return nil }
            return ProviderMetric(
                id: id,
                title: title,
                value: .money(MoneyAmount(amount: decimal, currencyCode: "USD")),
                detail: "Moonshot Open Platform balance."
            )
        }
        guard !metrics.isEmpty else {
            throw UsageProviderError.invalidResponse("Moonshot returned no recognizable balances.")
        }
        return KimiPlatformBalance(metrics: metrics)
    }

    private static func parseWindow(
        _ item: JSONValue,
        index: Int,
        now: Date,
        fallbackTitle: String?
    ) -> UsageWindow? {
        let detail = item.value(at: ["detail"]) ?? item
        guard let limit = decimal(detail.value(at: ["limit"])), limit > 0 else { return nil }
        let used: Decimal
        if let direct = decimal(detail.value(at: ["used"])) {
            used = direct
        } else if let remaining = decimal(detail.value(at: ["remaining"])) {
            used = limit - remaining
        } else {
            return nil
        }

        let window = item.value(at: ["window"])
        let duration = windowDuration(window)
        let title = item.firstString(at: [["name"], ["title"], ["scope"]])
            ?? detail.firstString(at: [["name"], ["title"], ["scope"]])
            ?? duration.map(formatDuration)
            ?? fallbackTitle
            ?? "Usage window"

        let reset = parseReset(detail, now: now) ?? parseReset(item, now: now)
        let fraction = NSDecimalNumber(decimal: used / limit).doubleValue
        let stable = title.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let id = stable.isEmpty ? "limit-\(index)" : stable
        return UsageWindow(
            id: id,
            title: title,
            usedFraction: fraction,
            resetsAt: reset,
            durationSeconds: duration,
            detail: "\(used) of \(limit) quota units used"
        )
    }

    private static func parseReset(_ value: JSONValue, now: Date) -> Date? {
        for path in [["resetAt"], ["reset_at"], ["resetTime"], ["reset_time"]] {
            if let date = FlexibleDateParser.date(from: value.value(at: path), relativeTo: now) {
                return date
            }
        }
        for path in [["resetIn"], ["reset_in"], ["ttl"]] {
            if let duration = FlexibleDateParser.duration(from: value.value(at: path)) {
                return now.addingTimeInterval(duration)
            }
        }
        return nil
    }

    private static func windowDuration(_ value: JSONValue?) -> TimeInterval? {
        guard let value, let duration = value.double(at: ["duration"]) else { return nil }
        let unit = value.string(at: ["timeUnit"])?.uppercased()
            ?? value.string(at: ["time_unit"])?.uppercased()
            ?? "TIME_UNIT_SECOND"
        let multiplier: TimeInterval
        if unit.contains("MILLISECOND") { multiplier = 0.001 }
        else if unit.contains("MINUTE") { multiplier = 60 }
        else if unit.contains("HOUR") { multiplier = 3600 }
        else if unit.contains("DAY") { multiplier = 86_400 }
        else { multiplier = 1 }
        return duration * multiplier
    }

    private static func formatDuration(_ seconds: TimeInterval) -> String {
        if seconds >= 86_400, seconds.truncatingRemainder(dividingBy: 86_400) == 0 {
            return "\(Int(seconds / 86_400))-day window"
        }
        if seconds >= 3600, seconds.truncatingRemainder(dividingBy: 3600) == 0 {
            return "\(Int(seconds / 3600))-hour window"
        }
        if seconds >= 60, seconds.truncatingRemainder(dividingBy: 60) == 0 {
            return "\(Int(seconds / 60))-minute window"
        }
        return "Usage window"
    }

    private static func parseBoosterCredits(_ wallet: JSONValue?) -> CreditBalance? {
        guard let wallet, let amountLeft = decimal(wallet.value(at: ["balance", "amountLeft"])) else {
            return nil
        }
        let currency = wallet.string(at: ["monthlyChargeLimit", "currency"]) ?? "USD"
        let majorUnits = amountLeft / Decimal(100_000_000)
        return CreditBalance(amount: majorUnits, currencyCode: currency)
    }

    private static func parseCentsMoney(_ value: JSONValue?, currency: String) -> MoneyAmount? {
        guard let cents = decimal(value) else { return nil }
        return MoneyAmount(amount: cents / 100, currencyCode: currency)
    }

    private static func decimal(_ value: JSONValue?) -> Decimal? {
        guard let raw = value?.stringValue else { return nil }
        return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
    }
}
