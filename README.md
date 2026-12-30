# QuotaGlance

QuotaGlance is a local-first macOS menu-bar app for seeing AI subscription limits,
reset windows, API spend, and balances without opening three provider dashboards.

## Try the test suite

On macOS 15 or later with Swift 6.1 or later, run the following commands at the repository root. Tests use sample provider responses and temporary directories. You do not need to supply an API key to run them.

```sh
swift build
swift test
```

## Inside the app

- [QuotaCore](Sources/QuotaCore) normalizes different usage windows and balances for the menu bar, CLI and iOS companion.
- [ForecastEngine](Sources/QuotaCore/ForecastEngine.swift) estimates when a quota will run out using samples from the current reset cycle. The [forecast tests](Tests/QuotaCoreTests/ForecastEngineTests.swift) cover edge cases.
- [Diagnostic snapshots](Sources/QuotaCore/DiagnosticSnapshot.swift) limit what the CLI exports. [Privacy tests](Tests/QuotaCoreTests/LocalPersistencePrivacyTests.swift) check what reaches disk.

## Provider integrations



- **OpenAI / Codex** — personal quota through the official local Codex app-server;
  optional organization cost through the official Admin API.
- **Anthropic / Claude Code** — personal quota through Claude Code's documented
  status-line JSON feed; optional organization cost through the official Admin API.
- **Kimi** — Kimi Code membership quota through the first-party usage endpoint;
  optional Moonshot Open Platform balances through the documented Balance API.
- **Hermes / Nous Portal** — subscription credits, their renewal date, and non-expiring
  top-up credits through the portal's own account endpoint. macOS only: the endpoint
  accepts no API key, so there is nothing a phone could be given instead.

Prepaid balances, each read from the provider's own documented endpoint with a key you
paste into Settings:

| Provider | Endpoint | Reports |
| --- | --- | --- |
| OpenRouter | `GET /api/v1/credits` | purchased credits minus lifetime usage |
| DeepSeek | `GET /user/balance` | granted and topped-up balance, per currency |
| Vercel AI Gateway | `GET /v1/credits` | credit balance and lifetime spend |
| ElevenLabs | `GET /v1/user/subscription` | character quota and reset date |
| Stripe | `GET /v1/balance` | available and pending balance |
| Twilio | `GET /2010-04-01/Accounts/{Sid}/Balance.json` | account balance |
| Bright Data | `GET /customer/balance` | account balance and pending charges |
| xAI | `GET /v1/billing/teams/{id}/prepaid/balance` | prepaid credit balance |

Use a **restricted** Stripe key with read-only Balance access; QuotaGlance never needs a
live secret key. Twilio needs both the Account SID and the Auth Token. xAI needs a Team ID
and a **Management** API key, and is reached at `management-api.x.ai` — `api.x.ai` returns
404 for this path.

QuotaGlance has no proxy, analytics service, or account backend. Manual keys are
stored in macOS Keychain and sent only to the provider that owns them. Usage history
is never uploaded. Owner-only files in Application Support retain a minimized latest
snapshot and percentage history on the current Mac. The cache excludes account
labels, plan names, provider messages, window details, and text metrics.

## iOS companion

`ios/` holds a standalone iPhone/iPad app that shares the same `QuotaCore` engine:

```bash
cd ios && xcodegen generate && open QuotaGlanceMobile.xcodeproj
```

It shows the balance providers above, plus OpenAI, Anthropic, and Kimi once an API key for
them is saved. It deliberately does **not** show Codex subscription windows or Claude Code
quota: those are read from a CLI session on your Mac, which a sandboxed device cannot reach.

Keys are stored in that device's own Keychain and are not synced from the Mac — you enter
them once on the phone. `QuotaCore` compiles for iOS with the Codex subprocess transport
excluded by `#if os(macOS)`.

A home-screen widget (`ios/Widget`) shows the lowest balances first. It reads snapshots the
app has already fetched from the `group.local.quotaglance` App Group and holds **no**
credentials, so it needs no Keychain sharing and never calls a provider itself. A
`BGAppRefreshTask` tops those snapshots up while the app is closed — best effort only, since
iOS decides whether it runs at all.

The App Group and both bundle identifiers must exist in your developer account before the
widget will run on a physical device; the simulator does not require this.

## Requirements

- macOS 15 or newer
- Swift 6.1 or newer for source builds
- Codex/ChatGPT installed and signed in for OpenAI personal quota
- Claude Code installed for the optional status-line bridge
- A Kimi Code key or a fresh Kimi Code CLI session for Kimi membership quota

## Create a local macOS app

```bash
./Scripts/package-app.sh
open ./dist/QuotaGlance.app
```

The packaged app is ad-hoc signed for local development. A public release should be
signed with a Developer ID certificate and notarized.

## Diagnostic CLI

The package also builds a redacted diagnostic client:

```bash
swift run quota-glance
swift run quota-glance --provider openai
```

Its JSON output contains normalized snapshots only. It never prints access tokens,
refresh tokens, admin keys, raw provider responses, or provider-controlled error
text. Account labels (which can be email addresses) are omitted by default; pass
`--include-account` only when you intentionally want them in the output.

## Claude status bridge

Choose **Settings → Providers → Anthropic → Connect Claude Code**. QuotaGlance:

1. copies its small bridge executable into Application Support;
2. backs up the existing `statusLine` entry from `~/.claude/settings.json`;
3. configures Claude Code to feed the bridge;
4. stores only usage percentages, reset timestamps, observation time, and session cost.

If a status-line command already exists, the bridge runs it for at most 1.5 seconds,
captures at most 8 KiB of output, and appends a concise quota summary. Disconnecting
restores the previous configuration only while QuotaGlance's command is still active;
a command changed later by the user or another tool is left untouched. The copied
helper, redacted snapshot, and owner-only backup are removed on disconnect unless a
restored command still references the helper.

## Local data and retention

- Manually entered keys are device-only Keychain items.
- Application Support directories are mode `0700`; state files are atomically written
  with mode `0600`.
- Trend history contains provider/window identifiers, timestamps, reset timestamps,
  and percentages. It retains at most 90 days and 20,000 samples.
- Cached cards retain window labels and numeric quota/balance fields, but not account
  labels, plan names, free-form messages, or text metrics.
- **Settings → Privacy → Clear local usage data** removes cached cards, history, the
  Claude snapshot, and notification deduplication without deleting keys or settings.

The OpenAI personal integration does not read or copy that provider's OAuth files or
Keychain items — the Codex app-server is a supported local integration. Anthropic is
off by default and reads nothing local; **Settings → Anthropic → Read Claude Code's
session** opts in to reading the access token in `~/.claude/.credentials.json`, which is
the only local source of subscription quota on a machine that never runs `claude` in a
terminal. Kimi automatic mode reads the first-party Kimi Code credential
file because that token is the supported credential for its membership usage endpoint.
Hermes automatic mode reads the access token in `~/.hermes/auth.json` for the same
reason — Nous documents no API-key auth for `GET /api/oauth/account`. The refresh token
beside it is never read, and QuotaGlance calls only that read-only endpoint, never the
portal's `/api/billing/*` routes that spend money. The same rule holds for Claude Code's
credential file: only `claudeAiOauth.accessToken` is read, never the refresh token, and
QuotaGlance neither renews nor rewrites the session Claude Code owns.

## Data-source policy

Check which providers are enabled before starting the app or diagnostic CLI. Review the [local source resolver](Sources/QuotaCore/LocalCredentialResolver.swift) for details. It deliberately
does not scrape browser cookies, copy refresh tokens, generate billable probe calls,
or rewrite credentials owned by provider CLIs.
