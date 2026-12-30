import QuotaCore
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SettingsSection = .providers

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $selection) { section in
                Label(section.title, systemImage: section.symbol)
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(155)
        } detail: {
            Group {
                switch selection {
                case .providers:
                    ProviderSettingsView()
                case .general:
                    GeneralSettingsView()
                case .privacy:
                    PrivacySettingsView()
                }
            }
            .padding(24)
        }
    }
}

private enum SettingsSection: String, CaseIterable, Identifiable {
    case providers
    case general
    case privacy

    var id: String { rawValue }

    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .providers: "point.3.connected.trianglepath.dotted"
        case .general: "gearshape"
        case .privacy: "hand.raised"
        }
    }
}

private struct ProviderSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                SettingsHeader(
                    title: "Providers",
                    subtitle: "Automatic mode reuses local CLI sign-ins. Manual secrets are stored only in Keychain."
                )

                ForEach(ProviderID.allCases) { provider in
                    ProviderConfigurationView(provider: provider)
                }
            }
        }
    }
}

private struct ProviderConfigurationView: View {
    @Environment(AppModel.self) private var model
    let provider: ProviderID
    @State private var credential = ""
    @State private var saveError: String?

    private var configuration: ProviderConfiguration {
        model.configuration(for: provider)
    }

    private var credentialKey: CredentialKey {
        .kimiAccessToken
    }

    private var credentialEditors: [CredentialField] { provider.credentialFields }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ProviderMark(provider: provider, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.displayName)
                        .font(.headline)
                    Text(provider.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("Enabled", isOn: enabledBinding)
                    .labelsHidden()
            }

            if provider == .kimi {
                Picker("Authentication", selection: authModeBinding) {
                    Text("Kimi CLI").tag(ProviderConfiguration.AuthenticationMode.automatic)
                    Text("Kimi Code key").tag(ProviderConfiguration.AuthenticationMode.manual)
                }
                .pickerStyle(.segmented)
            } else if provider == .openAI {
                Label("Uses the official local Codex app-server", systemImage: "checkmark.shield.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else if provider == .anthropic {
                ClaudeBridgeControl()
                Toggle(isOn: claudeSessionBinding) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Read Claude Code's session")
                        Text("Shows subscription quota and extra credits without waiting for a terminal status line. QuotaGlance reads the access token Claude Code stores and never renews or rewrites it.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Label("Reads the provider's documented balance endpoint", systemImage: "key.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if provider == .kimi, configuration.authenticationMode == .manual {
                HStack {
                    SecureField(
                        model.hasCredential(credentialKey) ? "Credential stored in Keychain" : "Paste access token",
                        text: $credential
                    )
                    .textFieldStyle(.roundedBorder)

                    Button("Save") {
                        Task {
                            do {
                                try await model.saveCredential(credential, for: credentialKey)
                                credential = ""
                                saveError = nil
                            } catch {
                                saveError = error.localizedDescription
                            }
                        }
                    }
                    .disabled(credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if model.hasCredential(credentialKey) {
                        Button("Remove", role: .destructive) {
                            Task {
                                do {
                                    try await model.deleteCredential(credentialKey)
                                    saveError = nil
                                } catch {
                                    saveError = error.localizedDescription
                                }
                            }
                        }
                    }
                }
            }

            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            ForEach(credentialEditors) { editor in
                Divider()
                AdditionalCredentialEditor(field: editor)
            }
        }
        .padding(16)
        .background(QuotaTheme.secondaryBackground, in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(QuotaTheme.separator.opacity(0.55))
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding {
            configuration.isEnabled
        } set: { enabled in
            var updated = configuration
            updated.isEnabled = enabled
            model.updateConfiguration(updated)
        }
    }

    /// Anthropic reuses `authenticationMode` the way Kimi and Hermes do: automatic means "read the
    /// session the provider's own CLI holds", manual means "read nothing local".
    private var claudeSessionBinding: Binding<Bool> {
        Binding {
            configuration.authenticationMode == .automatic
        } set: { enabled in
            var updated = configuration
            updated.authenticationMode = enabled ? .automatic : .manual
            model.updateConfiguration(updated)
        }
    }

    private var authModeBinding: Binding<ProviderConfiguration.AuthenticationMode> {
        Binding {
            configuration.authenticationMode
        } set: { mode in
            var updated = configuration
            updated.authenticationMode = mode
            model.updateConfiguration(updated)
        }
    }

}


private struct ClaudeBridgeControl: View {
    @Environment(AppModel.self) private var model
    @State private var error: String?

    var body: some View {
        HStack {
            Label(model.claudeBridgeState.label, systemImage: bridgeSymbol)
                .foregroundStyle(bridgeColor)
            Spacer()
            if model.claudeBridgeState == .installed {
                Button("Disconnect") {
                    do {
                        try model.uninstallClaudeBridge()
                        error = nil
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            } else {
                Button("Connect Claude Code") {
                    do {
                        try model.installClaudeBridge()
                        error = nil
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .disabled(model.claudeBridgeState == .helperMissing)
            }
        }
        if let error {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        }
    }

    private var bridgeSymbol: String {
        model.claudeBridgeState == .installed ? "checkmark.circle.fill" : "link.badge.plus"
    }

    private var bridgeColor: Color {
        model.claudeBridgeState == .installed ? .green : .secondary
    }
}

private struct AdditionalCredentialEditor: View {
    @Environment(AppModel.self) private var model
    let field: CredentialField
    @State private var value = ""
    @State private var error: String?

    private var key: CredentialKey { field.key }
    private var title: String { field.title }
    private var explanation: String { field.explanation }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(.medium))
                    Text(explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if model.hasCredential(key) {
                    Label("Stored", systemImage: "key.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                SecureField(model.hasCredential(key) ? "Replace saved key" : "Paste key", text: $value)
                    .textFieldStyle(.roundedBorder)
                Button("Save") {
                    Task {
                        do {
                            try await model.saveCredential(value, for: key)
                            value = ""
                            error = nil
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
                .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if model.hasCredential(key) {
                    Button("Remove", role: .destructive) {
                        Task {
                            do {
                                try await model.deleteCredential(key)
                                error = nil
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    }
                }
            }
            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
    }
}

private struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        Form {
            SettingsHeader(
                title: "General",
                subtitle: "Control refresh cadence, alerts, and startup behavior."
            )

            Picker("Refresh every", selection: $model.settings.refreshInterval) {
                Text("1 minute").tag(TimeInterval(60))
                Text("5 minutes").tag(TimeInterval(300))
                Text("15 minutes").tag(TimeInterval(900))
                Text("30 minutes").tag(TimeInterval(1800))
            }

            Toggle("Launch at login", isOn: Binding {
                model.settings.launchAtLogin
            } set: { model.setLaunchAtLogin($0) })

            Toggle("Quota warning notifications", isOn: $model.settings.notificationsEnabled)

            if model.settings.notificationsEnabled {
                Stepper(
                    "Warn at \(model.settings.warningThreshold)% remaining",
                    value: $model.settings.warningThreshold,
                    in: 5 ... 50,
                    step: 5
                )
            }
        }
        .formStyle(.grouped)
    }
}

private struct PrivacySettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var showingClearConfirmation = false
    @State private var clearResult: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                SettingsHeader(
                    title: "Privacy",
                    subtitle: "QuotaGlance has no proxy, account system, analytics SDK, or remote database."
                )

                privacyRow(
                    symbol: "key.fill",
                    title: "Secrets stay in Keychain",
                    detail: "Manual API keys use this Mac’s Keychain and are sent only to their owning provider. QuotaGlance never copies OpenAI or Anthropic OAuth tokens."
                )
                privacyRow(
                    symbol: "externaldrive.fill.badge.checkmark",
                    title: "Private local history",
                    detail: "Owner-only files retain up to 90 days or 20,000 percentage samples. The latest-card cache excludes account labels, plan names, and provider messages."
                )
                privacyRow(
                    symbol: "network.badge.shield.half.filled",
                    title: "Provider-owned connections",
                    detail: "Personal limits come from official local tools or status feeds; optional billing and balance requests go directly to official provider endpoints."
                )

                Divider()

                VStack(alignment: .leading, spacing: 7) {
                    Button("Clear local usage data…", role: .destructive) {
                        showingClearConfirmation = true
                    }
                    .disabled(model.isRefreshing || model.isClearingLocalData)

                    Text("Removes cached cards, trend history, the Claude snapshot, and alert deduplication. Keychain credentials and settings are kept.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let clearResult {
                        Text(clearResult)
                            .font(.caption)
                            .foregroundStyle(
                                clearResult.hasPrefix("Could not") ? Color.red : Color.primary.opacity(0.65)
                            )
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .alert("Clear local usage data?", isPresented: $showingClearConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Data", role: .destructive) {
                Task {
                    do {
                        try await model.clearLocalUsageData()
                        clearResult = "Local usage data was cleared. Live cards will return after the next refresh."
                    } catch {
                        clearResult = "Could not clear local data: \(error.localizedDescription)"
                    }
                }
            }
        } message: {
            Text("This cannot be undone. Provider sign-ins and saved API keys will not be removed.")
        }
    }

    private func privacyRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SettingsHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title.bold())
            Text(subtitle)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
