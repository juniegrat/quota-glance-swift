import Foundation

public struct UsageForecast: Codable, Hashable, Sendable {
    public enum Confidence: String, Codable, Sendable {
        case low
        case medium
        case high
    }

    public let exhaustionAt: Date
    public let confidence: Confidence
    public let samplesUsed: Int
    public let fractionPerHour: Double

    public init(
        exhaustionAt: Date,
        confidence: Confidence,
        samplesUsed: Int,
        fractionPerHour: Double
    ) {
        self.exhaustionAt = exhaustionAt
        self.confidence = confidence
        self.samplesUsed = samplesUsed
        self.fractionPerHour = fractionPerHour
    }
}

public enum ForecastEngine {
    public static func forecast(
        samples: [UsageSample],
        current: UsageWindow,
        now: Date
    ) -> UsageForecast? {
        let cycleSamples = samples
            .filter { sample in
                guard sample.usedFraction >= 0, sample.usedFraction <= 1 else { return false }
                if let reset = current.resetsAt, let sampleReset = sample.resetsAt {
                    return abs(reset.timeIntervalSince(sampleReset)) < 60
                }
                return true
            }
            .sorted { $0.recordedAt < $1.recordedAt }

        guard cycleSamples.count >= 2, let first = cycleSamples.first, let last = cycleSamples.last else {
            return nil
        }
        let elapsed = last.recordedAt.timeIntervalSince(first.recordedAt)
        guard elapsed >= 5 * 60 else { return nil }

        let delta = last.usedFraction - first.usedFraction
        guard delta > 0.001 else { return nil }
        let fractionPerSecond = delta / elapsed
        let secondsRemaining = current.remainingFraction / fractionPerSecond
        guard secondsRemaining.isFinite, secondsRemaining > 0 else { return nil }

        let exhaustionAt = now.addingTimeInterval(secondsRemaining)
        if let reset = current.resetsAt, exhaustionAt >= reset {
            return nil
        }

        let confidence: UsageForecast.Confidence
        if cycleSamples.count >= 12, elapsed >= 2 * 60 * 60 {
            confidence = .high
        } else if cycleSamples.count >= 5, elapsed >= 30 * 60 {
            confidence = .medium
        } else {
            confidence = .low
        }

        return UsageForecast(
            exhaustionAt: exhaustionAt,
            confidence: confidence,
            samplesUsed: cycleSamples.count,
            fractionPerHour: fractionPerSecond * 3600
        )
    }
}
