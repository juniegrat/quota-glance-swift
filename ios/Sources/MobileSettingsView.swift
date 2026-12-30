import QuotaCore
import SwiftUI

struct MobileSettingsView: View {
    @Environment(MobileModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// The provider list is fixed at compile time; deriving it in `body` re-filtered every case on
    /// every keystroke in a credential field.
    private static let configurableProviders = ProviderID.allCases.filter { !$0.credentialFields.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Keys are stored in this device's Keychain and sent only to the provider that owns them. They are not synced from your Mac.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                ForEach(Self.configurableProviders) { provider in
                    Section {
                        ForEach(provider.credentialFields) { field in
                            CredentialFieldEditor(field: field)
                        }
                    } header: {
                        Label {
                            Text(provider.displayName)
                        } icon: {
                            ProviderMark(provider: provider, size: 20)
                        }
                    } footer: {
                        Text(footer(for: provider))
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func footer(for provider: ProviderID) -> String {
        provider.worksWithAPIKeyAlone
            ? provider.summary
            : "\(provider.summary). Subscription quota is read from a CLI session on your Mac; this device shows API cost and balances only."
    }
}

private struct CredentialFieldEditor: View {
    @Environment(MobileModel.self) private var model
    let field: CredentialField

    @State private var value = ""
    @State private var error: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(field.title)
                    .font(.subheadline.weight(.medium))
                Spacer()
                if model.hasCredential(field.key) {
                    Label("Stored", systemImage: "key.fill")
                        .font(.caption)
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.secondary)
                }
            }

            Text(field.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                SecureField(
                    model.hasCredential(field.key) ? "Replace saved key" : "Paste key",
                    text: $value
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .submitLabel(.done)
                .onSubmit { save() }

                Button("Save", action: save)
                    .buttonStyle(.bordered)
                    .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if model.hasCredential(field.key) {
                Button("Remove", role: .destructive) {
                    Task {
                        do {
                            try await model.deleteCredential(field.key)
                            error = nil
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
                .font(.caption)
            }

            if let error {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 4)
    }

    private func save() {
        Task {
            do {
                try await model.saveCredential(value, for: field.key)
                value = ""
                error = nil
                isFocused = false
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
