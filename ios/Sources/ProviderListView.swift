import QuotaCore
import SwiftUI

struct ProviderListView: View {
    @Environment(MobileModel.self) private var model
    @State private var showingSettings = false

    var body: some View {
        NavigationStack {
            List {
                if model.visibleProviders.isEmpty {
                    ContentUnavailableView {
                        Label("No providers yet", systemImage: "key")
                    } description: {
                        Text("Add an API key to start reading balances on this device.")
                    } actions: {
                        Button("Add a key") { showingSettings = true }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    ForEach(model.visibleProviders) { provider in
                        Section {
                            ProviderRow(provider: provider, snapshot: model.snapshots[provider])
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("QuotaGlance")
            .refreshable { await model.refresh() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { showingSettings = true }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let lastRefresh = model.lastRefresh {
                    Text("Updated \(lastRefresh.formatted(.relative(presentation: .named)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(.bar)
                }
            }
            .sheet(isPresented: $showingSettings) {
                MobileSettingsView()
            }
        }
    }
}

private struct ProviderRow: View {
    let provider: ProviderID
    let snapshot: ProviderUsageSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 11) {
                ProviderMark(provider: provider)
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.displayName)
                        .font(.headline)
                    Text(snapshot?.plan ?? provider.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                StatusPill(status: snapshot?.status)
            }

            if let credits = snapshot?.credits {
                LabeledContent("Balance") {
                    Text(credits.formatted)
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                }
            }

            ForEach(snapshot?.windows ?? []) { window in
                WindowBar(window: window)
            }

            ForEach(snapshot?.metrics ?? []) { metric in
                LabeledContent(metric.title) {
                    Text(metric.value.formatted)
                        .monospacedDigit()
                }
                .font(.subheadline)
            }

            if let message = snapshot?.message {
                Label(message, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct WindowBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let window: UsageWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(window.title)
                    .font(.subheadline)
                Spacer()
                Text("\(window.remainingPercent)% left")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            ProgressView(value: window.clampedUsedFraction)
                .tint(MobileTheme.usageColor(remainingPercent: window.remainingPercent))
            if let resetsAt = window.resetsAt {
                Text("Resets \(resetsAt.formatted(.relative(presentation: .named)))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        // A refresh should read as the bar moving, not as a jump cut. Reduce Motion turns it off
        // rather than substituting a cross-fade: the value itself is what is moving.
        .animation(reduceMotion ? nil : .smooth, value: window.clampedUsedFraction)
        // Otherwise VoiceOver reads the title, the percentage, the bar, and the reset date as four
        // unrelated stops.
        .accessibilityElement(children: .combine)
    }
}

private struct StatusPill: View {
    let status: SnapshotStatus?

    var body: some View {
        Text(label)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private var label: String {
        switch status {
        case .live: "Live"
        case .cached: "Cached"
        case .authRequired: "Add key"
        case .unavailable: "Unavailable"
        case .error: "Error"
        case nil: "Loading"
        }
    }

    private var color: Color {
        switch status {
        case .live: .green
        case .cached: .secondary
        case .authRequired: .orange
        case .error: .red
        default: .secondary
        }
    }
}
