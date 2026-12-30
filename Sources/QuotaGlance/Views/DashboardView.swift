import Charts
import QuotaCore
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var destination: DashboardDestination? = .overview

    var body: some View {
        NavigationSplitView {
            List(selection: $destination) {
                Label("Overview", systemImage: "rectangle.3.group")
                    .tag(DashboardDestination.overview)

                Section("Providers") {
                    ForEach(ProviderID.allCases) { provider in
                        Label(provider.displayName, systemImage: QuotaTheme.symbol(for: provider))
                            .tag(DashboardDestination.provider(provider))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    overviewHeader

                    if let error = model.globalError {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                            .textSelection(.enabled)
                    }

                    ForEach(visibleSnapshots) { snapshot in
                        ProviderCard(snapshot: snapshot)
                    }

                    historySection
                }
                .padding(24)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(resolvedDestination.navigationTitle)
            .toolbar {
                ToolbarItem {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { await model.refresh() }
                    }
                    .disabled(model.isRefreshing)
                }
            }
        }
    }

    private var overviewHeader: some View {
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(headerTitle)
                    .font(.largeTitle.bold())
                Text(headerSubtitle)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            Spacer()

            if let remaining = visibleSnapshots.compactMap(\.remainingPercent).min() {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Lowest runway")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(remaining)%")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(QuotaTheme.usageColor(remainingPercent: remaining))
                }
            }
        }
    }

    @ViewBuilder
    private var historySection: some View {
        let recent = model.history.filter {
            $0.recordedAt > Date.now.addingTimeInterval(-7 * 86_400)
                && resolvedDestination.includes($0.provider)
        }
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Seven-day activity")
                    .font(.title2.bold())
                Chart(recent, id: \.self) { sample in
                    LineMark(
                        x: .value("Time", sample.recordedAt),
                        y: .value("Used", sample.usedFraction)
                    )
                    .foregroundStyle(by: .value("Provider", sample.provider.displayName))
                    .interpolationMethod(.monotone)
                }
                .chartYScale(domain: 0 ... 1)
                .chartYAxis {
                    AxisMarks(values: [0, 0.25, 0.5, 0.75, 1]) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let fraction = value.as(Double.self) {
                                Text(fraction, format: .percent.precision(.fractionLength(0)))
                            }
                        }
                    }
                }
                .frame(height: 220)
            }
            .padding(18)
            .background(QuotaTheme.secondaryBackground, in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private var visibleSnapshots: [ProviderUsageSnapshot] {
        switch resolvedDestination {
        case .overview:
            model.enabledSnapshots
        case let .provider(provider):
            model.enabledSnapshots.filter { $0.provider == provider }
        }
    }

    private var headerTitle: String {
        switch resolvedDestination {
        case .overview: "AI quota, without the guesswork."
        case let .provider(provider): "\(provider.displayName) usage"
        }
    }

    private var headerSubtitle: String {
        switch resolvedDestination {
        case .overview: "Live limits, reset windows, spend, and runway across your providers."
        case .provider: "Limits, resets, spend, runway, and recent activity from the selected provider."
        }
    }

    private var resolvedDestination: DashboardDestination {
        destination ?? .overview
    }
}

private enum DashboardDestination: Hashable {
    case overview
    case provider(ProviderID)

    var navigationTitle: String {
        switch self {
        case .overview: "Usage overview"
        case let .provider(provider): provider.displayName
        }
    }

    func includes(_ provider: ProviderID) -> Bool {
        switch self {
        case .overview: true
        case let .provider(selected): selected == provider
        }
    }
}
