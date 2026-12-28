# App Review Notes - 0.1.0 (29)

Prepared for the App Store version submission. These notes and the demo
credentials belong in App Store Connect's **App Review Information** (do not
commit a live API key).

## Review contact

- Product: ZDR.sh iOS (`sh.zdr.ios`), native client for the privacy-first
  ZDR.sh inference, Cloud Sandboxes and secure remote devices.
- Site: <https://zdr.sh>
- Support: support@rackduck.com
- Privacy policy: <https://zdr.sh/legal/privacy>
- Terms: <https://zdr.sh/legal/terms>

## Demo access

- Tap **Continue without signing in** to explore the local canvas and setup
  guide without an account.
- For usage and Cloud Sandboxes, open the sidebar -> **Account** -> **Sign in
  with ZDR.sh** and approve the browser sign-in (passkey, password, Google or
  GitHub work there). Reviewers who cannot complete a browser login can use the
  explicitly secondary **Advanced: use an API key** path and paste the App
  Review API key supplied in App Store Connect.
- The hosted Agent surface was removed in Builds 28-30 (including its underlying
  protocol models, transport, store and notifier in Build 30), and the legacy
  native admin console was removed in Build 29. Owner/admin accounts open the web admin console at
  `https://zdr.sh/admin` from **Settings -> Open admin console**; the row is
  hidden for accounts without an owner/admin role.

## Suggested review path

1. Launch the app, complete or skip onboarding (**Continue without signing
   in**), and verify the calm single-canvas conversation surface, the emerald
   ZDR.sh wordmark and Settings. Confirm Hosted agent and the native admin
   console no longer appear.
2. Sign in with **Sign in with ZDR.sh** (passkey first), or use the secondary
   **Advanced: use an API key** path with the demo API key. Confirm Account
   shows the plan, balance and usage, and open **Cloud Sandboxes**.
3. In **Settings -> Paired devices**, choose **Pair new device**. Scan or paste
   the signed invitation, check the verification code, tap **Pair <computer
   name>**, and confirm the success screen reads **Paired with <computer
   name>**. Revoke the device afterward from Settings.
4. If the demo account has an owner/admin role, **Settings -> Open admin
   console** opens `https://zdr.sh/admin` in an in-app Safari view. No native
   admin credentials are collected inside the app.
5. In **Settings -> Privacy and security**, confirm **Send error reports** is
   off by default and can be toggled by the user. When on, only scrubbed error
   summaries are sent; no prompts, replies, account/device IDs, keys, files,
   crash metrics or performance metrics are collected. Beta status never turns
   it on.
6. In **Settings -> Notifications**, enable alerts and confirm local reply,
   approval and optional sale/deposit/plan admin alerts for signed-in
   owner/admin accounts. The app requests the Time Sensitive Notifications
   capability so urgent alerts can break through Focus.
7. In **Settings -> Manage or delete account**, the system browser opens
   `https://zdr.sh/app/settings?tab=privacy` where the signed-in web account
   can be deleted. This browser hand-off is intentional because account
   deletion is a cookie-session, step-up flow on the web account.
8. Settings -> Privacy policy, Terms of service and Support open the canonical
   zdr.sh pages.
9. Dictation is built into the composer with no speech settings: the embedded
   tinyASR engine detects the language automatically and processes audio
   on-device. The app asks only for Microphone permission, not Apple Speech
   Recognition. See `THIRD_PARTY_NOTICES.md` for GPL-3.0 notices.

## Data collection and privacy

The app's `PrivacyInfo.xcprivacy` declares only **Other Diagnostic Data**,
unlinked to the user, non-tracking, and used for app functionality. Error
reporting is optional and off by default; when the user enables it, the app
sends error-only OTLP/HTTP JSON logs to `https://otel.zdr.sh/v1/logs` with
resource attributes service name/version, OS, host architecture and release
environment, and log attributes limited to `error.type` and `error.category`.
Summaries are scrubbed of tokens, emails, IP addresses and home paths and
capped at 512 characters. There are no user/device/account identifiers, no
prompts or replies, no context maps, and no crash or performance metrics. No
ad SDKs, no third-party analytics and no tracking domains. The per-request chat
path is zero-data-retention; prompts and local history stay encrypted
on-device by default unless the user chooses a RAM-only mode. Dictation audio
is processed in RAM by the embedded tinyASR engine and discarded; no voice
audio is uploaded or included in error reports.

## Update gate

The in-app update policy reads `https://zdr.sh/releases/ios.json` and mirrors
the App Store listing. If a manifest is unavailable the check fails open and
never blocks review or offline use.
