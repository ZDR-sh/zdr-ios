# zdr-ios

Minimalist native SwiftUI iOS 26+ Liquid Glass agent chat app and remote harness companion for **zdr.sh**.

## Overview

`zdr-ios` is a single-canvas native iOS client designed for:

- **Zero-Data-Retention Cloud Chat:** Stream agent turns directly from ZDR Cloud (`https://api.zdr.sh`) with fail-closed retention enforcement (`X-ZDR-Zero-Retention: true` + mandatory `X-Token-Retention` verification before displaying a byte), RFC 8628 Device Login via `ASWebAuthenticationSession`, and RAM-only ephemeral history by default (with opt-in encrypted local vault and one-tap cryptographic burn).
- **Secure Remote Harness Control:** Discover and pair with local `zdr-cli` and `zdr-desktop` harnesses via Bonjour (`_zdr-harness._tcp.local.`), direct LAN/Tailscale WebSocket, or blind zero-knowledge relay (`wss://api.zdr.sh/v1/remote/relay`), authenticated with `zdr-remote/v1` (post-quantum `XWingMLKEM768X25519` hybrid KEM + `ML-DSA-65` identity signatures + `ChaCha20-Poly1305` framed E2EE).
- **Hosted Agent Control:** The account's hosted agent (served on `https://zdr.sh` account routes) is a first-class surface: honest connection state (connecting, reconnecting, offline), a streaming conversation, approvals that can be allowed or denied with Face ID confirmation, a running turn that can be stopped, and notifications for approvals and finished or failed runs. See [`docs/AGENT-API.md`](docs/AGENT-API.md).
- **Consequence-First Approval & Anti-Slop Craft:** Native iOS 26/27 Liquid Glass navigation and composer chrome over calm opaque reading surfaces, untruncated `SF Mono` command previews with hidden-character detection, hold-to-confirm + fresh Face ID biometric gates for high-risk actions, and a dedicated top-level privacy veil for App Switcher protection.

## Requirements & Xcode Setup

- **Xcode:** 27.2+ (Swift 6 strict concurrency)
- **Deployment Target:** iOS 26.0+ (verified on iOS 27.2 Simulators and `iphoneos` arm64 Release)
- **Bundle Identifier:** `sh.zdr.ios`
- **Development Team:** `NRS42SY5W7` (Automatic Signing enabled in `ZDRApp.xcodeproj`)

### Running in Xcode (Simulator or Physical iPhone)

1. Open `ZDRApp.xcodeproj` in Xcode.
2. Select the `ZDRApp` scheme.
3. Choose an iPhone Simulator (for example `iPhone 18 Pro`) or your connected iPhone (with automatic signing under team `NRS42SY5W7`) and press **Run** (`Cmd+R`).

## Architecture

```text
zdr-ios/
├── ZDRApp.xcodeproj                  # Synchronized-folder Xcode project + shared ZDRApp scheme
├── Packages/ZDRKit/                  # Local Swift Package (Swift 6)
│   ├── Sources/
│   │   ├── ZDRCrypto/                # XWingMLKEM768X25519, ML-DSA-65 (Secure Enclave + Keychain),
│   │   │                             # HKDF-SHA3-256, ChaCha20-Poly1305 framing, pairing, vault, sanitizer
│   │   ├── ZDRProtocol/              # WireTypes, ZDRCloudTransport, LoopbackHarnessTransport,
│   │   │                             # RemotePQCHarnessTransport, BonjourHarnessDiscovery, HarnessCoordinator
│   │   └── ZDRDesignSystem/          # Tokens, Liquid Glass chrome, EditorialMarkdown, HoldToConfirm, DiffWell
│   └── Tests/
│       ├── ZDRCryptoTests/           # Crypto interop vectors, pairing, replay/reflection, vault, URL guardrails
│       └── ZDRProtocolTests/         # Wire parity, cloud ZDR gate, loopback/PQC transport, live Rust E2E
├── ZDRApp/
│   ├── App/                          # ZDRApp, RootAgentView, PrivacyOverlayWindow, and focused feature sheets
│   │   ├── Features/                 # Agent canvas sheets, hosted agent surface, account and usage
│   ├── Resources/                    # Info.plist (strict ATS + least-privilege prompts), Assets.xcassets
│   └── Tests/                        # ZDRAppTests (including UITextComplianceTests) & ZDRAppUITests
└── docs/
    ├── DESIGN.md                     # Visual system, Liquid Glass 2-layer architecture, and 25-point QA rubric
    ├── SECURITY.md                   # Threat model, PQC protocol specification, ZDR invariants, and test vectors
    ├── AGENT-API.md                  # Hosted agent contract, SSE event schema, notification and APNs hook
    └── RFC-zdr-remote-v1.md          # Cross-repo protocol RFC for zdr-harness, zdr-cli, zdr-desktop, and zdr-ios
```

## Pairing with `zdr-cli` and `zdr-desktop`

### From `zdr-cli`

```sh
# Open a 120-second single-use pairing window (use --lan for Wi-Fi pairing)
zdr remote pair --lan

# Serve paired devices over the dedicated encrypted WebSocket listener
zdr remote serve --bind-lan

# Manage paired devices
zdr remote list
zdr remote revoke <device_id>
```

### From `zdr-desktop`

Open **Settings -> Remote devices** (opt-in, disabled by default), enable **Allow paired devices**, click **Pair iPhone**, scan or paste the `zdr://pair/v1?...` link on iPhone, and confirm that the 6-digit verification code matches on both devices.

## Testing & Verification

### 1. Swift Package Tests (`ZDRCryptoTests` + `ZDRProtocolTests`)

```sh
cd Packages/ZDRKit
xcodebuild -scheme ZDRKit-Package \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  CODE_SIGNING_ALLOWED=NO \
  test
```

### 2. App Unit & UI Tests (`ZDRAppTests` + `ZDRAppUITests`)

```sh
xcodebuild -project ZDRApp.xcodeproj \
  -scheme ZDRApp \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:ZDRAppTests \
  -only-testing:ZDRAppUITests \
  test
```

### 3. Device `iphoneos` Release Build

```sh
xcodebuild -project ZDRApp.xcodeproj \
  -scheme ZDRApp \
  -sdk iphoneos \
  -configuration Release \
  CODE_SIGNING_ALLOWED=NO \
  build
```

### 4. Live Local Loopback / Rust Harness E2E

- Launch `ZDRApp` in Simulator Debug with `--loopback-port <port> --loopback-token <token>` against a running `zdr serve` instance.
- Or run `LiveRustE2ETests` in `Packages/ZDRKit/Tests/ZDRProtocolTests/LiveRustE2ETests.swift` against live `zdr remote pair` / `zdr remote serve` / `zdr serve` processes by passing the test configuration environment variables documented in that file.

## Documentation

- [Design Specification](docs/DESIGN.md)
- [Security & Zero-Data-Retention Architecture](docs/SECURITY.md)
- [Hosted agent API & notification contract](docs/AGENT-API.md)
- [`zdr-remote/v1` Protocol RFC](docs/RFC-zdr-remote-v1.md)
