# zdr-ios

Native SwiftUI iOS agent chat and remote harness companion for **zdr.sh**.

## Scope

- Focused single-canvas agent chat on ZDR Cloud with verified zero data retention and ephemeral on-device storage.
- Secure remote control of paired `zdr-cli` and `zdr-desktop` harnesses with high-trust approval confirmation.
- Native Apple Liquid Glass chrome targeting iOS 26.0+ (built with Xcode 27.2 / Swift 6).

## Layout

- `Packages/ZDRKit/` (`ZDRCrypto`, `ZDRProtocol`, `ZDRDesignSystem`, plus unit tests)
- `ZDRApp/App/` (Synchronized folder for all `ZDRApp` Swift sources; subfolders auto-sync without `.pbxproj` edits)
- `ZDRApp/Resources/` (`Info.plist`, `Assets.xcassets` with adaptive Light/Dark/High-Contrast colors and AppIcon)
- `ZDRApp/Tests/ZDRAppTests/` and `ZDRApp/Tests/ZDRAppUITests/` (Synchronized unit & UI test folders)
- `ZDRApp.xcodeproj` (Xcode 27.2 synchronized folder targets + shared `ZDRApp` scheme)
- `docs/DESIGN.md`, `docs/SECURITY.md`, `docs/RFC-zdr-remote-v1.md`

## Build and Verify

```sh
xcodebuild -project ZDRApp.xcodeproj \
  -scheme ZDRApp \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  CODE_SIGNING_ALLOWED=NO \
  build-for-testing
```
