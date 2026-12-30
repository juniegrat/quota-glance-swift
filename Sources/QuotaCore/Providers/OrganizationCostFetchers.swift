import Foundation

enum OrganizationCostFetchers {
    static func openAI(
        adminKey: String,
        http: any HTTPClient,
        now: Date
    ) async throws -> MoneyAmount {
        let range = monthRange(containing: now)
        var page: String?
        var visitedPages: Set<String> = []
        var totals: [String: Decimal] = [:]

        for _ in 0 ..< 20 {
            var components = URLComponents(string: "https://api.openai.com/v1/organization/costs")!
            var items = [
                URLQueryItem(name: "start_time", value: String(Int(range.start.timeIntervalSince1970))),
                URLQueryItem(name: "end_time", value: String(Int(now.timeIntervalSince1970))),
                URLQueryItem(name: "bucket_width", value: "1d"),
                URLQueryItem(name: "limit", value: "31"),
                URLQueryItem(name: "group_by", value: "line_item"),
            ]
            if let page { items.append(URLQueryItem(name: "page", value: page)) }
            components.queryItems = items
            guard let url = components.url else {
                throw UsageProviderError.invalidResponse("Could not construct the OpenAI costs request.")
            }

            var request = URLRequest(url: url)
            request.setValue("Bearer \(adminKey)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await http.data(for: request)
            try ProviderResponseValidator.validate(response, data: data)
            let root = try decode(data, provider: "OpenAI")

            for bucket in root.value(at: ["data"])?.arrayValue ?? [] {
                for result in bucket.value(at: ["results"])?.arrayValue ?? [] {
                    guard let amount = decimal(result.value(at: ["amount", "value"])) else { continue }
                    let currency = result.string(at: ["amount", "currency"])?.uppercased() ?? "USD"
                    totals[currency, default: 0] += amount
                }
            }

            let hasMore = root.bool(at: ["has_more"]) ?? false
            guard hasMore, let next = root.string(at: ["next_page"]), !next.isEmpty else { break }
            guard visitedPages.insert(next).inserted else {
                throw UsageProviderError.invalidResponse("OpenAI repeated a costs pagination cursor.")
            }
            page = next
        }

        guard let selected = preferredTotal(totals) else {
            return MoneyAmount(amount: 0, currencyCode: "USD")
        }
        return MoneyAmount(amount: selected.value, currencyCode: selected.currency)
    }

    static func anthropic(
        adminKey: String,
        http: any HTTPClient,
        now: Date
    ) async throws -> MoneyAmount {
        let range = monthRange(containing: now)
        var page: String?
        var visitedPages: Set<String> = []
        var totals: [String: Decimal] = [:]
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        for _ in 0 ..< 20 {
            var components = URLComponents(string: "https://api.anthropic.com/v1/organizations/cost_report")!
            var items = [
                URLQueryItem(name: "starting_at", value: formatter.string(from: range.start)),
                URLQueryItem(name: "ending_at", value: formatter.string(from: now)),
                URLQueryItem(name: "bucket_width", value: "1d"),
                URLQueryItem(name: "limit", value: "31"),
            ]
            if let page { items.append(URLQueryItem(name: "page", value: page)) }
            components.queryItems = items
            guard let url = components.url else {
                throw UsageProviderError.invalidResponse("Could not construct the Anthropic costs request.")
            }

            var request = URLRequest(url: url)
            request.setValue(adminKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await http.data(for: request)
            try ProviderResponseValidator.validate(response, data: data)
            let root = try decode(data, provider: "Anthropic")

            for bucket in root.value(at: ["data"])?.arrayValue ?? [] {
                let results = bucket.value(at: ["results"])?.arrayValue ?? [bucket]
                for result in results {
                    guard let minorUnits = decimal(result.value(at: ["amount"])) else { continue }
                    let currency = result.string(at: ["currency"])?.uppercased() ?? "USD"
                    totals[currency, default: 0] += minorUnits / 100
                }
            }

            let hasMore = root.bool(at: ["has_more"]) ?? false
            guard hasMore, let next = root.string(at: ["next_page"]), !next.isEmpty else { break }
            guard visitedPages.insert(next).inserted else {
                throw UsageProviderError.invalidResponse("Anthropic repeated a costs pagination cursor.")
            }
            page = next
        }

        guard let selected = preferredTotal(totals) else {
            return MoneyAmount(amount: 0, currencyCode: "USD")
        }
        return MoneyAmount(amount: selected.value, currencyCode: selected.currency)
    }

    /// `GET https://api.openai.com/v1/dashboard/billing/credit_grants` →
    /// `{ "total_granted", "total_used", "total_available", "grants": { "data": [{ "expires_at" }] } }`
    ///
    /// OpenAI publishes no supported endpoint for the platform credit balance — this dashboard
    /// route is what the Console itself calls, and it is undocumented. It is read with a plain API
    /// key, never the Admin key, and every caller treats a failure here as "no balance to show"
    /// rather than as a provider outage, so the card keeps working the day OpenAI retires it.
    static func openAICreditGrants(
        apiKey: String,
        http: any HTTPClient
    ) async throws -> CreditGrantSummary {
        let url = URL(string: "https://api.openai.com/v1/dashboard/billing/credit_grants")!
        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await http.data(for: request)
        try ProviderResponseValidator.validate(response, data: data)
        let root = try decode(data, provider: "OpenAI")

        guard let available = root.decimal(at: ["total_available"]) else {
            throw UsageProviderError.invalidResponse(
                "OpenAI returned no recognizable credit-grant fields."
            )
        }

        return CreditGrantSummary(
            available: available,
            granted: root.decimal(at: ["total_granted"]),
            used: root.decimal(at: ["total_used"]),
            // Grants expire independently; the soonest is the one worth warning about.
            nextExpiry: (root.value(at: ["grants", "data"])?.arrayValue ?? [])
                .compactMap { FlexibleDateParser.date(from: $0.value(at: ["expires_at"])) }
                .min()
        )
    }

    private static func decode(_ data: Data, provider: String) throws -> JSONValue {
        do {
            return try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw UsageProviderError.invalidResponse("\(provider) returned cost data in an unsupported format.")
        }
    }

    private static func decimal(_ value: JSONValue?) -> Decimal? {
        guard let raw = value?.stringValue else { return nil }
        return Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func monthRange(containing date: Date) -> DateInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.dateInterval(of: .month, for: date)
            ?? DateInterval(start: date.addingTimeInterval(-30 * 86_400), end: date)
    }

    private static func preferredTotal(_ totals: [String: Decimal]) -> (currency: String, value: Decimal)? {
        if let usd = totals["USD"] { return ("USD", usd) }
        guard let first = totals.sorted(by: { $0.key < $1.key }).first else { return nil }
        return (first.key, first.value)
    }
}

/// A provider's prepaid API credit, read from a balance endpoint rather than a usage report.
struct CreditGrantSummary: Sendable {
    let available: Decimal
    let granted: Decimal?
    let used: Decimal?
    let nextExpiry: Date?
}
