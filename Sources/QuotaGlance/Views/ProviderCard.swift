import QuotaCore
import SwiftUI

struct ProviderCard: View {
    @Environment(AppModel.self) private var model

    let snapshot: ProviderUsageSnapshot
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            header

            if snapshot.windows.isEmpty {
                emptyState
            } else {
                ForEach(snapshot.windows) { window in
                    UsageWindowRow(
                        provider: snapshot.provider,
                        window: window,
                        forecast: model.forecast(provider: snapshot.provider, windowID: window.id),
                        compact: compact
                    )
                }
            }

            if snapshot.spend != nil || snapshot.credits != nil || !snapshot.metrics.isEmpty {
                Divider()
                balances
            }

            if let message = snapshot.message, !snapshot.windows.isEmpty {
                Label(message, systemImage: messageSymbol)
                    .font(.caption)
                    .foregroundStyle(messageColor)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityLabel("Provider note: \(message)")
            }
        }
        .padding(compact ? 12 : 16)
        .background(QuotaTheme.secondaryBackground.opacity(0.72), in: RoundedRectangle(cornerRadius: compact ? 14 : 18))
        .overlay {
            RoundedRectangle(cornerRadius: compact ? 14 : 18)
                .strokeBorder(QuotaTheme.separator.opacity(0.55))
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 10) {
            ProviderMark(provider: snapshot.provider, size: compact ? 28 : 34)

            VStack(alignment: .leading, spacing: 1) {
                Text(snapshot.provider.displayName)
                    .font(compact ? .headline : .title3.weight(.semibold))
                HStack(spacing: 5) {
                    if let plan = snapshot.plan {
                        Text(plan)
                        Text("·")
                    }
                    Text(sourceLabel)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(statusLabel)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }

    private var emptyState: some View {
        HStack(spacing: 9) {
            Image(systemName: statusSymbol)
                .foregroundStyle(statusColor)
            Text(snapshot.message ?? "Usage is not available for this account.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var balances: some View {
        HStack(spacing: 18) {
            if let spend = snapshot.spend {
                metric(label: "This month", value: spend.formatted)
            }
            if let credits = snapshot.credits {
                metric(label: "Credits", value: credits.formatted)
            }
            ForEach(snapshot.metrics) { item in
                metric(label: item.title, value: item.value.formatted)
                    .help(item.detail ?? "")
            }
            Spacer()
        }
    }

    private func metric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .textSelection(.enabled)
        }
    }

    private var statusColor: Color {
        switch snapshot.status {
        case .live: .green
        case .cached: .orange
        case .authRequired: .orange
        case .unavailable: .secondary
        case .error: .red
        }
    }

    private var statusSymbol: String {
        switch snapshot.status {
        case .live: "checkmark.circle.fill"
        case .cached: "clock.arrow.circlepath"
        case .authRequired: "key.fill"
        case .unavailable: "questionmark.circle"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    private var statusLabel: String {
        switch snapshot.status {
        case .live: "Live"
        case .cached: "Cached"
        case .authRequired: "Sign in"
        case .unavailable: "Unavailable"
        case .error: "Error"
        }
    }

    private var sourceLabel: String {
        switch snapshot.status {
        case .authRequired: "Not connected"
        case .unavailable: "Unavailable"
        case .error: "Refresh failed"
        case .live, .cached: snapshot.source.label
        }
    }

    private var messageColor: Color {
        switch snapshot.status {
        case .live, .unavailable: .secondary
        case .cached, .authRequired: .orange
        case .error: .red
        }
    }

    private var messageSymbol: String {
        snapshot.status == .live ? "info.circle.fill" : statusSymbol
    }
}

private struct UsageWindowRow: View {
    let provider: ProviderID
    let window: UsageWindow
    let forecast: UsageForecast?
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.title)
                    .font(compact ? .callout.weight(.medium) : .body.weight(.medium))
                Spacer()
                Text("\(window.remainingPercent)% left")
                    .font(compact ? .callout.weight(.semibold) : .body.weight(.semibold))
                    .monospacedDigit()
            }

            UsageBar(
                usedFraction: window.clampedUsedFraction,
                color: QuotaTheme.usageColor(remainingPercent: window.remainingPercent)
            )

            HStack {
                Text("\(window.usedPercent)% used")
                Spacer()
                if let reset = window.resetsAt {
                    Text(reset.relativeResetDescription())
                        .help(reset.formatted(date: .abbreviated, time: .standard))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()

            if let forecast {
                ForecastRow(forecast: forecast, compact: compact)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityDescription)
        .accessibilityHint(forecastAccessibilityHint)
    }

    private var accessibilityDescription: String {
        var parts = [
            provider.displayName,
            window.title,
            "\(window.usedPercent) percent used",
            "\(window.remainingPercent) percent remaining",
        ]
        if let reset = window.resetsAt {
            parts.append(reset.relativeResetDescription())
        }
        if let forecast {
            parts.append("at this pace, may run out \(forecast.exhaustionAt.formatted(.relative(presentation: .named)))")
        }
        return parts.joined(separator: ", ")
    }

    private var forecastAccessibilityHint: String {
        guard let forecast else { return "" }
        return "\(forecast.confidence.displayName) confidence forecast based on \(forecast.samplesUsed) samples."
    }
}

private struct ForecastRow: View {
    let forecast: UsageForecast
    let compact: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "chart.line.downtrend.xyaxis")
                .foregroundStyle(indicatorColor)
                .accessibilityHidden(true)

            Text("At this pace, may run out \(forecast.exhaustionAt.formatted(.relative(presentation: .named)))")
                .foregroundStyle(.secondary)

            Spacer(minLength: 6)

            if !compact {
                Text("\(forecast.confidence.displayName) confidence")
                    .foregroundStyle(.tertiary)
            }
        }
        .font(.caption)
        .monospacedDigit()
        .help(helpText)
    }

    private var indicatorColor: Color {
        forecast.exhaustionAt.timeIntervalSinceNow < 60 * 60 ? .red : .orange
    }

    private var helpText: String {
        "\(forecast.confidence.displayName) confidence based on \(forecast.samplesUsed) samples. Estimated exhaustion: \(forecast.exhaustionAt.formatted(date: .abbreviated, time: .standard))."
    }
}

private extension UsageForecast.Confidence {
    var displayName: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }
}
