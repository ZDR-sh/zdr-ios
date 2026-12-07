# RFC: `zdr-remote/v1` — Mutually Authenticated PQC Remote Control Bridge for `zdr-ios`

## Summary

Add an opt-in, zero-trust remote-control module (`crates/zdr-remote` or `zdr-harness::remote`) plus CLI (`zdr remote ...`) and Desktop ("Remote Devices" sheet) integration so `ZDR-sh/zdr-ios` can securely control a running `zdr-cli` or `zdr-desktop` harness over:
1. **LAN / Bonjour (`_zdr-harness._tcp.local.`)**
2. **Tailscale / WireGuard private IP**
3. **Optional Blind Zero-Knowledge Relay (`wss://api.zdr.sh/v1/remote/relay`)**

The existing loopback `daemon.rs` (`127.0.0.1`) remains strictly loopback-only and untouched; `zdr-remote/v1` wraps the **exact existing `ClientCommand` and `ServerEvent` types** in an end-to-end encrypted Post-Quantum channel with **zero new cryptography dependencies** in `zdr-harness`.

---

## Non-Negotiable Security & Product Invariants

1. **Strict PQC Only (Zero Ed25519, Zero P-256/P-384/P-521):**
   - Identity signatures: **NIST FIPS 204 `ML-DSA-65`** (`fips204::ml_dsa_65`, already in workspace `Cargo.toml`).
   - Hybrid key encapsulation: **IETF `XWingMLKEM768X25519`** (`fips203::ml_kem_768` + `x25519-dalek` + `sha3::Sha3_256` combiner — bit-for-bit verified against Apple iOS 26/27 `CryptoKit.XWingMLKEM768X25519`!).
   - KDF / MAC / Transcript: **`SHA3-256`**, **`HMAC-SHA3-256`**, RFC 5869 **`HKDF-SHA3-256`** (`sha3 = "0.10"`, `BLOCK_SIZE = 136`).
   - Stream AEAD: **`ChaCha20-Poly1305`** (`chacha20poly1305 = "0.10"`) with deterministic XOR monotonic nonces.
   - `unsafe_code = "forbid"`, `zeroize` on all secret key structs, constant-time comparisons via `subtle::ConstantTimeEq`.
2. **Zero Unencrypted LAN Exposure:** Never bind `daemon.rs` HTTP endpoints to `0.0.0.0`. The optional remote listener (`--bind-lan`) serves ONLY `/v1/remote/ws` which speaks `zdr-remote/v1` exclusively.
3. **Zero Crypto Jargon in User-Facing CLI / Desktop UI:** Never print `XWingMLKEM768X25519`, `ML-DSA-65`, `ML-KEM`, `PQC`, `HKDF`, or `SHA3` in user-facing copy. Use plain English (`"Paired device"`, `"Match code"`, `"End-to-end encrypted"`).

---

## 1. Proposed Crate & Module Layout

Add workspace member `crates/zdr-remote` (depending on `zdr-types`, `zdr-policy`, `fips203`, `fips204`, `x25519-dalek`, `sha3`, `chacha20poly1305`, `subtle`, `zeroize`, `axum`, `tokio`, `base64`, `hex`, `serde`, `serde_json`, `chrono`, `uuid`, `thiserror`, `rand` — **all already in workspace `Cargo.toml`!**):

- `crates/zdr-remote/src/crypto.rs` — `XWingKeypair`, `xwing_encaps`, `xwing_decaps`, `hkdf_sha3_256`, `hmac_sha3_256`, `MlDsa65Identity`, `SessionCipher` (`ChaCha20-Poly1305` + `ReplayWindow`), `compute_sas_6digit`.
- `crates/zdr-remote/src/pairing.rs` — QR payload builder (`zdr://pair/v1?...`), `PairInit` / `PairResponse` / `PairConfirm` / `PairComplete` state machine (120s single-use TTL), `~/.zdr/paired-devices.json` (`0600`) & `~/.zdr/revoked-devices.json`.
- `crates/zdr-remote/src/protocol.rs` — `ClientHello` / `ServerHello` / `ClientFinished` handshake, 17-byte AAD binary frame codec, in-session `RekeyRequest` / `RekeyResponse`, `RevokePairing`.
- `crates/zdr-remote/src/server.rs` — Axum WebSocket route `/v1/remote/ws`, per-device GCRA rate limiter (40 req/s, burst 80; isolated unauth bucket 8 req/s, burst 16), dispatch to `Arc<Harness>::dispatch_untrusted_command(cmd)` + `harness.subscribe()` fan-out.
- `crates/zdr-remote/src/relay_client.rs` — Outbound TLS 1.3 PQC WebSocket connector to `wss://api.zdr.sh/v1/remote/relay?room=<hex64>&role=harness` with `Authorization: Bearer <zdr_api_key>`.
- `crates/zdr-remote/src/bonjour.rs` — Opt-in `_zdr-harness._tcp.local.` advertisement (`v=1`, `hid`, `fp8`, `kind`, `name` TXT keys; zero tokens/paths).

---

## 2. Exact Rust Wire Compatibility Reference

### 2.1 X-Wing Combiner (`draft-connolly-cfrg-xwing-kem` — Verified Against Apple CryptoKit)

```rust
use sha3::{Digest, Sha3_256};

const XWING_LABEL: [u8; 6] = [0x5c, 0x2e, 0x2f, 0x2f, 0x5e, 0x5c]; // "\.//^\"

/// Public key wire format (1,216 B): mlkem768_ek (1,184 B) || x25519_pk (32 B)
/// Ciphertext wire format (1,120 B): mlkem768_ct (1,088 B) || x25519_ct (32 B)
pub fn xwing_combiner(
    ss_m: &[u8; 32],
    ss_x: &[u8; 32],
    ct_x: &[u8; 32],
    pk_x: &[u8; 32],
) -> [u8; 32] {
    let mut h = Sha3_256::new();
    h.update(ss_m);
    h.update(ss_x);
    h.update(ct_x);
    h.update(pk_x);
    h.update(XWING_LABEL);
    h.finalize().into()
}
```

### 2.2 Pure-Rust RFC 5869 `HMAC-SHA3-256` & `HKDF-SHA3-256` (`BLOCK_SIZE = 136`)

```rust
use sha3::{Digest, Sha3_256};
use zeroize::Zeroizing;

const SHA3_256_BLOCK_SIZE: usize = 136;

pub fn hmac_sha3_256(key: &[u8], data: &[u8]) -> [u8; 32] {
    let mut k_block = Zeroizing::new([0u8; SHA3_256_BLOCK_SIZE]);
    if key.len() > SHA3_256_BLOCK_SIZE {
        let hashed: [u8; 32] = Sha3_256::digest(key).into();
        k_block[..32].copy_from_slice(&hashed);
    } else {
        k_block[..key.len()].copy_from_slice(key);
    }
    let mut ipad = Zeroizing::new([0x36u8; SHA3_256_BLOCK_SIZE]);
    let mut opad = Zeroizing::new([0x5cu8; SHA3_256_BLOCK_SIZE]);
    for i in 0..SHA3_256_BLOCK_SIZE {
        ipad[i] ^= k_block[i];
        opad[i] ^= k_block[i];
    }
    let mut inner = Sha3_256::new();
    inner.update(&*ipad);
    inner.update(data);
    let inner_hash: [u8; 32] = inner.finalize().into();

    let mut outer = Sha3_256::new();
    outer.update(&*opad);
    outer.update(inner_hash);
    outer.finalize().into()
}

pub fn hkdf_sha3_256_extract(salt: &[u8], ikm: &[u8]) -> [u8; 32] {
    let effective_salt: &[u8] = if salt.is_empty() { &[0u8; 32] } else { salt };
    hmac_sha3_256(effective_salt, ikm)
}

pub fn hkdf_sha3_256_expand(prk: &[u8; 32], info: &[u8], out_len: usize) -> Vec<u8> {
    assert!(out_len <= 255 * 32);
    let mut out = Vec::with_capacity(out_len);
    let mut prev: &[u8] = &[];
    let mut prev_buf = [0u8; 32];
    let mut counter: u8 = 1;
    while out.len() < out_len {
        let mut msg = Vec::with_capacity(prev.len() + info.len() + 1);
        msg.extend_from_slice(prev);
        msg.extend_from_slice(info);
        msg.push(counter);
        prev_buf = hmac_sha3_256(prk, &msg);
        prev = &prev_buf;
        let take = (out_len - out.len()).min(32);
        out.extend_from_slice(&prev_buf[..take]);
        counter = counter.saturating_add(1);
    }
    out
}
```

### 2.3 Wire Structs & Binary Frame Header

- **17-byte Binary Frame Header (passed verbatim as `ChaCha20-Poly1305` AAD):**
  `[0x5A, 0x44, 0x01, dir (0x01=C2H | 0x02=H2C), frame_type (0x01..0x09), epoch_u32_be (4B), seq_u64_be (8B)]`
  followed by `ciphertext || poly1305_tag (16B)` (max plaintext `524,288 B`).
- **Nonce:** `iv_dir XOR (0x00000000 || seq_u64_be)`.
- **Application Envelope (`frame_type = 0x02`, `#[serde(deny_unknown_fields)]`):**
  ```rust
  #[derive(Debug, Clone, Serialize, Deserialize)]
  #[serde(deny_unknown_fields)]
  pub struct RemoteCommandEnvelope {
      pub request_id: String,
      pub command: zdr_types::ClientCommand,
  }
  ```
- **Server Event Envelope (`frame_type = 0x03`):**
  ```rust
  #[derive(Debug, Clone, Serialize, Deserialize)]
  pub struct RemoteEventEnvelope {
      #[serde(skip_serializing_if = "Option::is_none")]
      pub reply_to: Option<String>,
      pub event: zdr_types::ServerEvent,
  }
  ```
- **Paired Device Storage (`~/.zdr/paired-devices.json`, mode `0600`):**
  ```rust
  #[derive(Clone, Serialize, Deserialize)]
  pub struct PairedDeviceRecord {
      pub device_id: String,
      pub device_name: String,
      pub ml_dsa_65_pk_hex: String, // 1,952 bytes hex
      pub pair_psk_hex: String,     // 32 bytes hex (zeroized on Drop)
      pub paired_at_ms: i64,
      pub last_seen_ms: Option<i64>,
  }
  ```
- **Harness Identity Storage (`~/.zdr/remote-identity.json`, mode `0600`):**
  Persistent `harness_id` (`16 B`), `ML-DSA-65` keypair (`H_sig`), and static `XWingMLKEM768X25519` keypair (`H_static_kem`).

---

## 3. CLI (`zdr-cli`) & Desktop (`zdr-desktop`) Surface

### `zdr-cli` Subcommands
- `zdr remote pair [--lan] [--relay] [--port <p>]`
  - Starts temporary 120s pairing window, renders terminal QR code for `zdr://pair/v1?...`, prints the 6-digit match code once `PairInit` arrives, prompts `Confirm codes match? [y/N]`, saves device on approval.
- `zdr remote serve [--bind-lan] [--relay] [--port <p>]`
  - Starts the `zdr-remote/v1` WebSocket bridge attached to the active harness (with optional Bonjour `_zdr-harness._tcp.local.` advertisement and/or outbound blind relay connection).
- `zdr remote list` — Lists paired devices (`device_id`, `device_name`, paired date, last seen).
- `zdr remote revoke <device_id>` — Revokes device, drops active connection, writes tombstone.

### `zdr-desktop` ("Remote Devices" Sheet)
- Single clean hairline-divided sheet accessible from Settings:
  - Toggle: `"Allow paired devices"` (off by default).
  - Button: `"Pair iPhone"` → displays crisp QR code with 120s countdown, then transitions to large tabular monospace 6-digit match code (`XXX XXX`) with `"Codes match"` / `"Cancel"` buttons.
  - List of paired devices with connection dot and one-click `"Disconnect and remove"` revocation button.
  - Zero crypto jargon anywhere in labels or descriptions.

---

## 4. Companion Blind Relay, Failover & Reliability Contract (`RackDuck/rackduckai`)

### 4.1 Blind Zero-Knowledge Relay Endpoint (`api.zdr.sh`)
- **Endpoint:** `GET wss://api.zdr.sh/v1/remote/relay?room=<64-hex>&role=harness|client` (hardcoded origin `wss://api.zdr.sh`, TLS 1.3 minimum, `Origin` omitted on native clients).
- **Authentication & Isolation:** `Authorization: Bearer <zdr_api_key>` validated against the ZDR account key store (`d.Keys`). Both `harness` and `client` sockets MUST authenticate to the **exact same `account_id`** and match the exact `64`-char lowercase hex `room` (`^[0-9a-f]{64}$`). HTTP `401`/`403` terminates client reconnect immediately (never looping on an invalid or revoked key).
- **Room Derivation Formulas (Domain-Separated `SHA3-256` -> 64 lowercase hex chars):**
  - **Pairing Room (single-use 120s ceremony over relay):**
    ```text
    pair_room_id = hex(SHA3_256("zdr-pair-room-v1\0" || relay_16))
    ```
    where `relay_16` is the 16-byte secret carried in the QR `relay=` base64url parameter (`zdr://pair/v1?...`). The raw `relay_16` bytes are NEVER placed in the URL query string.
  - **Authenticated Session Room (paired device reconnect over relay):**
    ```text
    session_room_id = hex(SHA3_256("zdr-relay-room-v1\0" || hid_16 || device_id_utf8))
    ```
    where `hid_16` is the 16-byte raw harness ID and `device_id_utf8` is the branded client ID (`ios-<32hex>`).
- **Zero-Knowledge Forwarding Behavior:**
  - Pure in-memory stateless WebSocket frame forwarder supporting both JSON text pairing/handshake frames and opaque E2EE binary frames (`<= 544 KiB` / `557,056 B` per frame; `1009 Message Too Big` if exceeded).
  - **Zero disk persistence, zero payload buffering across reconnects, zero payload inspection, zero payload or query-string logging** (Caddy strips query strings and auth headers via `log_filter`).
  - Rate limit: `40 frames/sec` (burst `80`) per room; bounded concurrent rooms per account.
  - Server WebSocket Ping/Pong keepalive every `30s` (disconnect stale peer after `15s` missed pong) and periodic key-revocation re-check.
  - **Immediate dual-teardown:** When either `harness` or `client` disconnects, sends a close frame, fails keepalive, or has its Bearer key revoked, the relay immediately closes the paired peer socket and destroys the in-memory room slot.

### 4.2 Carrier Ordering, Failover & Off-LAN Pairing (`zdr-ios`)
- **Pairing (`RemotePairingClient.beginPairing`):**
  1. Direct LAN / Tailscale (`ws://<lan>/v1/remote/ws`) with a **`2.5s` connect + handshake failover budget** whenever a Blind Relay fallback candidate is also available.
  2. Off-LAN Blind Relay (`wss://api.zdr.sh/v1/remote/relay?room=<pair_room_id>&role=client` with `Authorization: Bearer <zdr_api_key>`, strict TLS 1.3, `6.0s` connect budget) when `qr.relayRoomID != nil` and signed into ZDR Cloud — or Relay-only when `qr.lanEndpoint == nil` or `.privateRelayOnly` is selected.
- **Session Transport (`RemotePQCHarnessTransport`) & `PairedHarnessConnectionPreference`:**
  - `.automatic`:
    1. Bonjour LAN (`2.0s` budget)
    2. Saved LAN / Tailscale hint (`2.5s` budget)
    3. Blind Relay (`wss://api.zdr.sh/v1/remote/relay?room=<session_room_id>&role=client`, strict TLS 1.3 + Bearer auth, `6.0s` budget)
  - `.privateRelayOnly` (`.relayOnly`): Strictly Blind Relay ONLY — zero LAN/Bonjour/Tailscale sockets opened.

### 4.3 Active Encrypted Heartbeat, `NWPathMonitor` & Bounded Auto-Reconnect
- **Encrypted Application Keepalive:** Client sends encrypted `KeepalivePing` (`0x06`, 8-byte big-endian `now_ms`) every **`25s`** and expects an encrypted `KeepalivePong` (`0x07`) within **`12s`**. Missing a pong closes the stale black-holed link immediately so cellular NAT / sleep / Caddy idle timeouts never hang silently.
- **Bounded Jittered Exponential Backoff:** Transient link loss transitions `.connected` -> `.reconnecting(attempt:)` with backoff **`1s -> 2s -> 4s -> 8s -> 15s`** (`±15%` jitter, capped at `15s`). Explicit `disconnect()`, `RevokePairing` (`0x09` / `.peerRevoked`), `.unauthorized` (`401`/`403`), and `.zdrRetentionUnverified` terminate permanently without reconnecting.
- **`NWPathMonitor` Network Transitions & State Re-Hydration:**
  - Switching Wi-Fi -> 5G while on LAN immediately fails over to Blind Relay without waiting for keepalive expiry; switching interfaces while on Blind Relay sends an immediate short-timeout keepalive probe; returning online during backoff wakes the reconnect timer immediately.
  - Every reconnect transition back to `.connected` automatically dispatches `get-state` (`refreshWorkbenchState()`) so streamed replies, tool calls, and pending approvals are never missed across Wi-Fi <-> 5G transitions.

---

## 5. Cross-Language Acceptance Test Checklist

- [ ] Rust unit test reproduces **exact** Swift `CryptoKit` test vectors in §1.6 (`PAIR_FP_HEX`, `HKDF_KEY_C2S`, `HKDF_IV_C2S`, `NONCE_SEQ42`, `CHACHA_CT_PLUS_TAG`, `SAS_CODE = 284589`).
- [ ] Rust `fips204::ml_dsa_65` signature verifies under Swift `CryptoKit.MLDSA65.PublicKey.isValidSignature(_:for:context:)` and vice versa.
- [ ] Rust `xwing_encaps` decapsulates identically under Swift `CryptoKit.XWingMLKEM768X25519.PrivateKey.decapsulate` and vice versa.
- [ ] `ReplayWindow` rejects duplicate/stale frames and does NOT advance window on forged/invalid AEAD tags.
- [ ] Revoked `device_id` fails closed immediately on `ClientHello` before any command dispatch.
- [ ] `ApprovalChallenge` High/Critical `min_hold_ms` (`900ms`/`1400ms`) and `PermissionMode::DangerFullAccess` rejection behave identically over `zdr-remote/v1` and local `daemon.rs`.
- [ ] Zero forbidden crypto terms or em-dashes in CLI/Desktop pairing UI strings.
