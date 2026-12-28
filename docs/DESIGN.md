# ZDR.sh iOS: Curated Liquid Glass Design System & Anti-Slop Spec

> **Status:** Authoritative Design Bible for Engineering & Visual QA  
> **Platform Target:** Native SwiftUI · **iOS 26.0+** (built with local **Xcode 27.2 / Swift 6.4.2 / iOS 27.2 SDK**), native Apple Liquid Glass with Accessibility (`Reduce Transparency`, `Increase Contrast`, `Reduce Motion`) & clean availability wrappers  
> **Product Family Alignment:** `zdr.sh` (`visual-system.md` DASH edition), `zdr-desktop/DESIGN.md`, `zdr-cli/DESIGN.md`  
> **Philosophy:** **Private by default. Local first. Calm by design.** Private AI inference. Zero data retention.  
> **Surface Mode:** Hybrid **Operate** (remote harness control, high-trust approvals, device pairing) + **Read** (editorial assistant prose, code diffs, collapsible tool traces)  
> **Scope Doctrine (Build 30):** *ZDR Cloud chat, secure remote control of paired computers, encrypted local history, Cloud Sandboxes, Account Hub, Live Activities and notifications, all in a calm single-canvas shell with focused sheets.* The hosted Agent surface was retired in Build 28, its dead views removed in Build 29, and the last protocol models, transport, store, notifier and coordinator glue removed in Build 30. The legacy native admin console was removed in Build 29; owner/admin accounts open the web console at `https://zdr.sh/admin` from Settings in SFSafariViewController. Error reports are optional, default off, error-only, and never forced. The current surface inventory is in Section 4 and evaluated by the same craft rules.

---

## 1. Synthesized Craft Principles & Anti-Slop Mandate

Every rule below synthesizes our deep inspection of five high-craft references alongside ZDR's live sibling design contracts (`zdr-desktop/DESIGN.md`, `zdr-cli/DESIGN.md`, `https://zdr.sh`) and Apple's iOS 26 Liquid Glass HIG.

### 1.1 Reference Synthesis

| Reference | Core Craft Signal Extracted | How ZDR.sh iOS Enforces It |
|---|---|---|
| **`uistacks.dev`** (`nazmijavier/uistacks` — `approval-request.tsx`, `generation-progress.tsx`, `message`, `styles/tokens.css`) | Monochrome inverted primary actions (`#2b2b30` / `#ffffff`); structured Approval Request anatomy (consequence headline, monospace tool/command well, explicit risk warning, tabular expiry countdown, decisive `pending` / `approved` / `denied` transitions with quiet self-drawing checkmark/cross); full-width editorial assistant text with folded `"Thought for 12s"` disclosure; hairline 1px boundaries. | Adopt the exact Approval Request information structure and borderless editorial assistant prose. **Reject** uistacks' dashboard KPI cards, spend breakdowns, and multi-agent roster grids. |
| **`uizze.com`** (`github.com/uizze/uizze` — `ai-ui-slop`, `coding-agent-ui-checklist`, `anti-ui-slop` `SKILL.md`, `ios.md`, `distill.md`, `operate.md`) | Explicit **Slop Count** bans (zero decorative gradients, zero glass on every card, zero warm/cool gray mixing, zero unscaled corner radii, zero emoji icons); formal **Design Contract** per screen (1 job, clear hierarchy, all non-happy-path states); native iOS predictability before distinctiveness; batched **Hard Finish Gate** on real Simulator captures. | Every screen in Section 4 defines a Design Contract and covers every non-happy-path state (`empty`, `connecting`, `streaming`, `offline`, `error`, `approval-pending`, `retention-blocked`, `burned`). Visual QA enforces a strict Simulator finish gate. |
| **`pbakaus/impeccable`** (`SKILL.md`, `ios.md`, `craft-floor.md`, `critique-rubric.md`, `audit.native.md`, `animate.md`, `distill.md`) | **Operate + Read mode:** ambition expresses as precision and restraint, never spectacle. **iOS Slop Test:** zero "ported from a website" tells. **Craft Floor absolute bans:** zero eyebrow/kicker labels above headings, zero nested cards, zero left-side vertical accent bars on rounded boxes, zero gradient text, zero neon halos, zero monospace-as-costume. **Working Memory Rule (Cowan/Miller):** <= 4 visible choices per decision point. **Native Audit Rubric:** 20-point scoring with P0-P3 severity gates. | Enforced verbatim in Section 1.2 and baked into Section 6's Visual QA Rubric and 4 evaluation personas (**Alex** power user, **Sam** VoiceOver/Dynamic Type/Reduce Transparency, **Riley** edge-case stress tester, **Casey** one-handed thumb-zone mobile user). |
| **`getshipframe.com`** (`landing.css`, product philosophy) | *"Black and white, cinematic light, very little accent."* *"Everything you need. Nothing you don't."* Stepped obsidian surfaces (`#08090A` to `#1B1C20`), ultra-subtle hairlines (`6%` / `10%`), crisp inverted primary action + quiet ghost secondary, disciplined scope, balanced typography. | Reinforces ZDR's quiet monochrome instrument feel where user intent, prose legibility, and cryptographic trust lead. |
| **`uiarc.dev`** (`kuratlielia/uiarc` — `motion-tokens.ts`, `morph-select`, `hold-to-confirm`, `toast-stack`) | **Critically damped springs (`bounce: 0`)** so controls settle rapidly without overshoot or jitter (`snappy 0.26s`, `smooth 0.40s`, `morph 0.42s`); **Single-Surface Morphing** (trigger grows smoothly into its control surface); **Hold-to-Confirm** for high-stakes actions; quiet non-blocking status toasts. | Powers `ZDRMotion`, `GlassEffectContainer` + `.glassEffectID` morphing chrome, and our server-synchronized `HoldToConfirm` approval gesture (`900 ms` High / `1400 ms` Critical). |

### 1.2 Hard Anti-Slop, Copy & Non-Disclosure Bans (Automatic P0 Failure)

Any screen or string violating any rule below fails QA immediately as a **P0 defect**:

1. **NO Purple / Neon / Multi-Stop Gradients:** Zero `LinearGradient`, `AngularGradient`, or `MeshGradient` on buttons, headers, avatars, composer rings, chat bubbles, or thinking animations. Zero glowing colored drop shadows.
2. **NO Liquid Glass on Reading Content:** Never apply `.glassEffect()` to chat messages, assistant prose, code blocks, diffs, tool outputs, or list rows. Liquid Glass belongs **exclusively** on floating navigation and control chrome (Section 3).
3. **NO Nested Cards:** Never place a bordered/filled card inside another card. Use spacing, alignment, and 1px hairline dividers (`zdrHairline`) first.
4. **NO Eyebrows / Kickers or ALL-CAPS Labels:** Delete small uppercase kickers above headings. Use **sentence case only** everywhere; zero `text-transform: uppercase` or `.textCase(.uppercase)` headers.
5. **NO Left-Side Accent Bars on Rounded Boxes:** Never draw a 3-4 pt vertical colored bar down one edge of a rounded container. Use a full 1px hairline border, a subtle semantic tint, or a leading SF Symbol.
6. **NO Gratuitous Metrics, Dashboards, or Badge Soup:** Zero decorative spend breakdowns, latency sparklines, CPU/RAM gauges, model capability tag walls, or prototype demo buttons. Operational figures live only in the dedicated account/admin sheets, never bolted onto the reading canvas.
7. **NO Crypto or Internal Codename Disclosure in UI:** Keep all cryptography strictly under the hood. NEVER print `X25519MLKEM768`, `ML-DSA-65`, `ML-DSA-87`, `ML-KEM`, `ML-KEM-768`, `X25519`, `Ed25519`, `P-256`, `PQC`, `post-quantum`, `FIPS 204`, `CNSA`, `BLAKE3`, `ChaCha20`, `RFC 8628`, `SAS`, `Shirudo`, `DSH`, `DSH v4`, `DGX Spark`, or `Pico v2` anywhere in user-facing UI text, accessibility labels, VoiceOver hints, alerts, or help copy. Use calm human language instead: `"End-to-end encrypted"`, `"Private session"`, `"Verified device"`, `"Zero retention"`, `"Verification code"`, `"Direct on Wi-Fi"`, `"Private relay"`.
8. **Strict Editorial Copy Hygiene:** **ZERO em dashes (`—`)**, **ZERO decorative emojis**, and **ZERO trailing arrows (`→`)** in user-facing UI copy, button titles, empty states, subtitles, or error messages. Use periods, middle dots (`·`), colons, or plain concise sentences in sentence case.
9. **100% SF Symbols, Zero Mixed Icons:** Every UI icon is a native **SF Symbol** matching surrounding font weight and Dynamic Type scale. Never use Unicode emojis or web SVG icon packs.
10. **NO Monospace Costume:** Reserve `SF Mono` strictly for code, shell commands, unified diffs, file paths, git branches, verification codes, and tabular numeric counters. Never style navigation titles or prose headings in monospace.
11. **NO Web-Port Controls:** Use authentic SwiftUI `NavigationStack`, `.sheet`, `.confirmationDialog`, `Menu`, `List(.insetGrouped)`, `Toggle`, `Picker`, and system swipe gestures. Never hand-roll web navbars or custom toggle divs.
12. **NO Mixed Grey Temperatures:** Stick strictly to ZDR's warm-neutral obsidian (Dark) and warm-paper alabaster (Light) family. Never mix cool blue-slate grays with warm stone ink.

---

## 2. ZDR.sh iOS Visual Identity

### 2.1 Product Family Identity (`ZDR.sh` Wordmark & Emerald Accent)

Direct alignment with `zdr-desktop/DESIGN.md`, `zdr-cli/DESIGN.md`, and `https://zdr.sh`:
- **Wordmark (`ZDR.sh`):** Canonical emerald identity set in SF Pro Semibold (`-0.03em` tracking):
  - **`ZDR`** in `#FAFAFA` Dark / `#0A0A0B` Light
  - **`.sh`** in emerald `#10B981` Dark / `#059669` Light
  - Zero decorative glyphs, zero spinning orbs, zero ambient radial glows, zero dot-grid wallpapers.
- **App Icon:** Dark rounded square `#0A0A0B` carrying the `ZDR.sh` wordmark (white `ZDR`, emerald `.sh`), matching the canonical `zdr.sh` favicon and logo assets. The system applies the rounded mask.
- **Primary Action Treatment:** Crisp monochrome inverted fill (`#EDEAE4` fill with `#08080B` ink in Dark Mode; `#141416` fill with `#F8F7F4` ink in Light Mode) matching `zdr-desktop`, `zdr-cli`, `getshipframe`, and `uistacks`.
- **Emerald Brand Accent (`#10B981` Dark / `#059669` Light; high contrast `#34D399` / `#047857`):** The only brand accent. Restricted **strictly** to four micro-roles:
  1. The `.sh` suffix in the `ZDR.sh` wordmark and App Icon.
  2. Keyboard / VoiceOver focus rings.
  3. Subtle 1px Plan-mode border cue when a remote harness is switched to `Plan` mode (matching `zdr-desktop`).
  4. Active inline slash/command highlight token if typed in the composer.
  - **NEVER** used for primary CTA buttons, chat bubbles, navigation tints, gradients, or card backgrounds. Purple, violet and neon accents are retired everywhere.

### 2.2 Color & Surface Tokens (Adaptive Light, Dark & High Contrast)

Define all colors as Asset Catalog Color Sets (`Assets.xcassets`) wrapped in `enum ZDRColor`. Zero raw hex values inside SwiftUI views.

| Semantic Token | Dark Mode (DASH Exact) | Light Mode (Warm Paper) | High Contrast Adjustment | Role & Minimum Contrast |
|---|---|---|---|---|
| `zdrCanvas` | `#08080B` | `#F8F7F4` | Dark `#000000` / Light `#FFFFFF` | Primary conversation canvas |
| `zdrRail` | `#0B0C0F` | `#F2F1EC` | Dark `#050507` / Light `#ECEAE3` | Session drawer & sheet background base |
| `zdrSurface` | `#0F1013` | `#FFFFFF` | +1px `zdrHairlineStrong` | User message bubble, grouped rows, collapsed tool rows |
| `zdrSurfaceElevated` | `#17181C` | `#EAE8E1` | Dark `#222328` / Light `#DFDDD5` | Interactive controls, Reduce Transparency glass fallback, secondary pills |
| `zdrCodeWell` | `#060608` | `#F1F0EB` | Dark `#030304` / Light `#E8E6DF` | Recessed code blocks, terminal stdout, approval command & diff wells |
| `zdrInkPrimary` | `#EDEAE4` | `#141416` | `#FFFFFF` / `#000000` | Assistant prose, titles, primary labels (**>15:1** on `zdrCanvas`) |
| `zdrInkSecondary` | `#B3B0AA` | `#575652` | `#D1CEC8` / `#383734` | Subtitles, metadata, `sh` in wordmark, paths (**>= 6.5:1**) |
| `zdrInkTertiary` | `#8A8882` | `#72706B` | `#ACA9A2` / `#52504C` | Placeholders, line numbers, collapsed chevrons (**>= 4.6:1**) |
| `zdrHairline` | `#24252A` | `#E2E0D8` | Dark `#3D3E46` / Light `#B8B5AC` | 1px (`1 / displayScale`) borders on bubbles, code wells, dividers |
| `zdrHairlineStrong` | `#6B6C76` | `#87857E` | Dark `#8C8D98` / Light `#5E5C56` | Control boundaries & focused outlines (**>= 3.2:1** WCAG 1.4.11) |
| `zdrPrimaryActionFill` | `#EDEAE4` | `#141416` | `#FFFFFF` / `#000000` | Primary button fill (`Send`, `Allow once`, `Confirm and pair`) |
| `zdrPrimaryActionInk` | `#08080B` | `#F8F7F4` | `#000000` / `#FFFFFF` | Primary button text & glyph (**>15:1**) |
| `zdrBrandAccent` | `#10B981` | `#059669` | `#34D399` / `#047857` | Emerald brand accent: Plan-mode 1px cue, focus ring |
| `zdrBrandAccentText` | `#10B981` | `#059669` | `#34D399` / `#047857` | Emerald brand accent: `.sh` suffix in `ZDR.sh` wordmark |
| `zdrPositive` | `#3DDC97` | `#16794B` | `#5EEAA9` / `#0E603A` | Connected harness, verified device, approved check, diff additions (**>= 4.6:1**) |
| `zdrPositiveTint` | `rgba(61,220,151,0.12)` | `rgba(22,121,75,0.10)` | `0.18` alpha | Diff added line tint, verified status pill backing |
| `zdrWarning` | `#D8A968` | `#9A6008` | `#EAC084` / `#7A4B04` | Pending approval, reconnecting, expiry countdown (**>= 4.7:1**) |
| `zdrWarningTint` | `rgba(216,169,104,0.13)` | `rgba(154,96,8,0.10)` | `0.18` alpha | Minimized approval pill tint |
| `zdrDanger` | `#D96C55` | `#B83823` | `#EC8671` / `#962816` | High/Critical risk border, deny, revoke key, burn history (**>= 4.8:1**) |
| `zdrDangerText` | `#F0A28F` | `#9E2B19` | `#FFB8A8` / `#7E1F10` | High-legibility danger text inside tinted banners (**>= 5.5:1**) |
| `zdrDangerTint` | `rgba(217,108,85,0.14)` | `rgba(184,56,35,0.10)` | `0.20` alpha | High/Critical risk consequence banner, diff deleted line tint |

**Non-Color Accessibility Rule:** Every semantic state MUST pair color with a distinct **SF Symbol and text label** (`lock.shield.fill` "Encrypted", `wifi.slash` "Offline", `exclamationmark.triangle.fill` "High risk", `checkmark` "Allowed", `xmark` "Denied"). Never rely on a colored dot alone.

### 2.3 Typography Scale (SF Pro + SF Mono · 100% Dynamic Type)

Use SwiftUI semantic text styles exclusively so every view honors Dynamic Type from `xSmall` through `accessibility5`. Never hardcode fixed point sizes for readable text; use `@ScaledMetric` for icon containers and spacing tied to text. Never use weights heavier than `.semibold` (matching `zdr-desktop`'s zero 800/900 weight rule).

| Role | SwiftUI Font Specification | Base Size | Tracking / Line Spacing | Usage |
|---|---|---|---|---|
| **Wordmark (`ZDR.sh`)** | `.title2.weight(.semibold)` | 22 pt | `.tracking(-0.6)` | Empty-canvas centered wordmark |
| **Sheet / Screen Title** | `.title3.weight(.semibold)` | 20 pt | `.tracking(-0.3)` | Native navigation bar / sheet headers (sentence case) |
| **Assistant Heading (H1/H2)** | `.headline` / `.subheadline.weight(.semibold)` | 17 pt / 15 pt | `top +18 pt, bottom +4 pt` | Markdown headings inside assistant answers |
| **Assistant Editorial Prose** | `.body` | 17 pt | `.lineSpacing(4)` | Main agent prose directly on `zdrCanvas` (zero bubble) |
| **User Message** | `.body` | 17 pt | `.lineSpacing(3)` | User prompt inside subtle right-aligned `zdrSurface` bubble |
| **Controls & Pills** | `.subheadline.weight(.medium)` | 15 pt | Default | Harness pill, buttons, composer placeholder |
| **List Row Title** | `.body.weight(.medium)` | 17 pt | Default | Harness name, session title, setting label |
| **Metadata / Secondary** | `.footnote` | 13 pt | Default | Relative time, transport hint, collapsed tool summary |
| **Micro Label / Line No.** | `.caption2` (**11 pt floor**) | 11 pt | `.monospacedDigit()` | Diff line numbers, countdown timer, short file badge |
| **Inline Code & Paths** | `.callout.monospaced()` | 15 pt | Default | File paths (`RelayClient.swift`), git branch (`main`), tool names |
| **Code Block / Diff / Stdout** | `.footnote.monospaced()` | 13 pt | `.lineSpacing(3)` | Horizontally scrollable code & unified diffs (never mid-word wrap!) |
| **Verification Code** | `.title2.weight(.semibold).monospaced()` | 22 pt | `.tracking(3)` + `.monospacedDigit()` | 6-character device pairing verification code (`482 917`) |

**Typography Hygiene Rules:**
- Apply `.monospacedDigit()` to every changing numeral (`Thought for 8s`, `04:42 remaining`, `+42 -11`, `14 ms`) to prevent horizontal jitter.
- Constrain assistant prose width to `min(availableWidth - 32, 640)` centered in landscape / wide viewports.
- At `accessibility1`+ Dynamic Type sizes, use `ViewThatFits` or `AnyLayout` (`HStackLayout` to `VStackLayout`) so horizontal metadata rows stack cleanly without truncation or overlap.

### 2.4 Spatial Rhythm, Concentric Corners & Safe-Area Choreography

- **Grid:** Strict 4 pt micro / 8 pt macro scale (`ZDRSpacing`: `xxs = 4`, `xs = 8`, `sm = 12`, `md = 16`, `lg = 20`, `xl = 24`, `xxl = 32`).
- **Screen Margins:** `16 pt` horizontal inset on all iPhone sizes.
- **Conversation Cadence:**
  - Between turns (User / Assistant): `24 pt`.
  - Between assistant paragraphs: `12 pt`; above markdown headings: `18 pt` (more space above than below).
  - Between tool disclosure rows: `6 pt`; between tool stack and assistant prose: `12 pt`.
- **Corner Radius Scale & Concentricity:**
  - **Floating Glass Chrome** (top pill, composer capsule, circular buttons, scroll-to-bottom orb): `Capsule()` / `Circle()`.
  - **Sheet Primary Containers** (approval command box, pairing camera frame): `ConcentricRectangle(corners: .concentric, isUniform: true)` on iOS 26+ (fallback `RoundedRectangle(cornerRadius: 20, style: .continuous)`).
  - **Inline Content Containers** (user multi-line bubble, code/diff well, collapsed tool row): `RoundedRectangle(cornerRadius: 16, style: .continuous)` (`Capsule()` for single-line short user bubbles).
  - **Inner Chips** (copy button inside code well, diff +/- badge): `RoundedRectangle(cornerRadius: 10, style: .continuous)` (`16 - 6 = 10` concentric math).
- **Touch Targets:** Minimum **44 x 44 pt** hit region on every interactive element (`.frame(minWidth: 44, minHeight: 44)` and `.contentShape(Rectangle())`), with >= `8 pt` separation between destructive and affirmative actions.
- **Safe Area & Keyboard Choreography:**
  - Conversation `ScrollView` flows edge-to-edge under top toolbar and bottom `.safeAreaBar(edge: .bottom, spacing: 0)` composer.
  - Apply `.scrollEdgeEffectStyle(.soft, for: .vertical)` so text gently feathers into floating Liquid Glass bars without harsh clipped edges.
  - Apply `.scrollDismissesKeyboard(.interactively)` so downward drags rubber-band keyboard and composer together seamlessly.

---

## 3. Authentic Apple Liquid Glass Architecture (iOS 26.0+ / Xcode 27.2 SDK)

Apple's iOS 26 HIG enforces a strict **Two-Layer Architecture**. Mixing these layers destroys readability and creates instant visual slop.

### 3.1 Strict Two-Layer Separation

```
┌─────────────────────────────────────────────────────────────────────────┐
│ LAYER 2: FLOATING NAVIGATION & CONTROL CHROME       [ LIQUID GLASS ]    │
│  • Top Bar: Session Drawer trigger, Harness Target Pill, New Chat       │
│  • Bottom Bar: GlassEffectContainer Composer (+ attach, field, action)  │
│  • Floating Utilities: Scroll-to-bottom orb, Pending Approval pill      │
│  • Modals: Native iOS 26 sheet chrome & Hold-to-Confirm glass capsule   │
└─────────────────────────────────────────────────────────────────────────┘
                           ▲  content scrolls beneath
                           │  (.scrollEdgeEffectStyle(.soft, for: .vertical))
┌─────────────────────────────────────────────────────────────────────────┐
│ LAYER 1: CONTENT & READING STREAM                   [ ZERO GLASS ]      │
│  • Assistant Markdown prose (direct ink on solid zdrCanvas)             │
│  • User message bubble (solid zdrSurface + 1px zdrHairline)             │
│  • Collapsible tool traces, code blocks, diffs (solid zdrCodeWell)      │
│  • Approval command & unified diff well (solid zdrCodeWell)             │
│  • Harness list rows, Session drawer rows, Settings insetGrouped list   │
└─────────────────────────────────────────────────────────────────────────┘
```

### 3.2 Exact Liquid Glass Component Mapping

| Element | Material Treatment | Exact Verified SwiftUI API (iOS 26+ / SDK 27.2) | Rationale |
|---|---|---|---|
| **Top Floating Chrome** (Drawer button, New Chat button, centered Harness Target Pill) | Liquid Glass (`.regular.interactive()`) | Native `.toolbar` + `ToolbarSpacer(.flexible)` OR top `GlassEffectContainer(spacing: 12)` | Dynamically refracts and adapts luminance as prose scrolls beneath. |
| **Bottom Floating Composer** (`+` circular button, expanding text capsule, trailing morphing action orb) | Cohesive Liquid Glass Group | `GlassEffectContainer(spacing: 10)` + `.glassEffect(.regular.interactive(), in: Circle())` + `.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))` + `.glassEffectID("composerAction", in: ns)` | Allows adjacent glass surfaces to refract together and smoothly morph Voice / Send / Stop without GPU overdraw. |
| **Floating Scroll-to-Bottom Button** | Liquid Glass (`.regular.interactive()`) | `.buttonStyle(.glass)` + `.buttonBorderShape(.circle)` + `.glassEffectTransition(.materialize)` | Condenses cleanly `12 pt` above composer only when scrolled >240 pt from bottom. |
| **Minimized Pending Approval Pill** | Tinted Liquid Glass | `.glassEffect(.regular.tint(ZDRColor.warningTint).interactive(), in: Capsule())` | Floats calmly above composer only when an active remote approval sheet has been minimized. |
| **High-Risk Hold-to-Confirm Capsule** | Interactive Liquid Glass with Inner Fill Sweep | `.glassEffect(.regular.interactive(), in: Capsule())` + clipped progress sweep (`zdrDanger` / `zdrPrimaryActionFill`) | Physically tactile hold button synchronized with `ApprovalChallenge.min_hold_ms` (`900 ms` / `1400 ms`). |
| **Sheet Secondary / Primary Buttons** | Native Glass Button Styles | `.buttonStyle(.glass)` (Deny / Cancel) and `.buttonStyle(.glassProminent).tint(ZDRColor.primaryActionFill)` (Allow once / Confirm) | Authentic iOS 26 control hierarchy without purple/neon buttons. |
| **All Prose, Bubbles, Code, Diffs, List Rows** | **STRICTLY OPAQUE (NO GLASS)** | `ZDRColor.canvas`, `zdrSurface`, `zdrCodeWell` + `1px` `zdrHairline` | Razor-sharp contrast, zero glass-on-glass muddiness, locked 120 Hz scrolling. |

### 3.3 Verified iOS 26+ SwiftUI Wrapper Pattern (With Accessibility Fallbacks)

Every API below was verified directly against local `iPhoneOS27.2.sdk` (`SwiftUICore` & `SwiftUI` `.swiftinterface` headers):
- `View.glassEffect(_ glass: Glass = .regular, in shape: some Shape = DefaultGlassEffectShape())`
- `Glass.regular`, `Glass.clear`, `Glass.identity`, `.tint(_:)`, `.interactive(_:)`
- `GlassEffectContainer(spacing: CGFloat? = nil)`
- `.glassEffectID(_:in:)`, `.glassEffectUnion(id:namespace:)`, `.glassEffectTransition(.matchedGeometry | .materialize | .identity)`
- `.buttonStyle(.glass)`, `.buttonStyle(.glassProminent)`
- `ConcentricRectangle(corners: .concentric, isUniform: true)`
- `.scrollEdgeEffectStyle(.soft, for: .vertical)`
- `.safeAreaBar(edge: .bottom, spacing: 0)` and `ToolbarSpacer(.flexible)`

```swift
import SwiftUI

/// Applies native iOS 26 Liquid Glass strictly to floating chrome, automatically
/// falling back to high-contrast opaque surfaces when Reduce Transparency or
/// Increase Contrast is enabled (and material fallback if compiled for older OS).
struct ZDRGlassChromeModifier<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if reduceTransparency || contrast == .increased {
            content
                .background(ZDRColor.surfaceElevated, in: shape)
                .overlay(shape.strokeBorder(ZDRColor.hairlineStrong, lineWidth: 1))
        } else if #available(iOS 26.0, *) {
            let base: Glass = interactive ? .regular.interactive() : .regular
            let styled: Glass = tint.map { base.tint($0) } ?? base
            content.glassEffect(styled, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(ZDRColor.hairline, lineWidth: 0.5))
        }
    }
}

extension View {
    func zdrGlassChrome<S: Shape>(
        in shape: S = Capsule(),
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(ZDRGlassChromeModifier(shape: shape, tint: tint, interactive: interactive))
    }

    @ViewBuilder
    func zdrSoftScrollEdge() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            self
        }
    }
}
```

**Glass Hygiene Rules:**
- **Zero glass-on-glass stacking:** Inside a native `.sheet`, content rows and command/diff boxes stay solid (`zdrSurface` / `zdrCodeWell`); only bottom action buttons use `.buttonStyle(.glass)` / `.glassProminent`.
- **Group sibling glass controls:** Adjacent chrome pills (composer `+`, input capsule, Send/Stop orb) MUST share one `GlassEffectContainer(spacing:)` so SwiftUI merges their lensing pass cleanly.
- **Interactive flag discipline:** Pass `.interactive()` ONLY on tappable/pressable chrome, never on read-only pills.

---

## 4. Screen & Component Inventory (Single Canvas + Focused Sheets; Build 30)

ZDR.sh iOS has **no tab bar**. It is a single-focus conversation canvas supported by focused native sheets. The current `ActiveCoordinatorSheet` routes are `harnessSwitcher`, `pairing`, `sessionDrawer`, `settings`, `approval`, `cloudSandboxDetail`, `createCloudSandbox`, and `accountHub`. The `hostedAgent` route and QA scene were removed in Build 30; the native admin sheet was removed and admin access opens the web console. Every screen follows a formal Design Contract and strictly obeys our Copy & Non-Disclosure Bans (zero crypto jargon, zero em dashes, zero emojis, zero trailing arrows, sentence case).

### 4.1 Screen 1: Main Conversation Canvas

**Design Contract**
- **Primary Job:** Converse with ZDR Cloud or a paired remote CLI/Desktop harness, inspect streamed answers and collapsible tool diffs, and switch targets without clutter.
- **Hierarchy:** (1) Conversation stream (editorial prose) > (2) Floating bottom composer > (3) Floating top Harness Target Pill > (4) Drawer & New Chat buttons.

**Layout Blueprint**
```
┌────────────────────────────────────────────────────────┐
│  ( ≡ )       [ lock.shield macbook-pro · main ▾ ] ( ✎ )│  ← Layer 2: Floating Glass Top Bar
│~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~│  ← Soft scroll edge feather
│                                                        │
│                          ┌───────────────────────────┐ │  ← Layer 1: Solid Content Stream
│                          │ Fix the reconnect timeout │ │    User bubble (zdrSurface + hairline)
│                          │ when returning from sleep │ │
│                          └───────────────────────────┘ │
│                                                        │
│  ┌──────────────────────────────────────────────────┐  │  ← Collapsed Tool Row (zdrSurface)
│  │ terminal  Read RelayClient.swift · 142 lines   ⌄ │  │    Single line; taps expand inline
│  └──────────────────────────────────────────────────┘  │
│                                                        │
│  The reconnect loop cleared the active session token   │  ← Assistant Editorial Prose
│  whenever the socket closed in the background. I       │    Full width, ZERO bubble, SF Pro .body
│  updated `RelayClient.swift` to preserve the session   │
│  across transient network drops.                       │
│                                                        │
│  ┌──────────────────────────────────────────────────┐  │  ← Inline Unified Diff (zdrCodeWell)
│  │ RelayClient.swift                   +8 -3  [copy]│  │    SF Mono, horizontal scroll
│  │  41 - self.sessionToken = nil                    │  │    zdrDangerTint / zdrPositiveTint
│  │  41 + guard reason == .explicitBurn else {       │  │
│  └──────────────────────────────────────────────────┘  │
│                                                        │
│  [copy]  [retry]                                       │  ← Quiet hairline actions (after done)
│                                                        │
│                                          ( ↓ )         │  ← Floating Glass Scroll-to-Bottom
│ ┌────────────────────────────────────────────────────┐ │  ← Layer 2: GlassEffectContainer Composer
│ │ ( + )  [ Message macbook-pro...            ] ( ↑ ) │ │    Morphs: Mic / Send / Stop
│ └────────────────────────────────────────────────────┘ │
└────────────────────────────────────────────────────────┘
```

**Component Details**
- **Top Floating Chrome:**
  - Leading `44x44` circular glass button (`line.3.horizontal`) opens **Session Drawer**.
  - Center **Harness Target Pill** (`zdrGlassChrome(in: Capsule(), interactive: true)`): shows leading status symbol (`lock.shield.fill` in `zdrPositive` for connected harness, `cloud` for ZDR Cloud, `wifi.slash` in `zdrWarning` while reconnecting) + target name (`macbook-pro` or `ZDR Cloud`) + optional muted `· main` (git branch when connected to a harness) + `chevron.down`. Tapping opens **Harness Switcher**.
  - Trailing `44x44` circular glass button (`square.and.pencil`) starts a new ephemeral thread.
- **Empty State (Calm Typographic Focus):**
  - Centered **`ZDR.sh`** wordmark (`ZDR` primary, `.sh` emerald `zdrBrandAccentText`).
  - One concise subtitle: `"Zero-retention chat on ZDR Cloud"` or `"Connected to macbook-pro · ~/dev/zdr-ios"` (with leading `lock.shield.fill`).
  - At most **3 concise quick-action chips** (e.g., on paired harness: `"Summarize git status"`, `"Run tests"`, `"Review uncommitted changes"`; on Cloud: `"Review a Swift snippet"`, `"Draft a migration plan"`, `"Explain an error"`). Chips dissolve cleanly on first character typed.
- **Collapsible Reasoning & Tool / Diff Rows:**
  - Reasoning folds into a quiet borderless line: `chevron.right` `"Thought for 6s"` (`.footnote`, `zdrInkSecondary`, `.monospacedDigit()`).
  - Tool calls collapse to one `44 pt` row (`zdrSurface`, `cornerRadius: 14`, `1px zdrHairline`): leading SF Symbol (`terminal`, `doc.text`, `pencil`, `magnifyingglass`), concise verb + target (`Edited RelayClient.swift`), trailing tabular summary (`+8 -3` or `0.4s`), and chevron.
  - Expanding reveals syntax-highlighted `SF Mono` output/diff in `zdrCodeWell` capped at `260 pt` height with horizontal scroll (never wrapping identifiers mid-word!) and `"Expand"` sheet button for large diffs (`>50` lines).
- **Floating Glass Morphing Composer (`GlassEffectContainer(spacing: 10)`):**
  - Leading `+` circular glass button (`44x44`) opens a compact native `Menu` (<= 4 items):
    - `"Attach photo"` / `"Attach file"`
    - When connected to a harness: `"Mode: Build"` / `"Mode: Plan"` toggle (when Plan mode is active, composer capsule gains a subtle `1px zdrBrandAccent` border cue matching `zdr-desktop`!).
    - `"Clear attachments"` (shown only when attachments exist).
  - Center expanding glass capsule (`minHeight: 44 pt`, grows smoothly to 5 lines `~128 pt`): placeholder `"Message ZDR Cloud"` or `"Message macbook-pro"`.
  - Trailing morphing circular button (`44x44`, `.glassEffectID("composerAction", in: composerNS)`):
    - Empty & idle: dictation (`waveform`) on `.glass`.
    - Text ready & idle: monochrome inverted **Send** (`arrow.up`, `zdrPrimaryActionFill` + `zdrPrimaryActionInk`).
    - Streaming / active run: crisp **Stop** (`stop.fill`) sending `cancel-turn`.
    - Harness offline: disabled send + non-blocking top-of-composer strip (`wifi.slash` `"macbook-pro is offline"` with `"Retry"` and `"Switch"`).

**Mandatory States:** Empty (Cloud vs Harness), Connecting, Streaming prose + active remote tool run, Approval pending (sheet or minimized floating warning pill), Offline / reconnecting, Fail-closed zero-retention error (`"Stopped before sending. Zero-retention routing is currently unavailable."` + `"Try again"`), Insufficient balance (`402` -> `"Prepaid balance is empty. Top up at zdr.sh to continue."`), Rate limit (`429` with countdown).

---

### 4.2 Screen 2: Remote Harness Switcher & Live Status Sheet

**Design Contract**
- **Primary Job:** Switch target between ZDR Cloud and any paired CLI/Desktop harness in one tap, verify connection & encryption health, or start pairing.
- **Presentation:** Native `.sheet` (`.presentationDetents([.medium, .large])`, `.presentationDragIndicator(.visible)`).

**Layout & Anatomy**
- Navigation title: `"Targets"` (sentence case, no eyebrow) + trailing circular glass close (`xmark`).
- **Cloud Section:** Single row for **ZDR Cloud** (`cloud` symbol, active model e.g. `"DeepSeek V4.1 Flash · Zero retention"`, checkmark when selected). Tapping a subtle trailing model chevron (or pushing from Settings) lets the user change Cloud model without cluttering the switcher.
- **Paired Devices Section:** List of paired CLI & Desktop harnesses (`minHeight: 64 pt`, hairline-divided, zero nested cards):
  - Leading glyph: `terminal` (CLI) or `desktopcomputer` (Desktop) in `36x36` `zdrSurfaceElevated` rounded-10 container.
  - Line 1: Device alias (`macbook-pro`) + trailing status (`lock.shield.fill` `"Direct on Wi-Fi"` or `"Private relay"` in `zdrPositive`; or `wifi.slash` `"Offline"` in `zdrInkTertiary`).
  - Line 2 (`footnote.monospaced()`): Active directory & git branch (`~/dev/zdr-ios · main`, middle-truncated cleanly).
  - Line 3 (shown ONLY when active): `"Running tests · 12s"` or `hand.raised.fill` `"Approval waiting"` in `zdrWarning`.
- **Empty Paired State:** `"Pair your Mac or Linux terminal to run local tasks securely from your iPhone."` + `"Pair new device"` button.
- **Pinned Bottom Action:** Single `.buttonStyle(.glassProminent).tint(ZDRColor.primaryActionFill)` button: `qrcode.viewfinder` `"Pair new device"`.

---

### 4.3 Screen 3: High-Trust Approval Sheet (Synced with `zdr-harness` `ApprovalChallenge`)

**Design Contract**
- **Primary Job:** Present exact command/diff consequences and provenance with zero ambiguity, enforcing server-verified `min_hold_ms` (`900 ms` High / `1400 ms` Critical) and Face ID for destructive remote actions.
- **Presentation:** Native `.sheet` (`.presentationDetents([.medium, .large])`), **`.interactiveDismissDisabled(true)` while pending** so an accidental swipe never orphans a live remote approval. Provide an explicit toolbar `"Minimize"` button that parks a floating warning pill above the composer.

**Layout Blueprint**
```
┌────────────────────────────────────────────────────────┐
│  [Minimize]           Approve action                   │  ← Title only, no kicker
├────────────────────────────────────────────────────────┤
│  lock.shield macbook-pro · ~/dev/zdr-ios · main        │  ← Provenance strip (SF Mono path)
│                                                        │
│  Delete untracked build artifacts                      │  ← consequence_headline (.title3 semibold)
│  This removes ignored files and resets the package     │  ← Plain-language scope (.subheadline)
│  cache in this repository.                             │
│                                                        │
│  ┌──────────────────────────────────────────────────┐  │  ← Risk Banner (High / Critical ONLY)
│  │ triangle.fill  High risk. Cannot be undone.      │  │    zdrDangerTint + full 1px zdrDanger
│  └──────────────────────────────────────────────────┘  │    (ZERO left-edge bar!)
│                                                        │
│  ┌──────────────────────────────────────────────────┐  │  ← command_preview / diff (zdrCodeWell)
│  │ $ git clean -fdx && swift package reset          │  │    SF Mono, horizontal scroll, copyable
│  └──────────────────────────────────────────────────┘  │
│                                                        │
│  Tool       bash                                       │  ← Key-value rows (max 4, aligned)
│  Sandbox    Workspace write                            │    Plain human wording
│  Expires    04:42 remaining                            │    .monospacedDigit()
│                                                        │
├────────────────────────────────────────────────────────┤
│  [   Deny   ]     [ Hold to allow (0.9s fill)       ]  │  ← Sticky thumb-zone glass action bar
└────────────────────────────────────────────────────────┘
```

**Risk-Tiered Action Choreography (Exact Mapping to `ApprovalChallenge`):**
1. **`safe` / `low` / `medium` (`min_hold_ms == 0`):**
   - Leading **Deny** (`.buttonStyle(.glass)`) + Primary **Allow once** (`.buttonStyle(.glassProminent).tint(ZDRColor.primaryActionFill)`).
   - Optional subtle `ellipsis.circle` menu offering `"Allow for this session"` (`allow-with-rule`) so binary clarity stays at <= 2 main buttons.
2. **`high` (`min_hold_ms == 900`):**
   - Terracotta consequence banner (`zdrDangerTint`, full 1px `zdrDanger` border, `exclamationmark.triangle.fill`, `"High risk. Cannot be undone."`).
   - Primary action becomes a **Liquid Glass Hold-to-Confirm Capsule** (`"Hold to allow"`):
     - Pressing begins a smooth continuous horizontal/capsule progress fill lasting **at least `max(min_hold_ms, 900) ms` + 50 ms clock margin** so the server's monotonic check never falsely rejects!
     - Releasing early smoothly springs back to `0%` (`ZDRMotion.snappy`) with a subtle hint `"Keep holding to confirm"`.
     - Subtle tactile ticks at `0%`, `33%`, `66%`, culminating in `.sensoryFeedback(.success)` when `100%` completes and dispatches `resolve-approval`.
     - `allow-with-rule` is hidden (disallowed by server policy).
3. **`critical` (`min_hold_ms == 1400`):**
   - Same terracotta consequence banner (`"Critical risk. Review carefully before approving."`).
   - If `"Require Face ID for high-risk approvals"` is enabled (default ON): tapping prompts **Face ID / Touch ID** (`LAContext`) first, OR unlocks the **`1400 ms` Hold-to-Confirm Capsule** (`"Verify and hold to allow"`, `1450 ms` local duration for server clock headroom) with tactile confirmation on commit.
4. **Settled States (`approved`, `denied`, `expired`):**
   - Sticky bottom bar morphs smoothly (`ZDRMotion.morph`) into a single confirmation strip:
     - Approved: `checkmark` `"Allowed once"` in `zdrPositive`.
     - Denied: `xmark` `"Denied"` in `zdrDanger`.
     - Expired: `clock` `"Approval timed out"` in `zdrInkSecondary`.
   - Auto-dismisses cleanly after `0.65 s` (or immediately on tap) and logs the resolved state inline in the conversation stream.

---

### 4.4 Screen 4: Pairing Flow (QR Scan + Verification Code)

**Design Contract**
- **Primary Job:** Pair iPhone with a CLI or Desktop harness in under 15 seconds with calm human verification and zero crypto jargon.
- **Presentation:** Full-focus `.sheet` (`.large`) with its own `NavigationStack`.

**3-Step Flow:**
1. **Step 1: Scan the signed invitation or paste the link**
   - Live camera viewfinder clipped to `ConcentricRectangle(corners: .concentric)` / `24 pt` continuous rounded rect with crisp corner registration ticks.
   - Instruction below frame: `"Run zdr remote pair on your computer and scan the code shown in your terminal."` (`zdr remote pair` styled in inline `SF Mono` pill).
   - Single secondary glass button: `"Enter code manually"` with a monospace link field and `"Paste"` fallback. A scanned or pasted signed invitation is the authenticated out-of-band channel and needs no second computer-side confirmation.
   - **Camera Permission Denied State:** Calm card explaining camera access is off with `"Open Settings"` and `"Enter code manually"`.
2. **Step 2: One clear confirmation, named for the computer**
   - Headline `"Pair <computer name>"` (for example `"Pair macbook-pro"`), the connection path (`"Direct on Wi-Fi"` or `"Private relay"`), and the large **6-character Verification Code** in `title2.weight(.semibold).monospaced()` (`482 917`) remain visible.
   - Calm prompt: `"Check that the code on <computer name> matches this one."`
   - Bottom actions: **`Pair <computer name>`** (the single primary action) and **Codes do not match** (destructive-tinted cancel aborting immediately). No extra steps are added between scanning and pairing.
   - **Never display** algorithm names (`X25519MLKEM768`, `ML-DSA-65`, `SAS`, `PQC`).
3. **Step 3: Clear success naming the computer**
   - Quiet `checkmark.shield.fill` in `zdrPositive` + `"Paired with <computer name>"` + `"<computer name> is ready for private remote sessions."` + `.sensoryFeedback(.success)` -> dismisses after `0.6 s` and activates the paired computer in the conversation canvas. Revoke/unpair lives in Settings and takes effect immediately.

---

### 4.5 Screen 5: Minimal Session Drawer / History

**Design Contract**
- **Primary Job:** Browse local-only sessions, confirm Zero Data Retention storage posture, and burn history instantaneously.
- **Presentation:** Native `.sheet` (`.large`) or leading edge slide-over preserving native swipe-to-dismiss.

**Layout & Anatomy**
- Header: `"Sessions"` + trailing circular glass `"Settings"` (`gearshape`) and `"New chat"` (`square.and.pencil`).
- **Single-Line Storage Posture Strip:** `lock.shield` `"Stored only on this iPhone"` (or `"Temporary session · Cleared on quit"` in RAM-only mode) in `zdrInkSecondary`.
- **Session List:** Grouped into `Today` and `Earlier`. Each row displays:
  - 1-line title (`.body.weight(.medium)`).
  - Subtitle (`.footnote`, `zdrInkSecondary`): target symbol + device name (`macbook-pro` or `ZDR Cloud`) + `· 14m ago`.
  - Trailing swipe action: **`Burn`** (`flame.fill`, `zdrDanger`) immediately deletes local ciphertext/state and wipes memory buffers.
- **Footer Burn Action:** Subtle bottom hairline button `flame` `"Burn all sessions"` (`zdrDanger`) opening native `.confirmationDialog("Erase all sessions on this iPhone?")` with destructive `"Burn all"` action.
- **Empty State:** `"No saved sessions. Conversations stay only on this iPhone until you burn them."`

---

### 4.6 Screen 6: Focused Settings Sheet

**Design Contract**
- **Primary Job:** Manage paired devices, ZDR retention posture, ZDR Cloud account sign-in, and appearance inside a clean native `.insetGrouped` `List` with zero bloat.
- **Presentation:** Native `.sheet` (`NavigationStack` + `List` `.listStyle(.insetGrouped)`).

**Current Settings groups:** Account & model, Product navigation (Account Hub, Cloud Sandboxes, and a single `Open admin console` row for owner/admin accounts that opens `https://zdr.sh/admin` in SFSafariViewController), Paired devices, Privacy & security (including the always-editable, default-off `Send error reports` toggle), Voice & dictation, Notifications, Appearance, and About. The retired hosted Agent and native admin console rows are gone; the initial Build 1 group sketches below remain the design lineage and the shipped list is the source of truth.
1. **Paired devices**
   - Each paired harness row (shows device alias + `"Connected"` / `"Offline"`). Tapping opens minimal detail view (Device name, Connection preference `Automatic` / `Private relay only`, Last seen, and full-width destructive **`Revoke device`** button; swipe-to-revoke also works directly on the list).
   - `"Pair new device"` button row.
2. **Privacy and retention**
   - `Session history` Picker: **On-device encrypted**, **Auto-burn after 24 hours**, **Temporary (RAM only)**.
   - `Lock with Face ID` Toggle.
   - `Require Face ID for high-risk approvals` Toggle (**default ON**).
   - `Burn all local data` destructive row (confirmation dialog).
3. **ZDR Cloud**
   - If signed out: **`Sign in with ZDR.sh`** primary row (launches the clean browser Device Login flow via `ASWebAuthenticationSession`; passkey is the first-class option on `zdr.sh`, with password, Google and GitHub fallbacks handled by the browser). API keys live behind the explicitly secondary **`Advanced: use an API key`** row and are never pushed as the normal path.
   - If signed in: Account email/slug row (`alessandro@zdr.sh` + `"Zero retention active"`), **`Default model`** push picker (clean list of ZDR catalog models, no pricing tables or charts), and **`Sign out`** destructive row (revokes token & clears Keychain).
4. **App**
   - `Appearance` Picker (`System` / `Light` / `Dark`).
   - `Haptic feedback` Toggle (default ON).
   - Quiet footer: `"ZDR.sh · Version <CFBundleShortVersionString>"` (currently `0.1.0`), read from the bundle rather than hard-coded.

---

## 5. Curated Micro-Interactions, Motion Tokens & Haptics

### 5.1 Motion Tokens (`ZDRMotion`)

Critically damped springs (`bounce: 0.0`) inspired by `uiarc/registry/motion-tokens.ts` and Apple HIG: responsive, settled, zero jitter.

| Token | SwiftUI `Animation` | Reduce Motion Substitute | Usage |
|---|---|---|---|
| `ZDRMotion.snappy` | `.spring(duration: 0.26, bounce: 0.0)` | `.easeOut(duration: 0.14)` | Press states, tool row expand/collapse, hold-release reset, chip dismissal |
| `ZDRMotion.smooth` | `.spring(duration: 0.40, bounce: 0.0)` | `.easeOut(duration: 0.18)` | Composer multiline growth, scroll-to-bottom reveal, offline banner appear |
| `ZDRMotion.morph` | `.spring(duration: 0.42, bounce: 0.0)` | `.easeOut(duration: 0.16)` (fade) | `GlassEffectContainer` + `.glassEffectID` morphs (Voice / Send / Stop, Harness Pill width, Approval settled bar) |
| `ZDRMotion.breathe` | `.easeInOut(duration: 1.4).repeatForever(autoreverses: true)` | Static `opacity(0.65)` | Quiet thinking status dot (`0.30` to `1.0` opacity) |

**Motion Principles:**
- Zero page-load choreography or staggered list entrances when switching screens or opening sheets.
- Every spatial transition is 100% interruptible and honors `@Environment(\.accessibilityReduceMotion)` (downgrading spatial morphs to `.glassEffectTransition(.identity)` + fast opacity crossfade).

### 5.2 Glass Morphing Choreography (`GlassEffectContainer` + `glassEffectID`)

- **Composer Action Morph:** Inside the bottom `GlassEffectContainer(spacing: 10)`, attach `.glassEffectID("composerAction", in: composerNS)` to the trailing circular orb. Switching between empty (`waveform`), ready (`arrow.up` inverted), and active (`stop.fill`) morphs smoothly under `ZDRMotion.morph` with `.contentTransition(.symbolEffect(.replace))`.
- **Harness Target Pill Morph:** Switching from `"ZDR Cloud"` to `"macbook-pro · main"` smoothly animates capsule width with `ZDRMotion.morph`.
- **Scroll-to-Bottom Materialize:** Lives in the bottom `GlassEffectContainer` with `.glassEffectTransition(.materialize)` so it condenses seamlessly above the composer when scrolled away from bottom and dissolves on arrival.

### 5.3 Streaming Cadence & Quiet Thinking Indicator

- **No Shimmer Slop:** Zero gradient sweep bars, zero bouncing dots, zero spinning orbs.
- **Quiet Thinking Indicator:** A single `6 pt` dot in `zdrInkSecondary` gently breathing (`ZDRMotion.breathe`) next to a plain status verb (`"Thinking"`, `"Reading RelayClient.swift"`, `"Running tests · 4s"` with `.monospacedDigit()`).
- **Coalesced 30-60 Hz Commits:** Buffer SSE / WebSocket `text-delta` and `reasoning-delta` chunks and commit UI state every `16-33 ms` to keep ProMotion scrolling silky at 120 Hz.
- **Respectful Scroll Pinning:** Auto-follow new tokens only while pinned near bottom (`<= 48 pt` threshold). Any user upward drag immediately disengages auto-scroll and shows the floating glass `arrow.down` button.

### 5.4 Tactile Haptics Map (`sensoryFeedback`)

Honors user's `Haptic feedback` setting. **Never fire haptics per streamed token.**

| Event | SwiftUI `SensoryFeedback` |
|---|---|
| Switch harness target / expand or collapse tool trace | `.selection` |
| Send prompt | `.impact(weight: .light, intensity: 0.65)` |
| Stop active generation | `.impact(weight: .medium, intensity: 0.8)` |
| High or Critical approval sheet arrives | `.warning` |
| Hold-to-Confirm progress milestone ticks (`33%`, `66%`) | `.impact(weight: .rigid, intensity: 0.45)` |
| Hold-to-Confirm / Face ID approval committed / Pairing verified | `.success` |
| Approval denied / connection or zero-retention error | `.error` |
| Burn session / Burn all sessions | `.impact(weight: .heavy, intensity: 0.75)` |

---

## 6. Visual QA Rubric (For Simulator Verification Gate)

Our visual verifier runs captures on real Xcode 27.2 Simulators (`xcrun simctl io <UDID> screenshot <path>` and `xcrun simctl ui <UDID> appearance light|dark`).

### 6.1 Required Local Simulator Matrix (Verified Installed on This Mac)

- **Compact Width:** `iPhone 17e` (`AFA3669B-28A6-4700-9B42-29B8EEEF7815`)
- **Standard Hero:** `iPhone 18 Pro` (`76F3D785-4EAE-43D4-BCE9-5897F36CB7D0`)
- **Large Width:** `iPhone 18 Pro Max` (`FA88831A-0A3F-4A33-B18C-E0B8593A660C`)
- **Accessibility Stress Pass (on `iPhone 18 Pro`):** Light Mode, Dark Mode, Dynamic Type `AX2`, and Reduce Transparency ON.

**8 Mandatory Capture Scenarios:**
1. `01-canvas-empty-{light,dark}` — Empty Conversation Canvas (`ZDR.sh` wordmark, breathing room, top glass bar, floating composer, <= 3 starter chips).
2. `02-canvas-streaming-tools-{light,dark}` — Active conversation with user bubble, borderless editorial assistant prose, collapsed + expanded tool trace, horizontal-scroll code/diff block, Stop button morph.
3. `03-harness-switcher-{light,dark}` — Targets sheet showing ZDR Cloud, connected CLI/Desktop device (`Direct on Wi-Fi` / `Private relay`), offline device, and active running status.
4. `04-approval-standard-{light,dark}` — Approval sheet for standard risk (`Deny` + `Allow once`, provenance strip, command well, tabular expiry countdown).
5. `05-approval-destructive-{light,dark}` — Approval sheet for High/Critical risk (`High risk. Cannot be undone.` banner with full border, unified diff, `Hold to allow` Liquid Glass capsule).
6. `06-pairing-verify-{light,dark}` — Pairing QR viewfinder + Verification Code confirmation step (verifying zero crypto jargon!).
7. `07-session-drawer-{light,dark}` — Session Drawer (on-device storage posture strip, grouped sessions, Burn affordance).
8. `08-settings-and-a11y-{compact,ax2,reduce-transparency}` — Focused 4-section `.insetGrouped` Settings + `iPhone 17e` compact layout + `AX2` Dynamic Type + Reduce Transparency fallback.

### 6.2 Five-Dimension Scoring Matrix (25 Points · Pass Bar >= 22/25 + Zero P0s)

Score each dimension `0-5`:

| # | Dimension | Inspection Criteria | 5/5 Standard |
|---|---|---|---|
| **1** | **Anti-Slop Purity & Copy Discipline** | Zero gradients, zero nested cards, zero kickers/ALL-CAPS headers, zero left-edge bars, zero dashboard metrics, zero crypto/internal jargon, zero em dashes/emojis/trailing arrows. | Calm, editorial, unmistakably part of the `zdr.sh` family; zero AI-slop fingerprints. |
| **2** | **Liquid Glass Authenticity** | Strict 2-layer separation (glass ONLY on floating chrome; ZERO glass on prose, bubbles, code, diffs, or list rows); `GlassEffectContainer` cohesion; soft scroll edge feather; clean Reduce Transparency fallback. | Authentic iOS 26 refraction on chrome with razor-sharp reading legibility beneath. |
| **3** | **Typography, Contrast & Spacing** | Strict SF Pro vs SF Mono discipline; `.monospacedDigit()` on counters; >= 4.5:1 text contrast in Light & Dark Mode; 4/8 pt spacing grid; concentric corner radii; max weight `.semibold`. | Effortless 1-second scanability and long-form reading comfort. |
| **4** | **Native iOS Conformance & Ergonomics** | Native sheets, grouped lists, 100% SF Symbols, >= 44x44 pt touch targets, thumb-zone primary controls, zero safe-area / Dynamic Island / keyboard overlap, preserved swipe gestures. | Passes the Impeccable iOS Slop Test ("a fluent iPhone user trusts every control"). |
| **5** | **State Completeness & Edge Cases** | Clean handling of empty, offline/reconnecting, streaming, fail-closed zero-retention error, High/Critical hold-to-confirm, camera denied, long paths/branches, compact width, and `AX2` Dynamic Type. | Zero clipping, zero dead ends, clear recovery on every failure path. |

### 6.3 Automatic P0 Rejection Checklist (Any Hit = Immediate Fail)

- [ ] Any purple, violet, indigo, or multi-stop gradient anywhere in chrome, buttons, bubbles, or indicators.
- [ ] `.glassEffect()` applied to chat prose, user bubbles, code/diff wells, tool traces, or list rows.
- [ ] Any nested card-in-card or left-side vertical colored accent bar on a rounded container.
- [ ] Any uppercase eyebrow/kicker label above a heading, or font weight above `.semibold`.
- [ ] Any forbidden crypto or internal codename string (`X25519MLKEM768`, `ML-DSA`, `ML-KEM`, `PQC`, `FIPS`, `CNSA`, `BLAKE3`, `Shirudo`, `DSH`, `DGX Spark`, `Pico v2`, `SAS`) anywhere in UI or VoiceOver labels.
- [ ] Any em dash (`—`), decorative emoji, or trailing arrow (`→`) in user-facing UI copy.
- [ ] Any non-SF Symbol icon used in UI controls.
- [ ] Any interactive touch target smaller than `44 x 44 pt`.
- [ ] Any text failing 4.5:1 contrast (3:1 large) in Light Mode, Dark Mode, or Reduce Transparency mode.
- [ ] Any clipping or overlap under Dynamic Island, home indicator, keyboard, compact `iPhone 17e` width, or `AX2` Dynamic Type.
- [ ] Any pending Approval Sheet dismissible via accidental background swipe/tap, or High/Critical approval missing server-aligned Hold-to-Confirm (`900 ms` / `1400 ms`).
- [ ] Management chrome or operational metrics on the reading canvas that duplicate or crowd a dedicated sheet (Account Hub, Cloud Sandboxes).
- [ ] Any user-reachable hosted Agent row, tab, onboarding card, settings entry, approval, or notification, or any hosted Agent type/source file in the app or package. The retired surface and protocol stack must stay gone.
