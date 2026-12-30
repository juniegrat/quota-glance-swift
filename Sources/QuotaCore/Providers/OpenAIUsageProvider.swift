import Darwin
import Foundation

public struct OpenAIUsageProvider: UsageProvider, Sendable {
    public let id = ProviderID.openAI

    private let executableResolver: CodexExecutableResolver
    private let timeoutSeconds: TimeInterval

    public init(
        executableResolver: CodexExecutableResolver = CodexExecutableResolver(),
        timeoutSeconds: TimeInterval = 12
    ) {
        self.executableResolver = executableResolver
        self.timeoutSeconds = timeoutSeconds
    }

    public func fetch(context: ProviderContext) async -> ProviderUsageSnapshot {
        // Prepaid platform credit is a wholly separate wallet from the ChatGPT plan's own credits,
        // so it is fetched independently and attached to whatever the Codex path managed to read —
        // including a failed one, where the balance is often the only number left to show.
        let platformKey = try? await context.credentials.read(.openAIAPIKey)
        async let platformMetrics = Self.platformCreditMetrics(apiKey: platformKey, http: context.http)
        let snapshot = await codexAndCostSnapshot(context: context)
        return await snapshot.appending(metrics: platformMetrics)
    }

    private func codexAndCostSnapshot(context: ProviderContext) async -> ProviderUsageSnapshot {
        let adminKey = try? await context.credentials.read(.openAIAdminKey)
        do {
            guard let executableURL = executableResolver.resolve() else {
                throw CodexAppServerError.localQuotaUnavailable
            }
            let raw = try await CodexAppServerTransport.fetch(
                executableURL: executableURL,
                timeoutSeconds: timeoutSeconds
            )
            let parsed = try OpenAIUsageParser.parse(raw, fetchedAt: context.now)
            guard let adminKey else { return parsed }
            do {
                let spend = try await OrganizationCostFetchers.openAI(
                    adminKey: adminKey,
                    http: context.http,
                    now: context.now
                )
                return parsed.replacing(spend: spend)
            } catch {
                return parsed.replacing(message: "API costs unavailable: \(error.localizedDescription)")
            }
        } catch let error as CodexAppServerError {
            if let adminKey,
               let spend = try? await OrganizationCostFetchers.openAI(
                   adminKey: adminKey,
                   http: context.http,
                   now: context.now
               )
            {
                return ProviderUsageSnapshot(
                    provider: .openAI,
                    fetchedAt: context.now,
                    source: .adminAPI,
                    plan: "API Organization",
                    spend: spend,
                    message: error.localizedDescription
                )
            }
            return .unavailable(
                provider: .openAI,
                status: error.isAuthenticationError ? .authRequired : .error,
                message: error.localizedDescription,
                at: context.now
            )
        } catch {
            if let adminKey,
               let spend = try? await OrganizationCostFetchers.openAI(
                   adminKey: adminKey,
                   http: context.http,
                   now: context.now
               )
            {
                return ProviderUsageSnapshot(
                    provider: .openAI,
                    fetchedAt: context.now,
                    source: .adminAPI,
                    plan: "API Organization",
                    spend: spend,
                    message: "Codex quota unavailable: \(error.localizedDescription)"
                )
            }
            return .unavailable(
                provider: .openAI,
                status: .error,
                message: "Codex usage could not be refreshed: \(error.localizedDescription)",
                at: context.now
            )
        }
    }

    /// Reads prepaid platform credit, and stays silent when it cannot.
    ///
    /// The endpoint behind this is undocumented, so a failure here is never allowed to turn a
    /// working Codex card into an error one — it simply contributes no metrics.
    private static func platformCreditMetrics(
        apiKey: String?,
        http: any HTTPClient
    ) async -> [ProviderMetric] {
        guard
            let apiKey, !apiKey.isEmpty,
            let summary = try? await OrganizationCostFetchers.openAICreditGrants(
                apiKey: apiKey,
                http: http
            )
        else {
            return []
        }

        var detail = "Prepaid API credit, separate from the ChatGPT plan."
        if let expiry = summary.nextExpiry {
            detail += " Soonest grant expires \(expiry.formatted(date: .abbreviated, time: .omitted))."
        }

        var metrics = [
            ProviderMetric(
                id: "openai-platform-credit",
                title: "API credit balance",
                value: .money(MoneyAmount(amount: summary.available)),
                detail: detail
            ),
        ]
        if let granted = summary.granted, let used = summary.used {
            metrics.append(
                ProviderMetric(
                    id: "openai-platform-credit-used",
                    title: "API credit used",
                    value: .money(MoneyAmount(amount: used)),
                    detail: "Of \(MoneyAmount(amount: granted).formatted) granted."
                )
            )
        }
        return metrics
    }
}

private extension ProviderUsageSnapshot {
    func appending(metrics extra: [ProviderMetric]) -> Self {
        guard !extra.isEmpty else { return self }
        return Self(
            provider: provider,
            fetchedAt: fetchedAt,
            source: source,
            status: status,
            plan: plan,
            accountLabel: accountLabel,
            windows: windows,
            spend: spend,
            credits: credits,
            metrics: metrics + extra,
            message: message
        )
    }

    func replacing(spend: MoneyAmount? = nil, message: String? = nil) -> Self {
        Self(
            provider: provider,
            fetchedAt: fetchedAt,
            source: source,
            status: status,
            plan: plan,
            accountLabel: accountLabel,
            windows: windows,
            spend: spend ?? self.spend,
            credits: credits,
            metrics: metrics,
            message: message ?? self.message
        )
    }
}

public struct CodexExecutableResolver: Sendable {
    private let overridePath: String?
    private let homeDirectory: URL

    public init(
        overridePath: String? = ProcessInfo.processInfo.environment["QUOTAGLANCE_CODEX_PATH"],
        homeDirectory: URL = .userHomeDirectory
    ) {
        self.overridePath = overridePath
        self.homeDirectory = homeDirectory
    }

    public func resolve() -> URL? {
        let candidates: [URL] = [
            overridePath.map(URL.init(fileURLWithPath:)),
            URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex"),
            homeDirectory.appendingPathComponent(".local/bin/codex"),
        ].compactMap { $0 }

        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

struct CodexAppServerPayload: Sendable {
    let account: JSONValue?
    let rateLimits: JSONValue
}

// The Codex app-server is reached by spawning a subprocess, which exists only on macOS. On iOS
// the transport is a stub: OpenAI still reports organization cost from an Admin key, but personal
// Codex quota lives in a CLI session on the Mac and cannot be read from a sandboxed device.
#if os(macOS)

private enum CodexAppServerTransport {
    static func fetch(
        executableURL: URL,
        timeoutSeconds: TimeInterval
    ) async throws -> CodexAppServerPayload {
        try await Task.detached(priority: .utility) {
            try blockingFetch(
                executableURL: executableURL,
                timeoutSeconds: max(0.1, timeoutSeconds)
            )
        }.value
    }

    private static func blockingFetch(
        executableURL: URL,
        timeoutSeconds: TimeInterval
    ) throws -> CodexAppServerPayload {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let errorOutput = Pipe()

        process.executableURL = executableURL
        process.arguments = ["-s", "read-only", "-a", "untrusted", "app-server"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errorOutput

        do {
            try process.run()
        } catch {
            throw CodexAppServerError.launchFailed(error.localizedDescription)
        }

        defer {
            stopAndReap(
                process,
                input: input.fileHandleForWriting,
                output: output.fileHandleForReading,
                errorOutput: errorOutput.fileHandleForReading
            )
        }

        try write(
            [
                "method": "initialize",
                "id": 0,
                "params": [
                    "clientInfo": [
                        "name": "quota_glance",
                        "title": "QuotaGlance",
                        "version": "0.1.0",
                    ],
                ],
            ],
            to: input.fileHandleForWriting
        )

        let outputFD = output.fileHandleForReading.fileDescriptor
        let errorFD = errorOutput.fileHandleForReading.fileDescriptor
        setNonBlocking(outputFD)
        setNonBlocking(errorFD)

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var outputBuffer = Data()
        var errorBuffer = Data()
        var account: JSONValue?
        var rateLimits: JSONValue?
        var didReceiveAccount = false
        var didInitialize = false

        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw CodexAppServerError.timeout(seconds: timeoutSeconds)
            }

            var descriptors = [
                pollfd(fd: outputFD, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0),
                pollfd(fd: errorFD, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0),
            ]
            let waitMilliseconds = Int32(min(remaining * 1_000, Double(Int32.max)).rounded(.up))
            let pollResult = descriptors.withUnsafeMutableBufferPointer { buffer in
                Darwin.poll(buffer.baseAddress, nfds_t(buffer.count), waitMilliseconds)
            }

            if pollResult == 0 {
                throw CodexAppServerError.timeout(seconds: timeoutSeconds)
            }
            if pollResult < 0 {
                if errno == EINTR { continue }
                throw CodexAppServerError.protocolFailure(String(cString: strerror(errno)))
            }

            if descriptors[1].revents & Int16(POLLIN) != 0 {
                readAvailable(from: errorFD, into: &errorBuffer, limit: 2_048)
            }

            if descriptors[0].revents & Int16(POLLIN) != 0 {
                let bytesRead = readAvailable(from: outputFD, into: &outputBuffer, limit: 1_048_577)
                if outputBuffer.count > 1_048_576 {
                    throw CodexAppServerError.oversizedResponse
                }

                while let newline = outputBuffer.firstIndex(of: 0x0A) {
                    let line = Data(outputBuffer[..<newline])
                    outputBuffer.removeSubrange(...newline)
                    guard !line.isEmpty else { continue }

                    let message: JSONValue
                    do {
                        message = try JSONDecoder().decode(JSONValue.self, from: line)
                    } catch {
                        continue // Notifications may evolve; ignore lines we cannot decode.
                    }

                    let id = message.value(at: ["id"])?.doubleValue.map(Int.init)
                    if let rpcError = message.value(at: ["error"])?.objectValue {
                        // account/usage/read is intentionally not requested; every request here is required.
                        let code = rpcError["code"]?.doubleValue.map(Int.init)
                        let text = rpcError["message"]?.stringValue ?? "Unknown Codex app-server error"
                        throw CodexAppServerError.rpc(code: code, message: text)
                    }

                    switch id {
                    case 0 where !didInitialize:
                        didInitialize = true
                        try write(["method": "initialized", "params": [:]], to: input.fileHandleForWriting)
                        try write(
                            ["method": "account/read", "id": 1, "params": ["refreshToken": false]],
                            to: input.fileHandleForWriting
                        )
                        try write(
                            ["method": "account/rateLimits/read", "id": 2, "params": [:]],
                            to: input.fileHandleForWriting
                        )
                    case 1:
                        didReceiveAccount = true
                        account = message.value(at: ["result"])
                    case 2:
                        rateLimits = message.value(at: ["result"])
                    default:
                        break
                    }

                    if didReceiveAccount, let rateLimits {
                        return CodexAppServerPayload(account: account, rateLimits: rateLimits)
                    }
                }

                if bytesRead == 0, descriptors[0].revents & Int16(POLLHUP) != 0 {
                    throw closedError(stderr: errorBuffer)
                }
            }

            if descriptors[0].revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0,
               descriptors[0].revents & Int16(POLLIN) == 0
            {
                readAvailable(from: errorFD, into: &errorBuffer, limit: 2_048)
                throw closedError(stderr: errorBuffer)
            }
        }
    }

    private static func write(_ object: [String: Any], to handle: FileHandle) throws {
        var data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        data.append(0x0A)
        try handle.write(contentsOf: data)
    }

    @discardableResult
    private static func readAvailable(from descriptor: Int32, into data: inout Data, limit: Int) -> Int {
        var total = 0
        var buffer = [UInt8](repeating: 0, count: 8_192)

        while data.count < limit {
            let desired = min(buffer.count, limit - data.count)
            let count = buffer.withUnsafeMutableBytes { bytes in
                Darwin.read(descriptor, bytes.baseAddress, desired)
            }
            if count > 0 {
                data.append(buffer, count: count)
                total += count
                continue
            }
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN || errno == EWOULDBLOCK { break }
            break
        }
        return total
    }

    private static func setNonBlocking(_ descriptor: Int32) {
        let flags = fcntl(descriptor, F_GETFL)
        if flags >= 0 {
            _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private static func closedError(stderr: Data) -> CodexAppServerError {
        let summary = String(data: stderr.prefix(2_048), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .closedUnexpectedlyWithMessage(summary?.isEmpty == false ? summary : nil)
    }

    private static func stopAndReap(
        _ process: Process,
        input: FileHandle,
        output: FileHandle,
        errorOutput: FileHandle
    ) {
        try? input.close()
        if process.isRunning {
            process.terminate()
            for _ in 0..<20 where process.isRunning {
                usleep(10_000)
            }
            if process.isRunning {
                Darwin.kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
        try? output.close()
        try? errorOutput.close()
    }
}

#else

private enum CodexAppServerTransport {
    static func fetch(
        executableURL: URL,
        timeoutSeconds: TimeInterval
    ) async throws -> CodexAppServerPayload {
        throw CodexAppServerError.unsupportedPlatform
    }
}

#endif

enum OpenAIUsageParser {
    static func parse(_ payload: CodexAppServerPayload, fetchedAt: Date) throws -> ProviderUsageSnapshot {
        let account = payload.account?.value(at: ["account"])
        let rateLimitRoot = payload.rateLimits.value(at: ["rateLimits"]) ?? payload.rateLimits

        var windows: [UsageWindow] = []
        appendWindows(from: rateLimitRoot, prefix: "codex", titleQualifier: nil, into: &windows)

        if let byID = payload.rateLimits.value(at: ["rateLimitsByLimitId"])?.objectValue {
            for (limitID, value) in byID.sorted(by: { $0.key < $1.key }) {
                appendWindows(
                    from: value,
                    prefix: limitID,
                    titleQualifier: "Additional",
                    into: &windows
                )
            }
        }

        var seen: Set<String> = []
        windows = windows.filter { seen.insert($0.id).inserted }
        guard !windows.isEmpty else {
            let accountType = account?.string(at: ["type"])
            if accountType == nil {
                throw CodexAppServerError.notAuthenticated
            }
            throw CodexAppServerError.noRateLimits
        }

        let creditsValue = rateLimitRoot.value(at: ["credits"])
        let credits: CreditBalance?
        if let creditsValue {
            let unlimited = creditsValue.bool(at: ["unlimited"]) ?? false
            let amount = creditsValue.string(at: ["balance"]).flatMap {
                Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX"))
            }
            credits = CreditBalance(amount: amount, currencyCode: "USD", isUnlimited: unlimited)
        } else {
            credits = nil
        }

        let plan = rateLimitRoot.string(at: ["planType"])
            ?? account?.string(at: ["planType"])
            ?? account?.string(at: ["plan_type"])
        let email = account?.string(at: ["email"])
        let reached = rateLimitRoot.string(at: ["rateLimitReachedType"])
        let spendControlReached = rateLimitRoot.bool(at: ["spendControlReached"]) ?? false
        let message: String?
        if spendControlReached {
            message = "Your Codex spend control has been reached."
        } else if let reached, !reached.isEmpty {
            message = "Limit reached: \(reached.replacingOccurrences(of: "_", with: " "))."
        } else {
            message = nil
        }

        return ProviderUsageSnapshot(
            provider: .openAI,
            fetchedAt: fetchedAt,
            source: .officialCLI,
            plan: plan?.replacingOccurrences(of: "_", with: " ").capitalized,
            accountLabel: email,
            windows: windows,
            credits: credits,
            message: message
        )
    }

    private static func appendWindows(
        from root: JSONValue,
        prefix: String,
        titleQualifier: String?,
        into windows: inout [UsageWindow]
    ) {
        for key in ["primary", "secondary"] {
            guard let value = root.value(at: [key]) else { continue }
            guard let usedPercent = value.firstDouble(at: [["usedPercent"], ["used_percent"]]) else { continue }
            let durationMinutes = value.firstDouble(at: [
                ["windowDurationMins"], ["window_duration_mins"], ["windowMinutes"],
            ])
            let reset = FlexibleDateParser.date(from: value.value(at: ["resetsAt"]) ?? value.value(at: ["resets_at"]))
            let title: String
            let durationSeconds: TimeInterval?
            if let durationMinutes {
                durationSeconds = durationMinutes * 60
                switch Int(durationMinutes.rounded()) {
                case 300: title = "5-hour window"
                case 10_080: title = "Weekly"
                default: title = formatDuration(minutes: durationMinutes)
                }
            } else {
                durationSeconds = nil
                title = key.capitalized
            }
            let durationID = durationMinutes.map { String(Int($0.rounded())) } ?? key
            let displayTitle = titleQualifier.map { "\(title) · \($0)" } ?? title
            windows.append(
                UsageWindow(
                    id: "\(prefix)-\(durationID)",
                    title: displayTitle,
                    usedFraction: usedPercent / 100,
                    resetsAt: reset,
                    durationSeconds: durationSeconds
                )
            )
        }
    }

    private static func formatDuration(minutes: Double) -> String {
        if minutes >= 1440, minutes.truncatingRemainder(dividingBy: 1440) == 0 {
            return "\(Int(minutes / 1440))-day window"
        }
        if minutes >= 60, minutes.truncatingRemainder(dividingBy: 60) == 0 {
            return "\(Int(minutes / 60))-hour window"
        }
        return "\(Int(minutes))-minute window"
    }
}

private enum CodexAppServerError: LocalizedError, Sendable {
    case executableNotFound
    case unsupportedPlatform
    case launchFailed(String)

    /// Why personal Codex quota could not be read on the platform this build is running on.
    static var localQuotaUnavailable: Self {
        #if os(macOS)
        .executableNotFound
        #else
        .unsupportedPlatform
        #endif
    }
    case notAuthenticated
    case noRateLimits
    case timeout(seconds: TimeInterval)
    case oversizedResponse
    case rpc(code: Int?, message: String)
    case protocolFailure(String)
    case closedUnexpectedly
    case closedUnexpectedlyWithMessage(String?)

    var isAuthenticationError: Bool {
        switch self {
        case .notAuthenticated: true
        case let .rpc(_, message):
            message.localizedCaseInsensitiveContains("auth")
                || message.localizedCaseInsensitiveContains("login")
        default: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .executableNotFound:
            "Codex was not found. Install Codex or the ChatGPT app, then refresh."
        case .unsupportedPlatform:
            "Codex quota is read from a CLI session on your Mac. This device shows API balances only."
        case let .launchFailed(reason):
            "Codex could not be launched: \(reason)"
        case .notAuthenticated:
            "Sign in to Codex, then refresh."
        case .noRateLimits:
            "Codex is signed in, but this account did not return subscription limits."
        case let .timeout(seconds):
            "Codex did not respond within \(seconds.formatted(.number.precision(.fractionLength(0...1)))) seconds."
        case .oversizedResponse:
            "Codex returned an unexpectedly large response."
        case let .rpc(code, message):
            code.map { "Codex error \($0): \(message)" } ?? "Codex error: \(message)"
        case let .protocolFailure(reason):
            "Codex communication failed: \(reason)"
        case .closedUnexpectedly:
            "Codex closed before returning usage."
        case let .closedUnexpectedlyWithMessage(message):
            message.map { "Codex closed before returning usage: \($0)" }
                ?? "Codex closed before returning usage."
        }
    }
}
