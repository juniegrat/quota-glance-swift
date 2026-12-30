import AppKit
import QuotaCore
import SwiftUI

struct MenuContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            header

            Divider()

            ScrollView {
                // Not `LazyVStack`: the row count is capped at the provider count, so laziness
                // buys nothing, and a lazy stack reports no ideal height until it materializes
                // rows — exactly the wrong answer for the self-sizing ScrollView below.
                VStack(spacing: 10) {
                    if model.enabledSnapshots.isEmpty {
                        ContentUnavailableView(
                            "No usage yet",
                            systemImage: "gauge.with.dots.needle.0percent",
                            description: Text("Connect a provider in Settings, then refresh.")
                        )
                        .frame(height: 220)
                    } else {
                        ForEach(model.enabledSnapshots) { snapshot in
                            ProviderCard(snapshot: snapshot, compact: true)
                        }
                    }
                }
                .padding(12)
            }
            // A MenuBarExtra window sizes itself to its content, so it proposes nil height, and a
            // ScrollView answers that with zero — the whole middle of the panel collapses to
            // nothing, header and footer only, however many cards are inside. `minHeight` is what
            // gives it an answer. (`fixedSize` also answers, with the full content height, but the
            // window then grows past its own chrome and the cards draw over the header.)
            .frame(minHeight: 400, maxHeight: 510)

            Divider()
            footer
        }
        .frame(width: 392)
        .background(.regularMaterial)
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: "gauge.with.dots.needle.50percent")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 2) {
                Text("QuotaGlance")
                    .font(.headline)
                Text(refreshDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()

            Button {
                Task { await model.refresh() }
            } label: {
                if model.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .help("Refresh now")
            .keyboardShortcut("r", modifiers: .command)
            .disabled(model.isRefreshing)
        }
        .padding(12)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Dashboard", systemImage: "rectangle.3.group") {
                openWindow(id: "dashboard")
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.borderless)

            Spacer()

            Button("Settings", systemImage: "gearshape") {
                openSettings()
                NSApplication.shared.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.borderless)

            Menu {
                Button("Quit QuotaGlance", systemImage: "power") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .font(.callout)
        .padding(12)
    }

    private var refreshDescription: String {
        if model.isRefreshing { return "Refreshing usage…" }
        guard let date = model.lastRefreshAttempt else { return "Waiting for first refresh" }
        return "Updated \(date.formatted(.relative(presentation: .named)))"
    }
}
