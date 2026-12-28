# App Review Notes - 0.1.0 (28)

Prepared for the App Store version submission. The current submission is still
`PREPARE_FOR_SUBMISSION`; these notes and the demo credentials belong in App
Store Connect's **App Review Information** (do not commit a live API key).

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
  Review API key supplied in App Store Connect. The hosted Agent surface was
  retired in Build 28 and no longer appears in Account, Settings, navigation,
  onboarding or notifications.
- For the operator console, open **Settings** → **Operator sign-in** and use
  a provisioned staff account. If the account has MFA, enter
  authenticator code (or recovery code), or choose **Use a passkey instead**.
  The console is intentionally limited to owner/admin accounts.

The App Store Connect App Review Information created for this pass contains
the active demo API key and this walkthrough; a staff account is optional for
reviewing the main app and can be supplied separately. Rotate the demo key
after review if the listing is withdrawn. Verify the review contact phone in
App Store Connect before submitting the version.

## Suggested review path

1. Launch the app, complete or skip onboarding (**Continue without signing
   in**), and verify the calm single-canvas conversation surface, the emerald
   ZDR.sh wordmark and the settings.
2. Sign in with **Sign in with ZDR.sh** (passkey first), or use the secondary
   **Advanced: use an API key** path with the demo API key. Confirm Account
   shows the plan, balance and usage, and open **Cloud Sandboxes**. Confirm
   **Hosted agent** is absent from Account, Settings and the session drawer.
3. In **Settings -> Paired devices**, choose **Pair new device**. Scan or paste
   the signed invitation, check the verification code, tap **Pair <computer
   name>**, and confirm the success screen reads **Paired with <computer
   name>**. Revoke the device afterward from Settings.
4. In **Settings -> Notifications**, enable alerts. Allow notifications and
   confirm the local preview. Reply and non-money admin alerts are local;
   sale/deposit admin events can also arrive over APNs. The app requests the
   Time Sensitive Notifications capability so urgent alerts can break through
   Focus. Hosted Agent approval and run notifications were removed.
5. In **Settings → Operator sign-in**, sign in with the demo staff account and
   inspect Pulse, Events, Customers and Pricing. Customer rows open a detail
   sheet with audited operator actions; role/free-model/limits changes and
   outbound webhook management require the owner role and step-up verification.
6. In **Settings → Manage or delete account**, the system browser opens the
   account privacy tab (`https://zdr.sh/app/settings?tab=privacy`) where the
   signed-in web account can be deleted. This browser hand-off is intentional
   for this build because account deletion is a cookie-session, step-up flow;
   the in-app cleanup/deletion follow-up is tracked in the release audit.
7. Settings → Privacy policy, Terms of service and Support open the canonical
   zdr.sh pages.

## Data collection and privacy

The app's `PrivacyInfo.xcprivacy` declares only **Crash Data** and **Other
Diagnostic Data**, both linked to the account (telemetry uses the account bearer
token when enabled), non-tracking, and used for app functionality. No ad SDKs,
no third-party analytics and no tracking domains. The per-request chat path is
zero-data-retention; prompts and local history stay encrypted on-device by
default unless the user chooses a RAM-only mode.

## Update gate

The in-app update policy reads `https://zdr.sh/releases/ios.json` and mirrors
the App Store listing. If a manifest is unavailable the check fails open and
never blocks review or offline use. The manifest endpoint is a backend release
item in `audit/zdr-ios-backend-coordination.md`.
