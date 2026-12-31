# ZDR.sh iOS (`ZDR-sh/zdr-ios`) — Security Architecture & Remote-Control Protocol Specification

**Author:** `protocol-architect`  
**Date:** 2026-12-06  
**Target Toolchain:** Xcode 27.2 (Build 27B52) · Swift 6.4.2 · iOS 26.0+ deployment target / iOS 27.2 SDK (`iPhoneOS27.2.sdk`, `iPhoneSimulator27.2.sdk`)  
**Companion Harness Baseline:** `ZDR-sh/zdr-harness` (`65b3f91`, Rust 1.95 / edition 2024, `unsafe_code = "forbid"`)  
**Wire Protocol Version:** `zdr-remote/v1`  

> **Scope & Non-Disclosure Reminder:** This document is an **internal engineering & cryptography specification**. Every cryptographic algorithm name (`XWingMLKEM768X25519`, `ML-KEM-768`, `ML-DSA-65`, `ChaCha20-Poly1305`, `SHA3-256`, `HKDF`, `BLAKE3`, `PQC`, `FIPS 203/204`) and internal codename (`Shirudo`, `DSH`, `DGX Spark`, `Pico`) MUST stay strictly inside code and engineering docs — **NEVER** in user-facing iOS UI strings, accessibility labels, alerts, onboarding, or help copy (see §3.6).

---

## 1. Strict Post-Quantum Cryptography (PQC) Architecture

### 1.1 Hard Cryptographic Policy (Fail-Closed, Zero Classical ECC / Ed25519)

`zdr-ios` enforces the exact same cryptographic policy as `zdr-harness` (`zdr-updater` & `zdr-platform`):

| Primitive Role | Mandatory Algorithm | Wire / Key Size | Explicitly BANNED (Zero Tolerance) |
|---|---|---|---|
| **Device & Harness Identity Signatures** | NIST FIPS 204 **`ML-DSA-65`** (pure lattice, domain-separated `context`) | PK `1,952 B` · Sig `3,309 B` · Seed `32 B` · Integrity-Checked `64 B` | `Ed25519` (`Curve25519.Signing`), `Ed448`, `P-256`, `P-384`, `P-521`, `SecureEnclave.P256`, RSA |
| **Hybrid PQC Key Encapsulation (KEM)** | IETF **`XWingMLKEM768X25519`** (FIPS 203 `ML-KEM-768` + `X25519` via `SHA3-256` combiner) | PK `1,216 B` (`1,184 + 32`) · CT `1,120 B` (`1,088 + 32`) · SS `32 B` | Standalone `X25519`, `P-256`, `P-384`, `P-521`, DH |
| **Authenticated Encryption (AEAD)** | RFC 8439 **`ChaCha20-Poly1305`** (primary stream & local vault); optional `AES-256-GCM` for HPKE | Key `32 B` · Nonce `12 B` · Tag `16 B` | Unauthenticated AES-CBC/CTR, AES-128, RC4 |
| **Hash, Transcript, MAC & KDF** | FIPS 202 **`SHA3-256`** (`block = 136 B`), **`SHA3-512`**, **`HMAC-SHA3-256`**, RFC 5869 **`HKDF-SHA3-256`** | Digest `32 B` / `64 B` | `MD5`, `SHA-1` (`CryptoKit.Insecure.*`) |
| **Cloud & Relay Transport TLS** | **TLS 1.3 only** (`tlsMinimumSupportedProtocolVersion = .TLSv13`), cleartext HTTP forbidden off-loopback | — | TLS 1.0, TLS 1.1, TLS 1.2, cleartext `http://`/`ws://` off-loopback |

**Zero Third-Party Crypto Dependencies:** Every primitive in `zdr-ios` uses **native Apple `CryptoKit`** exclusively. Every corresponding primitive in `zdr-harness` uses **existing workspace crates** (`fips203 = "0.4"`, `fips204 = "0.4"`, `x25519-dalek = "3.0"`, `sha3 = "0.10"`, `chacha20poly1305 = "0.10"`, `subtle = "2.6"`, `zeroize = "1.8"`).

### 1.2 Verified Apple iOS 27.2 `CryptoKit` API Matrix

Every signature below was verified directly against `/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.2.sdk/System/Library/Frameworks/CryptoKit.framework/Modules/CryptoKit.swiftmodule/arm64e-apple-ios.swiftinterface` and diffed against `iPhoneSimulator27.2.sdk` (the public Swift API surface is identical on device and simulator):

| API Symbol | Availability | Exact Verified Swift 6.4.2 Signature | Verified Byte Sizes |
|---|---|---|---|
| `SecureEnclave.isAvailable` | iOS 13.0+ | `public static var isAvailable: Bool { get }` | `true` on hardware SEP, `false` on Simulator |
| `SecureEnclave.MLDSA65.PrivateKey` | **iOS 26.0+** | `public init(accessControl: SecAccessControl = ..., authenticationContext: LAContext? = nil) throws`<br>`public init<D: DataProtocol>(dataRepresentation: D, authenticationContext: LAContext? = nil) throws`<br>`public let publicKey: MLDSA65.PublicKey`<br>`public let dataRepresentation: Data`<br>`public func signature<D: DataProtocol, C: DataProtocol>(for data: D, context: C) throws -> Data` | `publicKey`: `1,952 B`<br>`signature`: `3,309 B`<br>`dataRepresentation`: opaque SE blob |
| `MLDSA65.PrivateKey` | **iOS 26.0+** | `public init() throws`<br>`public init<D: DataProtocol>(seedRepresentation: D, publicKey: MLDSA65.PublicKey?) throws`<br>`public init<D: DataProtocol>(integrityCheckedRepresentation: D) throws`<br>`public var seedRepresentation: Data { get }`<br>`public var integrityCheckedRepresentation: Data { get }`<br>`public var publicKey: MLDSA65.PublicKey { get }`<br>`public func signature<D: DataProtocol, C: DataProtocol>(for data: D, context: C) throws -> Data` | `seed`: `32 B`<br>`integrityChecked`: `64 B`<br>`pk`: `1,952 B`<br>`sig`: `3,309 B` |
| `MLDSA65.PublicKey` | **iOS 26.0+** | `public init<D: DataProtocol>(rawRepresentation: D) throws`<br>`public var rawRepresentation: Data { get }`<br>`public func isValidSignature<S: DataProtocol, D: DataProtocol, C: DataProtocol>(_ signature: S, for data: D, context: C) -> Bool` | `rawRepresentation`: `1,952 B` |
| `XWingMLKEM768X25519.PrivateKey` | **iOS 26.0+** | `public static func generate() throws -> Self`<br>`public init() throws`<br>`public init<D: DataProtocol>(seedRepresentation: D, publicKey: PublicKey?) throws`<br>`public init<D: DataProtocol>(integrityCheckedRepresentation: D) throws`<br>`public var publicKey: XWingMLKEM768X25519.PublicKey { get }`<br>`public func decapsulate(_ encapsulated: Data) throws -> SymmetricKey` | `seed`: `32 B`<br>`integrityChecked`: `64 B`<br>`pk`: `1,216 B`<br>`ss`: `32 B` |
| `XWingMLKEM768X25519.OneTimePrivateKey` | **iOS 27.0+** | `public struct OneTimePrivateKey: KEMOneTimePrivateKey, ~Copyable`<br>`public static func generate() throws -> Self`<br>`public var publicKey: XWingMLKEM768X25519.PublicKey { get }`<br>`public consuming func decapsulate(_ encapsulated: Data) throws -> SymmetricKey` | Linear (`~Copyable`) ephemeral KEM key: destroyed by compiler at `decapsulate` |
| `XWingMLKEM768X25519.PublicKey` | **iOS 26.0+** | `public init<D: ContiguousBytes>(rawRepresentation: D) throws`<br>`public var rawRepresentation: Data { get }`<br>`public func encapsulate() throws -> KEM.EncapsulationResult` (`.sharedSecret: SymmetricKey`, `.encapsulated: Data`) | `rawRepresentation`: `1,216 B`<br>`encapsulated`: `1,120 B`<br>`sharedSecret`: `32 B` |
| `HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256` | **iOS 26.0+** | `HPKE.Sender(recipientKey: XWingMLKEM768X25519.PublicKey, ciphersuite: .XWingMLKEM768X25519_SHA256_AES_GCM_256, info: Data)`<br>`HPKE.Recipient(privateKey: XWingMLKEM768X25519.PrivateKey, ciphersuite: ..., info: Data, encapsulatedKey: Data)` | Single-shot sealed envelopes (`encapsulatedKey = 1,120 B`) |
| `SHA3_256`, `SHA3_512` | **iOS 26.0+** | `SHA3_256.hash(data:)`, `var h = SHA3_256(); h.update(data:); h.finalize()` (conforms to `HashFunction`) | `SHA3_256`: block `136 B`, digest `32 B`<br>`SHA3_512`: digest `64 B` |
| `HMAC<SHA3_256>` | **iOS 26.0+** | `HMAC<SHA3_256>.authenticationCode(for:using:)`<br>`HMAC<SHA3_256>.isValidAuthenticationCode(_:authenticating:using:)` (constant-time) | MAC `32 B` |
| `HKDF<SHA3_256>` | **iOS 26.0+** | `HKDF<SHA3_256>.deriveKey(inputKeyMaterial:salt:info:outputByteCount:)`<br>`HKDF<SHA3_256>.extract(inputKeyMaterial:salt:)`<br>`HKDF<SHA3_256>.expand(pseudoRandomKey:info:outputByteCount:)` | Standard RFC 5869 over HMAC-SHA3-256 |
| `ChaChaPoly` | iOS 13.0+ | `ChaChaPoly.Nonce(data:)` (`12 B`)<br>`ChaChaPoly.seal(_:using:nonce:authenticating:) throws -> SealedBox`<br>`ChaChaPoly.open(_:using:authenticating:) throws -> Data` | Key `32 B` · Nonce `12 B` · Tag `16 B` |
| `SymmetricKey` | iOS 13.0+ / 27.0+ | `SymmetricKey(size: .bits256)`, `SymmetricKey(data:)`, `SymmetricKey(copyingWithZeroing:)` (iOS 27.0+) | `32 B` (`256` bits) |

#### Empirical Cross-Platform Interoperability Proof (Verified Live on Swift 6.4.2)

We empirically verified on this host toolchain (`Apple Swift 6.4.2` + `zdr-harness` constants) that **Apple `CryptoKit` is 100% bit-for-bit wire-compatible with Rust `zdr-harness`**:

1. **`XWingMLKEM768X25519` == IETF `draft-connolly-cfrg-xwing-kem`:**
   - Wire public key (`1,216 B`) = `ML-KEM-768 ek (1,184 B) || X25519 pk (32 B)`.
   - Wire ciphertext (`1,120 B`) = `ML-KEM-768 ct (1,088 B) || X25519 ct_ephemeral_pk (32 B)`.
   - Combiner (`32 B`) = `SHA3-256(ss_M || ss_X || ct_X || pk_X || 0x5c2e2f2f5e5c)` (label `\.//^\`).
   - Verified empirically: manually encapsulating with `MLKEM768` + `X25519` + `SHA3_256` and decapsulating via `XWingMLKEM768X25519.PrivateKey.decapsulate` produced an **exact bit-for-bit shared-secret match (`true`)**.
2. **`MLDSA65` == Rust `fips204::ml_dsa_65`:**
   - `CryptoKit.MLDSA65.PublicKey(rawRepresentation:)` parsed `ZDR_RELEASE_ROOT_ML_DSA_65_PUBKEY` (`1,952 B`, generated by Rust `fips204::ml_dsa_65`) with **exact byte round-trip (`len=1952 identical=true`)**.
   - Context-bound FIPS 204 signing (`signature(for:context:)` / `isValidSignature(_:for:context:)`) enforces exact context separation (`ok=true`, mismatched context `false`), matching `fips204::traits::Signer::try_sign(msg, ctx)` and `Verifier::verify(msg, sig, ctx)`.
3. **`HKDF<SHA3_256>` == RFC 5869 `HMAC-SHA3-256` (`block_size = 136`):**
   - Verified bit-for-bit identical against independent Python `hmac.new(..., hashlib.sha3_256)` (`f23d2ca8194213753dc41885e7784d72e0b0b16c16ef6ab99a7dbaaed6f669ec`).
4. **Why explicit `XWingMLKEM768X25519` + `HKDF<SHA3_256>` + `ChaChaPoly` for the session channel (instead of HPKE alone)?**
   - `HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256` is one-directional (RFC 9180) and has no crate in `zdr-harness/Cargo.toml`. Our explicit `zdr-remote/v1` handshake + directional `ChaChaPoly` stream gives **bidirectional independent keys, post-quantum forward secrecy, post-compromise re-encapsulation key rotation, early PSK DoS resistance, and zero new Rust crates**. Single-shot `HPKE.Ciphersuite.XWingMLKEM768X25519_SHA256_AES_GCM_256` remains available inside `ZDRCrypto` for future asynchronous one-way sealed payloads (e.g., encrypted push wakeups).

---

### 1.3 Device Identity Architecture (`DeviceIdentityStore`)

Each `zdr-ios` installation owns a persistent, device-bound `ML-DSA-65` signing identity (`DeviceIdentity`) used to authenticate all `zdr-remote/v1` handshakes, pairings, and revocations:

1. **Hardware Tier (Physical iPhone with Secure Enclave — Primary):**
   - Check `SecureEnclave.isAvailable`.
   - Create `SecAccessControl` with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and empty flags (`[]`) so backgrounded reconnects do not trigger spurious Face ID prompts (biometric confirmation is enforced separately on High/Critical `ApprovalChallenge` actions and destructive vault actions).
   - Provision `try SecureEnclave.MLDSA65.PrivateKey(accessControl: acl)`.
   - Persist `seKey.dataRepresentation` (opaque hardware-wrapped key handle) in Keychain (`kSecClassGenericPassword`, service `"sh.zdr.ios.identity"`, account `"device-mldsa65-se-blob"`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, `kSecAttrSynchronizable = kCFBooleanFalse`).
2. **Simulator / Non-SEP Tier (Graceful Fallback):**
   - On iOS Simulator (`SecureEnclave.isAvailable == false`) or if initial hardware provisioning throws `CryptoKitError` because the host chip lacks SEP ML-DSA-65 hardware:
   - Provision `try CryptoKit.MLDSA65.PrivateKey()`.
   - Persist `privateKey.integrityCheckedRepresentation` (`64 B` integrity-checked seed) in Keychain under account `"device-mldsa65-sw-ic"` with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, `kSecAttrSynchronizable = kCFBooleanFalse`.
3. **Fail-Closed Anti-Downgrade Lock:**
   - Persist a companion metadata record `"device-mldsa65-tier"` (`"secure-enclave"` or `"keychain-software"`) in Keychain at first creation.
   - If `"secure-enclave"` is recorded, **NEVER** silently fall back to `"keychain-software"` on load error; fail closed (`DeviceIdentityError.hardwareKeyUnavailable`) so an attacker cannot trigger a downgrade.
4. **Deterministic Branded `device_id`:**
   - `device_id = "ios-" + hex(SHA3_256("zdr-device-id-v1\0" || ml_dsa_65_public_key_raw)[0..<16])` (36 ASCII chars, strictly matches `zdr-types` branded ID grammar `[A-Za-z0-9-_.:]`, 1..=128 bytes).
5. **Implementation Blueprint (Swift 6.4.2, verified against `iPhoneOS27.2.sdk`):**

```swift
import CryptoKit
import Foundation
import LocalAuthentication
import Security

public enum DeviceIdentityTier: String, Codable, Sendable {
    case secureEnclave = "secure-enclave"
    case keychainSoftware = "keychain-software"
}

public protocol DeviceSigningIdentity: Sendable {
    var deviceID: String { get }
    var publicKey: MLDSA65.PublicKey { get }
    var tier: DeviceIdentityTier { get }
    func sign<D: DataProtocol, C: DataProtocol>(_ data: D, context: C) throws -> Data
}

public struct HardwareMLDSA65Identity: DeviceSigningIdentity {
    public let deviceID: String
    public let tier: DeviceIdentityTier = .secureEnclave
    private let privateKey: SecureEnclave.MLDSA65.PrivateKey

    public var publicKey: MLDSA65.PublicKey { privateKey.publicKey }

    public init(privateKey: SecureEnclave.MLDSA65.PrivateKey) {
        self.privateKey = privateKey
        self.deviceID = Self.deriveDeviceID(from: privateKey.publicKey)
    }

    public func sign<D: DataProtocol, C: DataProtocol>(_ data: D, context: C) throws -> Data {
        try privateKey.signature(for: data, context: context)
    }

    static func deriveDeviceID(from pk: MLDSA65.PublicKey) -> String {
        var hasher = SHA3_256()
        hasher.update(data: Data("zdr-device-id-v1\0".utf8))
        hasher.update(data: pk.rawRepresentation)
        let prefix = Data(hasher.finalize()).prefix(16)
        return "ios-" + prefix.map { String(format: "%02x", $0) }.joined()
    }
}

public struct SoftwareMLDSA65Identity: DeviceSigningIdentity {
    public let deviceID: String
    public let tier: DeviceIdentityTier = .keychainSoftware
    private let privateKey: MLDSA65.PrivateKey

    public var publicKey: MLDSA65.PublicKey { privateKey.publicKey }

    public init(privateKey: MLDSA65.PrivateKey) {
        self.privateKey = privateKey
        self.deviceID = HardwareMLDSA65Identity.deriveDeviceID(from: privateKey.publicKey)
    }

    public func sign<D: DataProtocol, C: DataProtocol>(_ data: D, context: C) throws -> Data {
        try privateKey.signature(for: data, context: context)
    }
}
```

---

### 1.4 Pairing Protocol (`zdr://pair/v1`) — Compact QR + Hash Commitment + 6-Digit SAS

#### Why Hash-Committed Pairing (Solving the PQC QR Density Problem)

A raw `ML-DSA-65` public key (`1,952 B`) plus an `XWingMLKEM768X25519` public key (`1,216 B`) totals `3,168 B` (`4,224` base64url chars), which exceeds practical camera-scannable QR limits (QR Version 40-L maxes out at 2,953 binary bytes and is unscannable on phone screens). Instead, the QR code carries a **256-bit quantum-resistant `SHA3-256` commitment (`fp`)** to both full PQC public keys plus a single-use 256-bit pairing secret (`pt`). The full PQC keys are transmitted in-band during the 120-second pairing ceremony and verified in constant time against `fp` **and** human-verified via a 6-digit Short Authentication String (SAS).

#### QR URI Grammar (`~210` characters — QR Version 9-M, instant iPhone scan)

```text
zdr://pair/v1?hid=<b64url16>&fp=<b64url32>&pt=<b64url32>&exp=<unix_s>[&lan=<host:port>][&relay=<b64url16>][&name=<pct_utf8>]
```

**Strict Fail-Closed QR Validation Rules (iOS `PairingQRParser`):**
1. Reject any URI > `512` bytes or containing ASCII control characters / Unicode bidi overrides / unknown query keys (strict allowlist: `hid`, `fp`, `pt`, `exp`, `lan`, `relay`, `name`).
2. `scheme == "zdr"`, `host == "pair"`, `path == "/v1"`.
3. `hid`: unpadded base64url decoding to exact `16` bytes (`harness_id = "hns-" + hex(hid)`).
4. `fp`: unpadded base64url decoding to exact `32` bytes (`SHA3_256(H_sig_pk || H_static_kem_pk)`).
5. `pt`: unpadded base64url decoding to exact `32` bytes (single-use CSPRNG pairing token).
6. `exp`: integer Unix seconds; MUST satisfy `now - 10 <= exp <= now + 180` (enforcing the 120s TTL with minimal clock-skew tolerance; expired codes fail closed immediately).
7. `lan` (optional): MUST parse as `<host>:<port>` (`1024 <= port <= 65535`) where `<host>` is strictly an RFC 1918 private IPv4 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`), Tailscale/CGNAT (`100.64.0.0/10`), loopback (`127.0.0.1` in Simulator debug only), link-local (`169.254.0.0/16`, `fe80::/10`), IPv6 ULA (`fc00::/7`), or a `.local` Bonjour hostname (`^[a-zA-Z0-9-]{1,63}\.local$`). **Public IP addresses and arbitrary public domains are REJECTED** to prevent QR-driven SSRF / connection hijacking.
8. `relay` (optional): unpadded base64url decoding to exact `16` bytes (`pair_room_id`). **The relay endpoint URL is NEVER taken from the QR code** — it is hardcoded to `wss://api.zdr.sh/v1/remote/relay`.
9. `name` (optional): UTF-8 sanitized label, `1..=32` scalar values after stripping control/bidi characters; defaults to `"Paired computer"`.
10. At least one of `lan` or `relay` MUST be present (or a Bonjour peer matching `hid` discovered locally).

#### Pairing Handshake Sequence (3 Messages, 120-Second TTL)

```mermaid
sequenceDiagram
    participant C as iOS Client (C)
    participant H as zdr-harness (H)
    Note over H: Generate pt (32B), exp = now+120s<br/>fp = SHA3-256(H_sig_pk || H_static_kem_pk)<br/>Display QR zdr://pair/v1?...
    C->>C: Scan & strictly validate QR
    C->>C: Generate ephemeral C_eph (XWing) + client_pair_nonce (32B)
    C->>H: PairInit { hid, device_id, device_name, C_sig_pk (1952B), C_eph_pk (1216B), client_pair_nonce, pair_mac_c }
    H->>H: Check now <= exp, pt unused, constant-time verify pair_mac_c<br/>Encapsulate to C_eph_pk -> (ss_pair, ct_pair)<br/>Sign pair_transcript with H_sig_sk (ML-DSA-65)
    H->>C: PairResponse { H_sig_pk (1952B), H_static_kem_pk (1216B), ct_pair (1120B), server_pair_nonce, harness_sig (3309B), pair_mac_s }
    C->>C: Constant-time check SHA3-256(H_sig_pk || H_static_kem_pk) == QR.fp<br/>Verify pair_mac_s & ML-DSA-65 harness_sig<br/>Decapsulate ct_pair -> ss_pair (destroy C_eph)
    Note over C,H: Both compute 6-digit SAS from SHA3-256("zdr-pair-v1-sas\0" || fp || SHA3-256(C_sig_pk) || nonces || ss_pair)<br/>User verifies identical "XXX XXX" on iPhone & Mac and confirms!
    C->>H: PairConfirm { client_confirm_sig (ML-DSA-65 over transcript || "confirm") }
    H->>H: Verify client_confirm_sig under C_sig_pk, wait for local user confirm<br/>Consume & zeroize pt, persist PairedDeviceRecord (0600)
    H->>C: PairComplete { harness_confirm_sig (ML-DSA-65 over transcript || "complete") }
    C->>C: Verify harness_confirm_sig, derive pair_psk, store in Keychain (WhenUnlockedThisDeviceOnly), zeroize pt
```

**Exact Cryptographic Bindings for Pairing:**
- `pair_mac_c = HMAC-SHA3-256(key: pt, data: "zdr-pair-v1-init\0" || canonical_pair_init_bytes)`
- `pair_transcript = SHA3_256("zdr-pair-v1-transcript\0" || hid_16 || fp_32 || SHA3_256(C_sig_pk) || C_eph_pk_1216 || ct_pair_1120 || client_pair_nonce_32 || server_pair_nonce_32)`
- `harness_sig = ML-DSA-65.sign(H_sig_sk, msg: pair_transcript, context: "zdr-pair-v1-resp")`
- `pair_mac_s = HMAC-SHA3-256(key: pt, data: "zdr-pair-v1-resp\0" || pair_transcript || harness_sig)`
- **6-Digit SAS Derivation (Exact):**
  ```text
  sas_digest = SHA3_256(
      "zdr-pair-v1-sas\0"
      || fp_32
      || SHA3_256(C_sig_pk)
      || client_pair_nonce_32
      || server_pair_nonce_32
      || ss_pair_32
  )
  sas_uint32 = UInt32_BE(sas_digest[0..<4])
  sas_code   = format("%06u", sas_uint32 % 1_000_000)   // rendered as "XXX XXX"
  ```
- **Durable Pairing PSK Derivation:**
  ```text
  pair_psk = HKDF-SHA3-256(
      ikm:  ss_pair_32 || pt_32,
      salt: pair_transcript_32,
      info: "zdr-pair-v1-psk\0" || hid_16 || device_id_utf8,
      len:  32
  )
  ```
- **Persistence & One-Tap Revocation:**
  - **iOS Keychain:** Store `PairedHarnessRecord` (`harness_id`, `display_name`, `harness_sig_pk`, `harness_static_kem_pk`, `pair_psk`, `lan_hint`, `relay_account_bound`, `paired_at_ms`) encoded as JSON in Keychain under service `"sh.zdr.ios.paired-harnesses"`, account `<harness_id>`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, `kSecAttrSynchronizable = kCFBooleanFalse`.
  - **Harness Disk:** Store `PairedDeviceRecord` in `~/.zdr/paired-devices.json` with atomic `0600` permissions (matching `zdr-updater::write_secret_file_0600`).
  - **One-Tap Revocation (Either Side):**
    - iOS sends encrypted `RevokePairing` (`frame_type = 0x09`) containing `{ harness_id, device_id, revoked_at_ms, sig }` where `sig = ML-DSA-65.sign(C_sig_sk, "zdr-revoke-v1\0" || harness_id || "\0" || device_id || "\0" || revoked_at_ms_le8, context: "zdr-remote-v1-revoke")`, then **immediately deletes** the Keychain entry and zeroizes active session keys (even if offline!).
    - Harness deletes `device_id` from `paired-devices.json`, appends `device_id` to `~/.zdr/revoked-devices.json` (tombstone preventing accidental restore), sends `RevokePairing` if connected, and drops the socket immediately.

---

### 1.5 `zdr-remote/v1` Mutually Authenticated PQC Session Handshake & AEAD Framing

Once paired, every reconnect uses a 1-RTT mutually authenticated PQC handshake providing **quantum-resistant forward secrecy, static+ephemeral hybrid KEM security, 256-bit PSK DoS resistance, and mutual ML-DSA-65 identity verification**.

#### 1.5.1 Handshake Messages

1. **`ClientHello` (`C → H`, plaintext framing `frame_type = 0x10`):**
   - `C` generates fresh `client_nonce` (`32 B`), fresh ephemeral `C_eph` (`XWingMLKEM768X25519.OneTimePrivateKey` on iOS 27.0+ or `XWingMLKEM768X25519.PrivateKey` on iOS 26.0+), and encapsulates to pinned `H_static_kem_pk`: `(ss_static, kem_ct_to_harness) = H_static_kem_pk.encapsulate()`.
   - Canonical binary/CBOR-free fixed-field digest `ch_core`:
     `ch_core = "zdr-remote/v1\0" || hid_16 || len2_be(device_id) || device_id || client_nonce_32 || C_eph_pk_1216 || kem_ct_to_harness_1120 || client_ts_ms_be8`
   - `auth_tag = HMAC-SHA3-256(key: pair_psk, data: "zdr-remote-v1-ch-mac\0" || ch_core)` (`32 B`).
   - `client_sig = ML-DSA-65.sign(C_sig_sk, msg: SHA3_256("zdr-remote-v1-t1\0" || ch_core), context: "zdr-remote-v1-client-hello")` (`3,309 B`).
   - Wire JSON (base64url binary fields) inside WS Text/Binary handshake frame: `{ type: "client-hello", version: "zdr-remote/v1", harness_id, device_id, client_nonce, client_eph_kem_pk, kem_ct_to_harness, client_ts_ms, auth_tag, client_sig }`.
2. **Harness Verification & `ServerHello` (`H → C`, `frame_type = 0x11`):**
   - `H` checks (strict order — cheap checks first to block CPU DoS):
     1. Unauthenticated handshake rate limit (`8 req/s`, burst `16`, isolated from authenticated traffic).
     2. `device_id` exists in `paired-devices.json` and is NOT revoked.
     3. `abs(now_ms - client_ts_ms) <= 120_000` (anti-stale-replay guard; `H` also caches recent `client_nonce` values for 5 minutes).
     4. Constant-time `HMAC-SHA3-256` check on `auth_tag` using `pair_psk` — **rejects unauthenticated spoofers before touching lattice crypto!**
     5. Verify `client_sig` with paired `C_sig_pk` under context `"zdr-remote-v1-client-hello"`.
   - `H` decapsulates `kem_ct_to_harness` using `H_static_kem_sk` → `ss_static` (`32 B`).
   - `H` encapsulates to `client_eph_kem_pk` → `(ss_eph, kem_ct_to_client)` (`32 B`, `1,120 B`).
   - `H` generates fresh `server_nonce` (`32 B`).
   - Transcript hash:
     `sh_core = "zdr-remote/v1\0" || hid_16 || server_nonce_32 || kem_ct_to_client_1120`
     `th = SHA3_256("zdr-remote-v1-th\0" || SHA3_256(ch_core) || SHA3_256(sh_core))` (`32 B`).
   - `server_sig = ML-DSA-65.sign(H_sig_sk, msg: th, context: "zdr-remote-v1-server-hello")` (`3,309 B`).
   - Key derivation (see §1.5.2) produces `confirm_key`, `key_c2s`, `iv_c2s`, `key_s2c`, `iv_s2c`, `rekey_secret_0`.
   - `confirm_s = HMAC-SHA3-256(key: confirm_key, data: "zdr-remote-v1-server-finished\0" || th)`.
   - Sends `{ type: "server-hello", version: "zdr-remote/v1", harness_id, server_nonce, kem_ct_to_client, server_sig, confirm_s }`.
3. **Client Verification & `ClientFinished` (`C → H`, encrypted AEAD frame `epoch = 0, seq = 0, frame_type = 0x01`):**
   - `C` verifies `server_sig` against pinned `H_sig_pk` under context `"zdr-remote-v1-server-hello"`.
   - `C` decapsulates `kem_ct_to_client` with `C_eph` (destroying `C_eph` immediately!) → `ss_eph`.
   - `C` derives identical epoch-0 keys and verifies `confirm_s` in constant time.
   - `C` computes `confirm_c = HMAC-SHA3-256(key: confirm_key, data: "zdr-remote-v1-client-finished\0" || th)` and sends it inside the **first AEAD-encrypted binary frame** (`direction = 0x01`, `frame_type = 0x01`, `epoch = 0`, `seq = 0`).
   - `H` decrypts and verifies `confirm_c` in constant time. Only now does `H` transition the connection to `Authenticated` and emit `ServerEvent::Ready` in `epoch = 0, seq = 0, direction = 0x02, frame_type = 0x03`.

#### 1.5.2 Key Schedule (`HKDF-SHA3-256`)

```text
ikm_0           = ss_eph (32 B) || ss_static (32 B) || pair_psk (32 B)     // 96 bytes
prk_0           = HKDF-SHA3-256-Extract(salt: th_32, ikm: ikm_0)

// For any epoch e (4-byte big-endian u32):
key_c2s(e)      = HKDF-SHA3-256-Expand(prk_e, "zdr-remote-v1-c2s-key\0" || u32_be(e), 32)
iv_c2s(e)       = HKDF-SHA3-256-Expand(prk_e, "zdr-remote-v1-c2s-iv\0"  || u32_be(e), 12)
key_s2c(e)      = HKDF-SHA3-256-Expand(prk_e, "zdr-remote-v1-s2c-key\0" || u32_be(e), 32)
iv_s2c(e)       = HKDF-SHA3-256-Expand(prk_e, "zdr-remote-v1-s2c-iv\0"  || u32_be(e), 12)
rekey_secret(e) = HKDF-SHA3-256-Expand(prk_e, "zdr-remote-v1-rekey\0"   || u32_be(e), 32)
confirm_key     = HKDF-SHA3-256-Expand(prk_0, "zdr-remote-v1-confirm\0" || u32_be(0), 32)  // epoch 0 only
```

Immediately zeroize `ss_eph`, `ss_static`, `ikm_0`, `prk_0`, and `confirm_key` once epoch-0 directional keys are derived and `ClientFinished` completes.

#### 1.5.3 Binary AEAD Data Frame Format (`ChaCha20-Poly1305`)

Every post-handshake message rides inside a single WebSocket Binary frame (or 4-byte BE length-prefixed TCP frame):

```text
 0      2       3          4           5        9        17                  17+N            33+N
+------+-------+----------+-----------+--------+--------+-------------------+---------------+
| 0x5A | 0x01  | dir (1B) | type (1B) | epoch  |  seq   |    ciphertext     |  Poly1305 tag |
| 0x44 |       | 01 or 02 | 01..09    | (u32BE)| (u64BE)|     (N bytes)     |   (16 bytes)  |
+------+-------+----------+-----------+--------+--------+-------------------+---------------+
|<-------------------- 17-byte Header = AEAD AAD ------------------->|
```

- **`magic`:** `0x5A, 0x44` (`"ZD"`).
- **`version`:** `0x01`.
- **`dir`:** `0x01` (`Client → Harness`), `0x02` (`Harness → Client`). Peer MUST reject frames whose `dir` does not match the expected inbound direction (reflection attack prevention).
- **`type`:**
  - `0x01`: `ClientFinished` (`32 B` `confirm_c`)
  - `0x02`: `RemoteCommandEnvelope` UTF-8 JSON (`{ "request_id": String, "command": ClientCommand }`)
  - `0x03`: `ServerEvent` UTF-8 JSON (exact `zdr-types::ServerEvent` schema, optional `reply_to_request_id` wrapper — see §2.2)
  - `0x04`: `RekeyRequest` (`next_epoch_u32_be || new_eph_xwing_pk_1216`)
  - `0x05`: `RekeyResponse` (`next_epoch_u32_be || ct_rekey_1120`)
  - `0x06`: `KeepalivePing` (`8 B` monotonic ms)
  - `0x07`: `KeepalivePong` (`8 B` echoed ms)
  - `0x08`: `SessionClose` (UTF-8 reason code)
  - `0x09`: `RevokePairing` (UTF-8 JSON with `ML-DSA-65` revocation signature)
- **Max Plaintext Size:** `524,288 B` (`512 KiB`, matching `daemon.rs` `DefaultBodyLimit::max(512 * 1024)`). Max total binary frame size = `524,321 B` (`17 + 524,288 + 16`). Drop & close any oversized frame before allocation.
- **Deterministic Nonce Derivation (RFC 8446 §5.3 style — zero nonce-reuse risk):**
  ```text
  nonce[0..<4]  = iv_dir[0..<4]
  nonce[4..<12] = iv_dir[4..<12] XOR bigEndianBytes(seq)
  ```
- **Replay Window & Monotonic Sequence Security:**
  - Sender increments `send_seq` atomically per frame; MUST initiate rekey before `50,000` frames and MUST hard-abort encryption if `send_seq >= 1_000_000` (eliminating nonce wraparound by orders of magnitude).
  - Receiver maintains a 64-bit sliding `ReplayWindow` (`highestSeq: UInt64`, `bitmap: UInt64`, `initialized: Bool`):
    1. **Pre-AEAD check (`canAccept(seq)`):** Reject immediately if `seq` was already seen in the bitmap OR `seq + 64 <= highestSeq` (prevents CPU exhaustion from trivial replays). Over ordered WebSocket, optionally tighten to strict monotonic `seq > highestSeq`.
    2. **AEAD decrypt:** Authenticate full 17-byte header as `AAD` via `ChaChaPoly.open`.
    3. **Post-AEAD commit (`markAccepted(seq)`):** **ONLY advance `highestSeq` / `bitmap` AFTER `ChaChaPoly.open` succeeds!** (Advancing before authentication would allow an active network attacker to DoS the session by injecting a forged frame with `seq = UInt64.max`.)

#### 1.5.4 In-Session Post-Compromise Key Rotation

- **Triggers:** Soft rekey triggered automatically when `epoch_frames >= 50_000` OR `epoch_bytes >= 64 MiB` OR `epoch_age >= 30 minutes`. Hard close at `1,000,000` frames or `60 minutes` without rekey completion.
- **Protocol (inside active encrypted epoch `e`):**
  1. Initiator generates fresh ephemeral `XWingMLKEM768X25519` keypair `R_eph` and sends `RekeyRequest (0x04)`: `u32_be(e + 1) || R_eph.publicKey.rawRepresentation (1,216 B)`.
  2. Responder validates `next_epoch == e + 1`, encapsulates to `R_eph_pk` → `(ss_rekey, ct_rekey)`, replies `RekeyResponse (0x05)`: `u32_be(e + 1) || ct_rekey (1,120 B)`.
  3. Both compute:
     `prk_{e+1} = HKDF-SHA3-256-Extract(salt: rekey_secret(e), ikm: ss_rekey)`
     and derive fresh `key_c2s(e+1)`, `iv_c2s(e+1)`, `key_s2c(e+1)`, `iv_s2c(e+1)`, `rekey_secret(e+1)`, resetting `send_seq = 0` and `ReplayWindow` for epoch `e + 1`.
  4. Keep epoch `e` receive keys in a 5-second drain slot for already-in-flight frames, then zeroize epoch `e` keys and `rekey_secret(e)` unconditionally.

---

### 1.6 Deterministic Cross-Platform Interop Test Vectors (Swift 6.4.2 ↔ Rust `zdr-harness`)

Generated and verified directly on Apple Swift 6.4.2 `CryptoKit`. Both `ZDRCryptoTests` (Swift) and `zdr-remote` tests (Rust) MUST pass these exact vectors:

```text
# 1. XWingMLKEM768X25519 public key from 32-byte seed [0x01, 0x02, ..., 0x20]
XWING_PK_SHA3_256     = 2dd1fa09b2b71a824b31f12af701afee6984f5970c42f62f56e02f442f3b1bda

# 2. ML-DSA-65 public key from 32-byte seed [0x21, 0x22, ..., 0x40]
MLDSA65_PK_SHA3_256   = f049705c490a4623c00fd636d679d8a88b079d7d14e3266a8c8f588fdcab4aec

# 3. Pairing fingerprint fp = SHA3-256(mldsa65_pk || xwing_pk)
PAIR_FP_HEX           = 9c9dbe0dcd4d9074b951a13f15add58dddc2966fa6b2788cca846973b11118d2

# 4. HKDF-SHA3-256 (ikm = 0xAA * 96, salt = 0xBB * 32, epoch = 0)
#    info_key = "zdr-remote-v1-c2s-key\0" || 0x00000000
#    info_iv  = "zdr-remote-v1-c2s-iv\0"  || 0x00000000
HKDF_KEY_C2S          = fab867ce054e11a1252fb361984a2cc2fec1f53e6fcf7cc5fe86be571c933a94
HKDF_IV_C2S           = d5f3b9be1f4adb6287401e18

# 5. ChaCha20-Poly1305 frame at epoch = 0, seq = 42, dir = 0x01, type = 0x02
#    plaintext = {"request_id":"req-1","command":{"kind":"ping"}}
NONCE_SEQ42           = d5f3b9be1f4adb6287401e32
AAD_SEQ42             = 5a4401010200000000000000000000002a
CHACHA_CT_PLUS_TAG    = 9b604e2a71ece8e203c9c96d1adf6ce4c121e04de655fbfbd3fc95efb313d2640bc40c5e762baf3f7f73d33d8314c73958a9b9f3b3b1f4b7a8f7b3cd5c850f08

# 6. SAS derivation: SHA3-256("zdr-pair-v1-sas\0" || PAIR_FP || 0x11*32 || 0x22*32 || 0x33*32 || 0x44*32)
SAS_DIGEST            = 860219adf4eaeb8ebdecb00f84735f7771d632e80e75cb641f8e0b720f928167
SAS_CODE              = 284589
```

---

## 2. Three-Mode Transport Abstraction (Clean Swift 6 Protocols)

All remote-workbench UI screens (Threads, Streaming Trace, Diffs, Plan Review, Approvals, Worktrees) bind exclusively to a single actor-backed Swift 6 protocol (`HarnessTransport`), cleanly decoupled from Mode A (Loopback) vs Mode B (`zdr-remote/v1` PQC LAN/Tailscale/Relay). Direct cloud inference lives behind `CloudInferenceTransport` (Mode C).

### 2.1 Core Swift 6 Transport Protocols

```swift
import Foundation

public enum TransportConnectionState: Sendable, Equatable {
    case disconnected
    case connecting
    case handshaking
    case connected(serverVersion: String, zdrEnforced: Bool)
    case reconnecting(attempt: Int)
    case failed(TransportError)
}

public protocol HarnessTransport: Sendable {
    var mode: HarnessTransportMode { get }
    var stateStream: AsyncStream<TransportConnectionState> { get }
    var eventStream: AsyncThrowingStream<ServerEvent, Error> { get }

    func connect() async throws
    func disconnect() async
    func send(_ command: ClientCommand, requestID: String) async throws -> ServerEvent
}

public enum HarnessTransportMode: Sendable, Equatable {
    case loopback(host: String, port: UInt16)
    case remoteLAN(harnessID: String, endpoint: String)
    case remoteTailscale(harnessID: String, endpoint: String)
    case remoteBlindRelay(harnessID: String, roomID: String)
}

public protocol CloudInferenceTransport: Sendable {
    func fetchModels() async throws -> [ZdrModelInfo]
    func fetchAccount() async throws -> ZdrAccountProfile
    func fetchUsage() async throws -> ZdrUsageSummary
    func streamChatCompletion(_ request: CloudChatRequest) -> AsyncThrowingStream<CloudStreamEvent, Error>
}
```

### 2.2 Mode A: `LoopbackHarnessTransport` (Immediate Live iOS Simulator E2E)

Connects directly to `zdr-harness` `daemon.rs` (`zdr serve --port <p>` or `zdr-desktop`) over the Mac host's shared `127.0.0.1` loopback interface on iOS Simulator.

- **Hard Security Guards:**
  1. **Strict Loopback Enforcement:** Reject any `host` other than `"127.0.0.1"` or `"localhost"` before opening any socket. Mode A NEVER sends cleartext HTTP or bearer tokens over a real network interface.
  2. **Header Compliance (`SessionAuthenticator::verify_headers`):**
     - Set `Host: 127.0.0.1:<port>` explicitly on both `GET /v1/daemon/health`, `POST /v1/daemon/command`, and WS upgrade `GET /v1/daemon/events?token=<pctEncodedToken>`.
     - **Omit `Origin`** on native `URLSession` requests (so `daemon.rs` never sees an unexpected origin).
     - Set `Content-Type: application/json` and `Accept: application/json`.
  3. **Ephemeral Session:** Use `URLSessionConfiguration.ephemeral` with `urlCache = URLCache(memoryCapacity: 0, diskCapacity: 0)`, `httpCookieAcceptPolicy = .never`, `httpShouldSetCookies = false`.
  4. **Health & ZDR Pre-Check:** Probe `GET /v1/daemon/health` and verify `status == "ok"` AND `zdr_enforced == true`. Ignore `pqc_kex` in UI.
  5. **Ordered Connect Sequence:**
     - Open WebSocket `ws://127.0.0.1:<port>/v1/daemon/events?token=<urlEncodedToken>` FIRST.
     - Await first WS text frame == `ServerEvent.ready(zdrEnforced: true)` (fail closed if `zdrEnforced == false`).
     - Issue `POST /v1/daemon/command` with `{ "request_id": "req-<uuid>", "auth_token": token, "command": { "kind": "get-state", "session_id": null } }` to hydrate `WorkbenchState`.
  6. **Strict `deny_unknown_fields` & Bounds Pre-Validation:**
     - Custom `CodingKeys` matching `wire-schema-spec.md` §2.1 (preserving exact `snake_case` fields, `kebab-case` tagged enums, `eventType` on `EventData`, and the one `camelCase` exception on `SessionHeader`).
     - Client-side `validateBounds()` matching `ClientEnvelope::validate_bounds()`: `request_id` `1..=96` B, `auth_token` `32..=256` B, `submit-prompt` non-empty trimmed & `<= 262,144` B & `attachments.count <= 32`, `create-worktree` slug `<= 48` `[A-Za-z0-9-_]`, `list-workspace-files` query `<= 128` B, and **compile-time omission of `PermissionMode.dangerFullAccess`**.
  7. **Event Deduplication:** Deduplicate incoming `durable-event` frames by `"\(sessionID):\(event.seq)"`; reconcile authoritative `WorkbenchState` on `turn-end`, `approval-resolved`, and `session-created`.

### 2.3 Mode B: `RemotePQCHarnessTransport` (`zdr-remote/v1`)

Wraps the **exact same `ClientCommand` / `ServerEvent` JSON payloads** inside `zdr-remote/v1` PQC E2EE binary frames over three swappable carrier links. The upper protocol layer is 100% carrier-agnostic.

#### Encapsulated Application Payloads (Inside AEAD Frames)

- **Client → Harness (`frame_type = 0x02`):**
  ```json
  {
    "request_id": "req-550e8400-e29b-41d4-a716-446655440000",
    "command": { "kind": "submit-prompt", "session_id": "session-...", "prompt": "...", "attachments": [] }
  }
  ```
  *(No volatile `auth_token` field is needed — the paired device's `ML-DSA-65` identity + `pair_psk` + E2EE channel authenticates every command directly, and `zdr-remote` enforces the exact same `validate_bounds()` and `40 req/s` per-device GCRA rate limit before calling `harness.dispatch_untrusted_command`.)*
- **Harness → Client (`frame_type = 0x03`):**
  ```json
  {
    "reply_to": "req-550e8400-e29b-41d4-a716-446655440000",
    "event": { "kind": "workbench-state", "snapshot": { ... } }
  }
  ```
  *(`reply_to` is non-null for direct RPC replies/rejections and `null` for live unsolicited broadcast events like `stream-delta`, `durable-event`, `ready`. Allows multiplexed request/response + live event streaming over a single bidirectional E2EE WebSocket with zero head-of-line HTTP overhead!)*

#### Carrier 1: LAN / Bonjour Auto-Discovery (`NWBrowser`)

- **Service Type:** `_zdr-harness._tcp` in domain `"local."`.
- **Swift 6.4.2 Discovery API:**
  ```swift
  let browser = NWBrowser(
      for: .bonjourWithTXTRecord(type: "_zdr-harness._tcp", domain: "local."),
      using: .tcp
  )
  ```
- **Non-Sensitive TXT Record Schema (strictly zero PII, zero tokens, zero paths):**
  - `v=1` (protocol version)
  - `hid=<base64url16>` (opaque 16-byte `harness_id`)
  - `fp8=<8-hex-chars>` (first 4 bytes of `SHA3_256(H_sig_pk || H_static_kem_pk)` for instant matching against Keychain paired harnesses)
  - `kind=cli|desktop`
  - `name=<short-sanitized-label>` (max 32 chars)
- **Required `Info.plist` Keys (Plain-English, Non-Disclosure Compliant):**
  - `NSLocalNetworkUsageDescription`: `"Find and connect to your paired ZDR computer on the local network."`
  - `NSBonjourServices`: `["_zdr-harness._tcp"]`
- **Trust Boundary:** Bonjour results are treated as **completely untrusted discovery hints**. Connecting to a discovered endpoint ALWAYS performs the full `zdr-remote/v1` handshake verified against the Keychain-pinned `H_sig_pk`, `H_static_kem_pk`, and `pair_psk`. A rogue LAN advertiser cannot impersonate a paired computer.

#### Carrier 2: Tailscale / WireGuard Direct Private IP

- Connects to `ws://<private-ip>:<port>/v1/remote/ws` over `100.64.0.0/10`, RFC 1918, or IPv6 ULA.
- Even over WireGuard/Tailscale, the full `zdr-remote/v1` PQC E2EE handshake & AEAD framing run end-to-end inside the WebSocket — zero reliance on outer VPN transport trust.
- `NSAllowsLocalNetworking = true` in `Info.plist` permits local/private socket connections while ATS continues to enforce HTTPS/TLS 1.3 for all public internet hosts!

#### Carrier 3: Blind Zero-Knowledge Relay (`wss://api.zdr.sh/v1/remote/relay`)

- **Connection:** Hardcoded `wss://api.zdr.sh/v1/remote/relay?room=<relay_room_id>&role=client` over **mandatory TLS 1.3** (`sec_protocol_options_set_min_tls_protocol_version(..., .TLSv13)` / `URLSessionConfiguration.tlsMinimumSupportedProtocolVersion = .TLSv13`).
- **Relay Authentication:** `Authorization: Bearer <zdr_api_key>` (proves both ends belong to the same ZDR.sh account, preventing unauthenticated relay abuse).
- **Opaque Room ID:** `relay_room_id = hex(SHA3_256("zdr-relay-room-v1\0" || hid_16 || device_id_utf8))` (`64` hex chars).
- **Zero-Knowledge Guarantee:**
  - The relay server sees ONLY: `(account_id, opaque_room_id, role, binary_frame_length)`.
  - Every WebSocket message forwarded is an opaque `zdr-remote/v1` handshake or `ChaCha20-Poly1305` encrypted binary frame (`<= 544 KiB`).
  - Even a fully compromised relay server (or subpoenaed TLS terminator) **cannot read, forge, modify, or replay** any prompt, response, diff, or approval decision, because it lacks `H_sig_sk`, `C_sig_sk`, `H_static_kem_sk`, `C_eph`, and `pair_psk`.
  - Relay logs zero payloads, buffers zero frames offline, and tears down the room immediately when either peer disconnects.

#### Carrier Priority & Seamless Failover

When connecting to a paired harness, `RemotePQCHarnessTransport` races/prefers:
1. Direct Bonjour LAN endpoint (lowest latency, zero internet egress)
2. Saved Tailscale/LAN IP hint (`2.5s` connect budget)
3. Blind Zero-Knowledge Relay (`wss://api.zdr.sh/v1/remote/relay`, if user is signed in to ZDR.sh and relay is enabled on the harness)

---

### 2.4 Mode C: `ZDRCloudTransport` (Direct Stateless ZDR.sh Cloud Inference)

Connects directly to `https://api.zdr.sh` and `https://zdr.sh` with **unconditional Zero-Data-Retention enforcement**.

#### Network & TLS Hardening
- **`TransportSecurity.tlsRequiredExceptLoopback`:** Hard-fail any non-HTTPS URL unless host is `127.0.0.1` / `localhost` in `#if DEBUG` tests.
- **`URLSessionConfiguration` (Mandatory Factory):**
  ```swift
  public enum ZDRURLSessionFactory {
      public static func makeEphemeralTLS13Session(
          delegate: URLSessionDelegate? = nil,
          timeoutIntervalForRequest: TimeInterval = 60,
          timeoutIntervalForResource: TimeInterval = 300
      ) -> URLSession {
          let config = URLSessionConfiguration.ephemeral
          config.tlsMinimumSupportedProtocolVersion = .TLSv13
          config.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 0)
          config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
          config.httpCookieAcceptPolicy = .never
          config.httpShouldSetCookies = false
          config.waitsForConnectivity = false
          config.timeoutIntervalForRequest = timeoutIntervalForRequest
          config.timeoutIntervalForResource = timeoutIntervalForResource
          return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
      }
  }
  ```
- **API & Auth Endpoints:**
  - RFC 8628 Device Login: `POST https://zdr.sh/api/cli/device` (`{"client_name": "ZDR iOS"}`) → verify `verification_uri_complete` strictly has `scheme == "https"` AND `host == "zdr.sh"` AND `path.hasPrefix("/app/device")` BEFORE opening `ASWebAuthenticationSession` / `SFSafariViewController` (blocks phishing/open-redirect attacks). Poll `POST https://zdr.sh/api/cli/device/token` respecting `428`, `429` + `Retry-After`, `403`, `400`, `409` (with `404` fallback to `https://api.zdr.sh/v1/cli/login` and `/v1/cli/tokens`).
  - Manual `zdr-...` API key entry (validated format, trimmed, stored in Keychain `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, `kSecAttrSynchronizable = false`).
  - Logout: `POST https://api.zdr.sh/v1/cli/logout` + immediate Keychain wipe.
  - Catalog / Profile / Usage: `GET /v1/models`, `GET /v1/me`, `GET /v1/usage` (always sending `Authorization: Bearer <key>` and `X-ZDR-Zero-Retention: true`).
  - Streaming Chat: `POST https://api.zdr.sh/v1/chat/completions` with `Accept: text/event-stream`, `X-ZDR-Zero-Retention: true`, `Idempotency-Key: zdr-req-<uuid-v4>`.

#### Fail-Closed ZDR Verification Gate (Non-Negotiable)
Before yielding a **single** SSE byte to any ViewModel or UI:
1. Inspect `HTTPURLResponse.value(forHTTPHeaderField: "X-Token-Retention")`.
2. **MUST** equal `"zero"` or `"zdr"` (case-insensitive, trimmed). If missing, empty, or any other value → **cancel stream immediately, discard all received bytes, throw `ZDRTransportError.zdrRetentionUnverified`**.
3. Status mapping:
   - `401`: Invalid/revoked key → prompt re-authentication.
   - `402`: Insufficient prepaid EUR balance → surface billing link `https://zdr.sh/app/billing`.
   - `429`: Rate-limited → retry up to 3 times honoring `Retry-After` (capped at `5s`) with identical `Idempotency-Key`, unless `x-should-retry == "false"`.
   - `503` containing `"zdr_unavailable"`: **FAIL CLOSED IMMEDIATELY — DO NOT RETRY** (never fall back to a non-ZDR route).
   - `400` containing `"context"`: Context limit exceeded.
4. Parse `X-Token-Cost`, `X-Token-Saved`, `X-Token-Units`, `X-Token-Model`, `X-Token-Cache`, `X-Token-Notice`, `X-Request-Id` into `ZdrResponseMeta` (never display `pqc_kex`).

---

## 3. Complete Threat Model & Defense-in-Depth Controls for `zdr-ios`

### 3.1 Threat Matrix (STRIDE × Adversary Surface)

| Threat Surface | Concrete Attack Scenario | Defense-in-Depth Mitigation in `zdr-ios` |
|---|---|---|
| **Untrusted Network (LAN / Wi-Fi / Relay / Quantum)** | Passive HNDL capture, coffee-shop Wi-Fi MITM, rogue Bonjour advertiser, compromised blind relay forging/replaying approvals | `zdr-remote/v1` hybrid `XWingMLKEM768X25519` + `ML-DSA-65` + `pair_psk` + directional `ChaCha20-Poly1305` + post-auth `ReplayWindow` + 30m/50k-frame PQC rekey; TLS 1.3 mandatory off-loopback; zero trust in Bonjour TXT or relay |
| **Untrusted LLM Output** | Prompt injection in repo/web/MCP causing hidden shell command (`rm -rf /`), Unicode Bidi Trojan Source reversing `command_preview`, oversized stream DoS, markdown `zdr://` or `javascript:` link triggering pairing/XSS | Full untruncated scrollable `command_preview` + `cwd`, Bidi/Tag/ANSI sanitizer with visual warning badge, strict 512 KiB frame & 256 KiB prompt caps, markdown link allowlist (`https://` only with host preview), server-side `ApprovalBroker` MAC + `args_blake3` binding |
| **Untrusted QR Codes & Deep Links** | Malicious QR pointing to attacker's public server, expired/replayed pairing token, oversized payload crash, spoofed `verification_uri_complete` | Strict `PairingQRParser` allowlist (`zdr://pair/v1`), 512 B cap, 120s `exp` window, public IP rejection for `lan`, hardcoded relay host (`wss://api.zdr.sh/v1/remote/relay`), 6-digit SAS human check, hardcoded `https://zdr.sh/app/device` check for Device Login |
| **Accidental / Coerced High-Risk Approval** | Pocket tap or rushed tap approving `rm -rf`, `git push -f`, or `curl \| sh`; replay of old approval | Never auto-approve; never expose `danger-full-access`; mandatory server-clock `min_hold_ms` (`900ms` High / `1400ms` Critical) physical Hold-to-Confirm + fresh `LAContext` Face ID/Passcode gate (`reuseDuration = 0`); server consumes MAC atomically |
| **Physical / Local OS Forensics & Leakage** | App Switcher snapshot PNG on disk leaking prompts/diffs; iCloud backup exfiltrating local chat or keys; keyboard predictive text learning API keys; Universal Clipboard leaking copied secrets to nearby Mac; `OSLog` / crash logs leaking tokens | Opaque `#08080B` privacy veil on `scenePhase != .active`; encrypted on-device vault by default (RAM-only ephemeral is an option) excluded from iCloud (`isExcludedFromBackup = true`) + `NSFileProtectionComplete`; `URLCache(0,0)` + `.ephemeral` sessions; keyboard autocapitalization/autocorrection off on secrets; `UIPasteboard` `.localOnly` + 60s expiry; `SecretScanner` + `OSLog` `.private` redaction; one-tap cryptographic Burn |
| **Privilege Escalation via Rules** | Forging `AllowWithRule` on `bash` `tool-only` or High/Critical challenges or shell-chained prefixes | Client hides "Allow with rule" completely for `risk_tier >= .high` and `microvm_exec`; validates `command-prefix` (`4..=80` chars, no `; & \| \` $ > < \n \r`); harness `ApprovalBroker` independently enforces the exact same rule server-side |

---

### 3.2 Zero-Data-Retention (ZDR) On-Device Storage Model

1. **Default Mode — Encrypted On-Device Local Vault (Build 21):**
   - `HarnessCoordinator.historyPolicy` defaults to `.encryptedOnDevice` (and is reset to it by QA scenes). Cloud Agent threads and cached Remote Harness transcripts survive relaunches only as on-device ciphertext.
   - Stored in `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)` → `ZDRLocalVault/`.
   - **Encryption (Vault Format v2, `"ZDV2"`):** Every record gets a fresh ML-KEM-768 encapsulation; a per-record AEAD key is derived from the shared secret with HKDF-SHA3-256 and bound to the record ID. The private key is Secure Enclave-backed on hardware, with a Keychain-sealed software fallback. Each ciphertext is sealed with `ChaChaPoly` and AAD binding the record header.
   - **OS File Hardening (Applied at Directory & Every File Creation):**
     - `var values = URLResourceValues(); values.isExcludedFromBackup = true; try url.setResourceValues(values)` (`NSURLIsExcludedFromBackupKey`) — **NEVER backed up to iCloud or iTunes/Finder backups!**
     - `FileAttributeKey.protectionKey: FileProtectionType.complete` (`NSFileProtectionComplete`) — encrypted by iOS Data Protection whenever the device is locked.
   - **No Content Indexing; First-Party Diagnostics:**
     - Zero iCloud Drive, zero CloudKit, zero `CoreSpotlight` (`CSSearchableIndex`), zero `NSUserActivity` / Handoff, zero Siri/AppIntents prompt indexing. No third-party analytics/crash SDKs.
     - First-party error reports are **optional and off by default** (`errorReportingEnabled = false`). Beta/account policy never forces them on; the Settings toggle is always editable. When the user enables it, only scrubbed error summaries (tokens, emails, IPv4/IPv6 addresses and home paths removed, capped at 512 characters) are sent as error-only OTLP/HTTP JSON logs to `https://otel.zdr.sh/v1/logs`. Resource attributes are limited to service name/version, OS type/version, host architecture and release environment; log attributes are limited to `error.type` and `error.category`. There are no account/device/user identifiers, prompts, replies, context maps, crash or performance metrics, MetricKit subscriptions, or crash sentinels. `PrivacyInfo.xcprivacy` declares only Other Diagnostic Data as **unlinked** and non-tracking. The app privacy answers in App Store Connect must match.
2. **Optional RAM-Only Mode — Ephemeral In-Memory:**
   - Select `.ephemeralRAMOnly` in Settings to retain prompts/responses in volatile RAM only; no transcript content is written to the vault. `.autoBurn24Hours` is a third policy that removes encrypted transcripts after 24 hours. `UserDefaults` stores only non-sensitive UI preferences, never tokens, prompts, hosts, or keys.
3. **Global Network Cache Prohibition:**
   - At app startup (`ZDRApp.init()`): `URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)`.
   - Every `URLSession` uses `URLSessionConfiguration.ephemeral` with `urlCache = URLCache(memoryCapacity: 0, diskCapacity: 0)` and `requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData`.
4. **Instant One-Tap "Burn / Clear All" (`VaultBurnService`):**
   - Wipes all in-memory transcripts, stream buffers, drafts, and diff caches (overwriting mutable `Data` buffers with zeros before release).
   - **Cryptographic Erasure:** Deletes `vaultKey` from Keychain FIRST (immediately rendering any on-disk ciphertext irrecoverable even if a file delete fails), then removes `ZDRLocalVault/` recursively.
   - Calls `URLCache.shared.removeAllCachedResponses()`, cancels active tasks, and recreates ephemeral `URLSession`s.
   - Secondary destructive action ("Burn and sign out") additionally revokes all paired harnesses (`RevokePairing`), calls `POST /v1/cli/logout`, and deletes the ZDR API key from Keychain.

---

### 3.3 High/Critical `ApprovalChallenge` Security Controls

Every `ApprovalChallenge` arriving from `zdr-harness` is treated as a high-assurance security ceremony:

1. **Zero Auto-Approval & Zero `danger-full-access`:**
   - The app NEVER auto-approves any challenge and NEVER exposes or encodes `PermissionMode.dangerFullAccess`.
2. **Untruncated, Anti-Spoofing Presentation (`ApprovalSanitizer`):**
   - Display `consequence_headline`, `risk_tier`, `tool_name`, `sandbox_kind`, full `cwd`, and the **entire untruncated `command_preview`** inside a horizontally & vertically scrollable `SF Mono` recessed code well (never ellipsize `command_preview` with `...` where `; rm -rf /` could hide off-screen).
   - **Unicode / Trojan-Source / ANSI Sanitization (Display Layer Only — Never Mutate Raw Server MAC/Args!):**
     - Scan `command_preview`, `consequence_headline`, and `cwd` for:
       - Unicode Bidirectional control scalars (`U+202A...U+202E`, `U+2066...U+2069`, `U+200E`, `U+200F`, `U+061C`)
       - Unicode Tag characters (`U+E0000...U+E007F`, matching `zdr-policy::PromptInjectionGuard`)
       - Zero-width invisible scalars (`U+200B...U+200D`, `U+FEFF`, `U+00AD`)
       - C0/C1 control characters & ANSI CSI escape sequences (`\u{1B}[...`) except `\n` and `\t`
     - Replace every matched scalar with an explicit visible marker (e.g., `[U+202E]`) and render an amber/red warning notice: `"Hidden formatting characters were detected and revealed."`
3. **Server-Clock `min_hold_ms` Compliance + Physical Hold-to-Confirm:**
   - Risk hold thresholds (matching `zdr-types::RiskTier::required_hold_ms`):
     - `safe`, `low`, `medium`: `0 ms` (single tap Allow / Deny)
     - `high`: `max(challenge.minHoldMs, 900)` ms physical press-and-hold
     - `critical`: `max(challenge.minHoldMs, 1400)` ms physical press-and-hold
   - Because `zdr-harness`'s `ApprovalBroker::verify_and_consume` validates `server_now_ms - challenge.issued_at_ms >= challenge.min_hold_ms` on the **server clock**, holding locally for `>= min_hold_ms` guarantees satisfaction even with zero RTT.
   - Track remaining TTL (`challenge.expiresAtMs`) with a live countdown; once expired (5 minutes), disable Allow and show `"Request expired"`.
4. **Fresh Biometric Confirmation (`LocalAuthentication`) for High & Critical:**
   - When the user completes Hold-to-Confirm on a `high` or `critical` challenge, evaluate a **brand-new `LAContext()`** BEFORE sending `resolve-approval`:
     ```swift
     public actor BiometricApprovalGate {
         public func confirmHighRiskApproval(reason: String) async throws -> Bool {
             let context = LAContext()
             context.touchIDAuthenticationAllowableReuseDuration = 0 // Force fresh auth, never reuse unlock!
             context.localizedCancelTitle = "Cancel"
             var authError: NSError?
             guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
                 #if targetEnvironment(simulator)
                 // Simulator has no enrolled Face ID / Passcode by default; physical hold still enforced.
                 return true
                 #else
                 throw ApprovalGateError.deviceAuthenticationUnavailable
                 #endif
             }
             return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
         }
     }
     ```
   - On physical hardware without biometrics or passcode set, fail closed (`deviceAuthenticationUnavailable`) rather than silently bypassing authentication.
5. **Rule Grant Parity:**
   - Never offer `allow-with-rule` when `risk_tier >= .high` or `tool_name == "microvm_exec"`.
   - For `bash` at Low/Medium, only allow `command-prefix` (`4..=80` chars, no `; & | \` $ > < \n \r`, matching prefix boundary of `command_preview`).

---

### 3.4 iOS Privacy & OS Surface Hardening

1. **Background App Switcher Snapshot Redaction:**
   - Observe `@Environment(\.scenePhase)` at the root `WindowGroup`.
   - Whenever `scenePhase != .active` (`.inactive` or `.background`), overlay a full-screen opaque privacy screen (`#08080B` canvas + minimal `zdr.sh` wordmark, zero blur-transparency leak of underlying text) with `.allowsHitTesting(true)` and `.accessibilityHidden(false)` so iOS never writes sensitive chat/diff/key screenshots to `Library/SplashBoard/Snapshots/`.
2. **Keyboard & Autofill Isolation:**
   - On all credential/secret fields (API key, loopback token, pairing code): use `SecureField`, `.textInputAutocapitalization(.never)`, `.autocorrectionDisabled(true)`, `.keyboardType(.asciiCapable)` — preventing iOS keyboard learning caches (`Keyboard/dynamic-text.dat`) from memorizing secrets.
   - Offer an explicit setting `"Disable keyboard learning in composer"` (default ON in strict ephemeral mode) applying `.autocorrectionDisabled(true)` to the prompt composer when enabled.
3. **Zero Sensitive Data in `OSLog` & Client-Side `SecretScanner`:**
   - Every `Logger` call uses explicit `privacy: .private` or omits payloads completely. **Never log:** prompts, assistant replies, tool outputs, file diffs, bearer tokens, `pair_psk`, `pt`, `zdr://pair/v1` URIs, or `?token=` URLs.
   - Implement a Swift `SecretScanner` mirroring `zdr-policy::SecretScanner` (`zdr_...`, `duck-...`, `sk-...`, `ghp_`/`github_pat_`, `AKIA...`, `-----BEGIN ... PRIVATE KEY-----`, `Authorization: Bearer ...`) to scrub error banners and diagnostic exports before rendering.
4. **Safe Pasteboard (Auto-Expiring, Local-Only):**
   - Whenever the user copies an API key, pairing code, or sensitive snippet, write with:
     ```swift
     UIPasteboard.general.setItems(
         [[UTType.utf8PlainText.identifier: secret]],
         options: [
             .localOnly: true,
             .expirationDate: Date().addingTimeInterval(60)
         ]
     )
     ```
   - Blocks Universal Clipboard / Handoff broadcast over Bluetooth/Wi-Fi to nearby Apple devices and auto-wipes after 60 seconds.
5. **Untrusted Markdown / Link Guard:**
   - Parse LLM markdown links strictly: ONLY permit `https://` URLs to open externally, and show an inline/alert confirmation displaying the exact normalized host (decoding punycode `xn--` visibly) before invoking `openURL`. Block `javascript:`, `file:`, `data:`, `tel:`, `mailto:`, `sms:`, and `zdr://` links generated inside LLM output.

---

### 3.5 App Entitlements & `Info.plist` Security Profile

- **ATS (`NSAppTransportSecurity`):**
  - `NSAllowsArbitraryLoads`: **`false`** (MUST NEVER be enabled!)
  - `NSAllowsLocalNetworking`: **`true`** (allows Simulator loopback `127.0.0.1` and paired LAN/Tailscale private subnets while enforcing full HTTPS + TLS 1.3 for all public domains including `zdr.sh` and `api.zdr.sh`).
- **Permissions (Least Privilege, Requested Just-In-Time):**
  - `NSCameraUsageDescription`: `"Scan the pairing code shown on your computer."` (QR scanner only).
  - `NSFaceIDUsageDescription`: `"Unlock ZDR.sh and confirm sensitive actions on your paired computer."`
  - `NSLocalNetworkUsageDescription`: `"Find and connect to your paired ZDR.sh computer on the local network."`
  - `NSMicrophoneUsageDescription`: private on-device dictation only. The production engine is the embedded tinyASR C library with 38 local language packs; audio is resampled and processed in RAM, never uploaded, and no Apple Speech Recognition authorization is requested. `NSSpeechRecognitionUsageDescription` is declared with a calm on-device dictation explanation because App Store processing requires the purpose string while the binary still references Speech APIs. (Legacy Apple Speech backend code remains available to regression tests/explicit injection only.) tinyASR and its models are GPL-3.0-or-later; the app source is public at `https://github.com/ZDR-sh/zdr-ios`.
  - `NSPhotoLibraryAddUsageDescription`: save generated pictures; add-only access.
  - `NSRemindersFullAccessUsageDescription`: add confirmed reminders.
  - `NSCalendarsWriteOnlyAccessUsageDescription`: add confirmed calendar events.
  - `NSBonjourServices`: `["_zdr-harness._tcp"]`; local networking enabled, arbitrary loads disabled.
- **Custom URL Scheme:** `zdr` (for `zdr://pair/v1?...` deep links scanned via system Camera app — strictly routed through `PairingQRParser` with confirmation sheet, NEVER auto-pairing without explicit user SAS verification!).

---

### 3.6 Hard UI Non-Disclosure & PQC Compliance Gates (Automated Unit Tests)

Both compliance invariants are enforced as failing unit tests:

1. **`pqcStaticSourceCompliance` in `ZDRCryptoTests/ZDRCryptoVaultAndSecurityTests.swift` (Static Source Scanner):**
   - Walks all shipping `.swift` files under `Packages/ZDRKit/Sources/{ZDRCrypto,ZDRProtocol,ZDRDesignSystem}`, `ZDRApp/App`, and `ZDRLiveActivityExtension`, and asserts **zero matches** for:
     - `Curve25519.Signing`
     - `SecureEnclave.P256`
     - `\bP256\b`, `\bP384\b`, `\bP521\b`
     - `Insecure.SHA1`, `Insecure.MD5`
     - `TLSv10`, `TLSv11`, `TLSv12`
     - `dangerFullAccess` / `"danger-full-access"`
   - `UITextComplianceTests` separately checks `Info.plist` requires ATS and keeps `NSAllowsArbitraryLoads` off.
2. **`UITextComplianceTests` (Hard Non-Disclosure & Anti-Slop Scanner):**
   - Walks all SwiftUI Views, `Localizable.xcstrings`, accessibility labels, error descriptions (`LocalizedError.errorDescription`), and `Info.plist` user strings and asserts **zero occurrences** of:
     - **Banned crypto/internal identifiers (case-insensitive):** `X25519MLKEM768`, `XWingMLKEM768X25519`, `X-Wing`, `XWing`, `ML-DSA-65`, `ML-DSA`, `MLDSA`, `ML-KEM-768`, `ML-KEM`, `MLKEM`, `ChaCha20`, `ChaChaPoly`, `Poly1305`, `HKDF`, `SHA3`, `BLAKE3`, `PQC`, `post-quantum`, `FIPS 203`, `FIPS 204`, `CNSA`, `Shirudo`, `DSH v4`, `\bDSH\b`, `DGX Spark`, `Pico v2`, raw HTTP paths (`/v1/daemon/`, `/v1/chat/completions`, `/api/cli/device`).
     - **Banned AI-slop punctuation & decoration:** em dash (`—`, `U+2014`), trailing arrow (`→`, `U+2192`), decorative Unicode emojis in UI copy.
   - **Approved Plain-English Copy Replacements:**

| Internal Security Concept | Approved User-Facing iOS Copy |
|---|---|
| `zdr-remote/v1` PQC E2EE session | `"End-to-end encrypted"` / `"Private connection"` |
| `SecureEnclave.MLDSA65` identity | `"Device key protected on this iPhone"` |
| 6-digit `SHA3-256` SAS verification | `"Confirm this code matches your computer"` |
| `X-Token-Retention: zero` verified | `"Zero data retention verified"` |
| `X-Token-Retention` missing/invalid | `"Private serving could not be verified. Request blocked."` |
| `LAContext` + Hold-to-Confirm | `"Hold to approve"` / `"Confirm with Face ID"` |
| Ephemeral ZDR vault burn | `"Clear session"` / `"Erase local data"` |
