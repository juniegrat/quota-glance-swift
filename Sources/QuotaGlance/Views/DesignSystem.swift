import AppKit
import QuotaCore
import SwiftUI

enum QuotaTheme {
    static let panelBackground = Color(nsColor: .windowBackgroundColor)
    static let secondaryBackground = Color(nsColor: .controlBackgroundColor)
    static let tertiaryBackground = Color(nsColor: .underPageBackgroundColor)
    static let separator = Color(nsColor: .separatorColor)
    static let secondaryText = Color(nsColor: .secondaryLabelColor)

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
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: QuotaTheme.symbol(for: provider))
            .font(.system(size: size * 0.43, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(QuotaTheme.color(for: provider).gradient, in: RoundedRectangle(cornerRadius: size * 0.3))
            .accessibilityHidden(true)
    }
}

struct UsageBar: View {
    let usedFraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.primary.opacity(0.09))
                Capsule()
                    .fill(color.gradient)
                    .frame(width: max(4, proxy.size.width * min(max(usedFraction, 0), 1)))
            }
        }
        .frame(height: 7)
        .accessibilityHidden(true)
    }
}

extension Date {
    func relativeResetDescription(relativeTo now: Date = .now) -> String {
        if self <= now { return "resetting now" }
        let duration = self.timeIntervalSince(now)
        if duration < 60 {
            return "resets in <1m"
        }
        if duration < 3600 {
            return "resets in \(Int(duration / 60))m"
        }
        if duration < 86_400 {
            let hours = Int(duration / 3600)
            let minutes = Int(duration.truncatingRemainder(dividingBy: 3600) / 60)
            return minutes > 0 ? "resets in \(hours)h \(minutes)m" : "resets in \(hours)h"
        }
        let days = Int(duration / 86_400)
        let hours = Int(duration.truncatingRemainder(dividingBy: 86_400) / 3600)
        return hours > 0 ? "resets in \(days)d \(hours)h" : "resets in \(days)d"
    }
}
