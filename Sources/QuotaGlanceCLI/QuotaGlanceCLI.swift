import Darwin
import Foundation
import QuotaCore

@main
struct QuotaGlanceCLI {
    static func main() async {
        let arguments = Set(CommandLine.arguments.dropFirst())
        if arguments.contains("--help") || arguments.contains("-h") {
            print("""
            Usage: quota-glance [--provider <id>] [--compact] [--include-account]

            Providers: \(ProviderID.allCases.map(\.rawValue).joined(separator: "|"))

            Account labels are omitted by default because they may contain an email address.
            """)
            return
        }
        let selected = ProviderID.allCases.filter { provider in
            !arguments.contains("--provider")
                || arguments.contains(provider.rawValue)
                || arguments.contains(provider.displayName.lowercased())
        }
        let providers: [any UsageProvider] = [
            OpenAIUsageProvider(),
            AnthropicUsageProvider(),
            KimiUsageProvider(),
            HermesUsageProvider(),
        ] + BalanceProviderCatalog.providers()
        let byID = Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0) })
        let credentials = KeychainCredentialStore()
        let localCredentials = LocalCredentialResolver()
        let http = URLSessionHTTPClient()

        var snapshots: [ProviderUsageSnapshot] = []
        await withTaskGroup(of: ProviderUsageSnapshot.self) { group in
            for id in selected {
                guard let provider = byID[id] else { continue }
                group.addTask {
                    await provider.fetch(
                        context: ProviderContext(
                            configuration: ProviderConfiguration(provider: id),
                            credentials: credentials,
                            localCredentials: localCredentials,
                            http: http
                        )
                    )
                }
            }
            for await snapshot in group {
                snapshots.append(snapshot)
            }
        }
        snapshots.sort { $0.provider.rawValue < $1.provider.rawValue }

        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = arguments.contains("--compact") ? [.sortedKeys] : [.prettyPrinted, .sortedKeys]
            let includeAccount = arguments.contains("--include-account")
            let output = snapshots.map {
                DiagnosticSnapshot(snapshot: $0, includeAccountLabel: includeAccount)
            }
            let data = try encoder.encode(output)
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        } catch {
            FileHandle.standardError.write(Data("quota-glance: \(error.localizedDescription)\n".utf8))
            exit(1)
        }

        if snapshots.allSatisfy({ $0.status != .live && $0.status != .cached }) {
            exit(2)
        }
    }
}
