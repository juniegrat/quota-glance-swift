import Foundation

public actor SnapshotCache {
    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
    }

    public func load() throws -> [ProviderUsageSnapshot] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        try SecureLocalFileWriter.hardenExistingFile(at: fileURL)
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([ProviderUsageSnapshot].self, from: data)
        let sanitized = decoded.compactMap(Self.persistableSnapshot)
        if sanitized != decoded {
            // Immediately migrate caches written by older versions so sensitive display text
            // does not remain on disk until the next successful provider refresh.
            try save(sanitized)
        }
        return sanitized
    }

    public func save(_ snapshots: [ProviderUsageSnapshot]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshots.compactMap(Self.persistableSnapshot))
        try SecureLocalFileWriter.write(data, to: fileURL)
    }

    public func clear() throws {
        try SecureLocalFileWriter.removeItemIfPresent(at: fileURL)
    }

    private static func persistableSnapshot(
        _ snapshot: ProviderUsageSnapshot
    ) -> ProviderUsageSnapshot? {
        guard snapshot.status == .live else { return nil }

        let windows = snapshot.windows.map {
            UsageWindow(
                id: $0.id,
                title: $0.title,
                usedFraction: $0.usedFraction,
                resetsAt: $0.resetsAt,
                durationSeconds: $0.durationSeconds,
                detail: nil
            )
        }
        let metrics = snapshot.metrics.compactMap { metric -> ProviderMetric? in
            switch metric.value {
            case .text:
                return nil
            case .money, .number:
                return ProviderMetric(
                    id: metric.id,
                    title: metric.title,
                    value: metric.value,
                    detail: nil
                )
            }
        }

        return ProviderUsageSnapshot(
            provider: snapshot.provider,
            fetchedAt: snapshot.fetchedAt,
            source: snapshot.source,
            status: .live,
            plan: nil,
            accountLabel: nil,
            windows: windows,
            spend: snapshot.spend,
            credits: snapshot.credits,
            metrics: metrics,
            message: nil
        )
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent("QuotaGlance", isDirectory: true)
            .appendingPathComponent("latest-snapshots.json")
    }
}
