import Foundation

public struct UsageSample: Codable, Hashable, Sendable {
    public let provider: ProviderID
    public let windowID: String
    public let recordedAt: Date
    public let usedFraction: Double
    public let resetsAt: Date?

    public init(
        provider: ProviderID,
        windowID: String,
        recordedAt: Date,
        usedFraction: Double,
        resetsAt: Date?
    ) {
        self.provider = provider
        self.windowID = windowID
        self.recordedAt = recordedAt
        self.usedFraction = usedFraction
        self.resetsAt = resetsAt
    }
}

public actor UsageHistoryStore {
    private let fileURL: URL
    private let retention: TimeInterval
    private var samples: [UsageSample]?

    public init(fileURL: URL? = nil, retentionDays: Int = 90) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        retention = TimeInterval(retentionDays * 24 * 60 * 60)
    }

    public func record(_ snapshot: ProviderUsageSnapshot) throws {
        guard snapshot.status == .live else { return }
        var current = try loadAll()
        let additions = snapshot.windows.map {
            UsageSample(
                provider: snapshot.provider,
                windowID: $0.id,
                recordedAt: snapshot.fetchedAt,
                usedFraction: $0.clampedUsedFraction,
                resetsAt: $0.resetsAt
            )
        }

        current.append(contentsOf: additions)
        let cutoff = snapshot.fetchedAt.addingTimeInterval(-retention)
        current.removeAll { $0.recordedAt < cutoff }
        if current.count > 20_000 {
            current.removeFirst(current.count - 20_000)
        }
        samples = current
        try persist(current)
    }

    public func recent(
        provider: ProviderID,
        windowID: String,
        since: Date
    ) throws -> [UsageSample] {
        try loadAll()
            .filter {
                $0.provider == provider && $0.windowID == windowID && $0.recordedAt >= since
            }
            .sorted { $0.recordedAt < $1.recordedAt }
    }

    public func all() throws -> [UsageSample] {
        try loadAll()
    }

    public func clear() throws {
        try SecureLocalFileWriter.removeItemIfPresent(at: fileURL)
        samples = []
    }

    private func loadAll() throws -> [UsageSample] {
        if let samples { return samples }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            samples = []
            return []
        }
        try SecureLocalFileWriter.hardenExistingFile(at: fileURL)
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([UsageSample].self, from: data)
        samples = decoded
        return decoded
    }

    private func persist(_ samples: [UsageSample]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(samples)
        try SecureLocalFileWriter.write(data, to: fileURL)
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("QuotaGlance", isDirectory: true)
            .appendingPathComponent("usage-history.json")
    }
}
