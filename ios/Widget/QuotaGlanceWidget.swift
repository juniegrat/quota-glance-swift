import QuotaCore
import SwiftUI
import WidgetKit

@main
struct QuotaGlanceWidgetBundle: WidgetBundle {
    var body: some Widget {
        QuotaGlanceWidget()
    }
}

struct QuotaGlanceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "QuotaGlanceBalances", provider: SnapshotTimelineProvider()) { entry in
            WidgetContentView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Balances")
        .description("Your API credit balances at a glance.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshots: [ProviderUsageSnapshot]
}

/// The widget never calls a provider — it re-reads whatever the app last wrote and asks to be
/// refreshed later. The app also pushes a reload after every successful fetch, so this interval is
/// only the fallback for a phone that has not opened the app in a while.
struct SnapshotTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: .now, snapshots: [])
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        completion(SnapshotEntry(date: .now, snapshots: SharedSnapshotStore.read()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let entry = SnapshotEntry(date: .now, snapshots: SharedSnapshotStore.read())
        completion(Timeline(entries: [entry], policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

private struct WidgetContentView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    /// Closest to running out first.
    ///
    /// A balance and a percentage are not comparable numbers, so they rank as groups rather than
    /// interleaved: a quota window with less than a quarter left outranks any balance, then
    /// balances ascending, then the roomier windows. Sorting them on one axis — the old code gave
    /// every window-only provider `greatestFiniteMagnitude` — buried a 3%-left quota under a
    /// healthy $50 balance, which is the opposite of what this widget is for.
    private var ranked: [ProviderUsageSnapshot] {
        entry.snapshots
            .compactMap { snapshot -> (snapshot: ProviderUsageSnapshot, group: Int, value: Double)? in
                if let percent = snapshot.remainingPercent, percent < 25 {
                    return (snapshot, 0, Double(percent))
                }
                if let amount = snapshot.credits?.amount {
                    return (snapshot, 1, (amount as NSDecimalNumber).doubleValue)
                }
                if let percent = snapshot.remainingPercent {
                    return (snapshot, 2, Double(percent))
                }
                return nil
            }
            .sorted { ($0.group, $0.value) < ($1.group, $1.value) }
            .map(\.snapshot)
    }

    var body: some View {
        if ranked.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("QuotaGlance")
                    .font(.caption.weight(.semibold))
                Text("Open the app and add an API key.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 9) {
                ForEach(ranked.prefix(family == .systemSmall ? 2 : 4)) { snapshot in
                    WidgetRow(snapshot: snapshot, valueFont: family == .systemSmall ? .headline : .title3)
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct WidgetRow: View {
    let snapshot: ProviderUsageSnapshot
    let valueFont: Font

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(snapshot.provider.displayName)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let value {
                Text(value)
                    .font(valueFont)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    // On a tinted or clear Home Screen the whole widget renders white; accenting
                    // only the number keeps a readable hierarchy against the provider name.
                    .widgetAccentable()
            }
        }
    }

    private var value: String? {
        if let credits = snapshot.credits, credits.amount != nil {
            return credits.formatted
        }
        if let window = snapshot.mostConstrainedWindow {
            return "\(window.remainingPercent)% left"
        }
        return nil
    }
}
