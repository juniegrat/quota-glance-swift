import QuotaCore
import SwiftUI

@main
struct QuotaGlanceMobileApp: App {
    @State private var model = AppEnvironment.model
    @Environment(\.scenePhase) private var scenePhase

    init() {
        BackgroundRefresh.register()
    }

    var body: some Scene {
        WindowGroup {
            ProviderListView()
                .environment(model)
                .task { await model.start() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { BackgroundRefresh.schedule() }
        }
    }
}

enum MobileTheme {
    static func color(for provider: ProviderID) -> Color {
        switch provider {
        case .openAI: Color(red: 0.10, green: 0.62, blue: 0.50)
        case .anthropic: Color(red: 0.83, green: 0.41, blue: 0.22)
        case .kimi: Color(red: 0.33, green: 0.42, blue: 0.96)
        case .hermes: Color(red: 0.16, green: 0.28, blue: 0.72)
        case .openRouter: Color(red: 0.42, green: 0.35, blue: 0.85)
        case .deepSeek: Color(red: 0.24, green: 0.47, blue: 0.90)
        case .vercelAIGateway: Color(red: 0.30, green: 0.30, blue: 0.34)
        case .elevenLabs: Color(red: 0.55, green: 0.24, blue: 0.72)
        case .stripe: Color(red: 0.39, green: 0.36, blue: 0.94)
        case .twilio: Color(red: 0.94, green: 0.13, blue: 0.24)
        case .brightData: Color(red: 0.20, green: 0.55, blue: 0.42)
        case .xai: Color(red: 0.12, green: 0.12, blue: 0.14)
        }
    }

    static func symbol(for provider: ProviderID) -> String {
        switch provider {
        case .openAI: "sparkles"
        case .anthropic: "brain.head.profile"
        case .kimi: "moon.stars.fill"
        case .hermes: "bolt.horizontal.circle.fill"
        case .openRouter: "arrow.triangle.branch"
        case .deepSeek: "water.waves"
        case .vercelAIGateway: "triangle.fill"
        case .elevenLabs: "waveform"
        case .stripe: "creditcard.fill"
        case .twilio: "phone.fill"
        case .brightData: "globe.americas.fill"
        case .xai: "x.circle.fill"
        }
    }

    static func usageColor(remainingPercent: Int) -> Color {
        switch remainingPercent {
        case ..<10: .red
        case ..<25: .orange
        default: .accentColor
        }
    }
}

struct ProviderMark: View {
    let provider: ProviderID
    var size: CGFloat = 34

    /// The badge sits next to `.headline` text, so it has to grow with it — a fixed 34pt square
    /// next to accessibility-sized type reads as a bug.
    @ScaledMetric(relativeTo: .headline) private var typeScale: CGFloat = 1

    var body: some View {
        let side = size * typeScale
        Image(systemName: MobileTheme.symbol(for: provider))
            .font(.system(size: side * 0.43, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .background(MobileTheme.color(for: provider).gradient, in: RoundedRectangle(cornerRadius: side * 0.3))
            .accessibilityHidden(true)
    }
}
