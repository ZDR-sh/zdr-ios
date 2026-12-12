import LocalAuthentication
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ZDRDesignSystem

/// Overlay states rendered above ALL presented sheets, alerts, and popovers via a
/// dedicated `UIWindow` at `UIWindow.Level.alert + 1`.
enum PrivacyOverlayMode: Equatable {
    case hidden
    case privacyVeil
    case locked(errorMessage: String?)
}

/// Manages a top-level `UIWindow` above UIKit modal presentations so `ZDRPrivacyVeil`
/// and `AppLockOverlay` completely obscure presented sheets (e.g. Approval, Diff,
/// Sessions, Settings) in App Switcher snapshots and while Face ID locked.
@MainActor
final class PrivacyOverlayWindowController {
    static let shared = PrivacyOverlayWindowController()

    #if canImport(UIKit)
    private var overlayWindow: UIWindow?
    private var hostingController: UIHostingController<PrivacyOverlayContainerView>?

    var isOverlayPresented: Bool {
        overlayWindow != nil && overlayWindow?.isHidden == false
    }

    var overlayWindowLevel: UIWindow.Level? {
        overlayWindow?.windowLevel
    }

    var isOverlayInteractive: Bool {
        overlayWindow?.isUserInteractionEnabled ?? false
    }

    var isOverlayKeyWindow: Bool {
        overlayWindow?.isKeyWindow ?? false
    }
    #endif

    init() {}

    func update(
        mode: PrivacyOverlayMode,
        onUnlock: @escaping @MainActor () -> Void
    ) {
        #if canImport(UIKit)
        switch mode {
        case .hidden:
            if let window = overlayWindow {
                let scene = window.windowScene
                window.isUserInteractionEnabled = false
                window.isHidden = true
                window.rootViewController = nil
                overlayWindow = nil
                hostingController = nil
                restorePrimaryKeyWindow(in: scene)
            }

        case .privacyVeil:
            // Obscure app-switcher snapshots without stealing key-window status or
            // blocking system sheets (Face ID, ASWebAuthenticationSession, file picker).
            presentOverlayWindow(
                mode: mode,
                interactive: false,
                stealKeyWindow: false,
                onUnlock: onUnlock
            )

        case .locked:
            presentOverlayWindow(
                mode: mode,
                interactive: true,
                stealKeyWindow: true,
                onUnlock: onUnlock
            )
        }
        #endif
    }

    #if canImport(UIKit)
    private func presentOverlayWindow(
        mode: PrivacyOverlayMode,
        interactive: Bool,
        stealKeyWindow: Bool,
        onUnlock: @escaping @MainActor () -> Void
    ) {
        let contentView = PrivacyOverlayContainerView(mode: mode, onUnlock: onUnlock)
        if let hostingController, let overlayWindow {
            hostingController.rootView = contentView
            overlayWindow.isUserInteractionEnabled = interactive
            overlayWindow.isHidden = false
            if stealKeyWindow {
                overlayWindow.makeKeyAndVisible()
            } else if overlayWindow.isKeyWindow {
                restorePrimaryKeyWindow(in: overlayWindow.windowScene)
            }
        } else if let scene = activeWindowScene() {
            let window = UIWindow(windowScene: scene)
            window.windowLevel = UIWindow.Level.alert + 1
            window.backgroundColor = UIColor(red: 8.0 / 255.0, green: 8.0 / 255.0, blue: 11.0 / 255.0, alpha: 1.0)
            window.isUserInteractionEnabled = interactive
            let host = UIHostingController(rootView: contentView)
            host.view.backgroundColor = window.backgroundColor
            window.rootViewController = host
            window.isHidden = false
            if stealKeyWindow {
                window.makeKeyAndVisible()
            }
            self.overlayWindow = window
            self.hostingController = host
        }
    }

    private func restorePrimaryKeyWindow(in scene: UIWindowScene?) {
        let targetScene = scene ?? activeWindowScene()
        guard let primary = targetScene?.windows.first(where: {
            $0 !== overlayWindow && !$0.isHidden && $0.windowLevel == .normal
        }) else {
            return
        }
        primary.makeKey()
    }

    private func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
    }
    #endif
}

struct UnlockBiometryPresentation: Equatable, Sendable {
    let title: String
    let systemImage: String

    static func presentation(for biometryType: LABiometryType) -> UnlockBiometryPresentation {
        switch biometryType {
        case .faceID:
            return UnlockBiometryPresentation(title: "Unlock with Face ID", systemImage: "faceid")
        case .touchID:
            return UnlockBiometryPresentation(title: "Unlock with Touch ID", systemImage: "touchid")
        case .opticID:
            return UnlockBiometryPresentation(title: "Unlock with Optic ID", systemImage: "opticid")
        case .none:
            return UnlockBiometryPresentation(title: "Unlock ZDR.sh", systemImage: "lock.open.fill")
        @unknown default:
            return UnlockBiometryPresentation(title: "Unlock ZDR.sh", systemImage: "lock.open.fill")
        }
    }

    static func current() -> UnlockBiometryPresentation {
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) else {
            return presentation(for: .none)
        }
        return presentation(for: context.biometryType)
    }
}

struct PrivacyOverlayContainerView: View {
    let mode: PrivacyOverlayMode
    let onUnlock: @MainActor () -> Void
    private let unlockPresentation: UnlockBiometryPresentation

    init(
        mode: PrivacyOverlayMode,
        unlockPresentation: UnlockBiometryPresentation = UnlockBiometryPresentation.current(),
        onUnlock: @escaping @MainActor () -> Void
    ) {
        self.mode = mode
        self.unlockPresentation = unlockPresentation
        self.onUnlock = onUnlock
    }

    var body: some View {
        switch mode {
        case .hidden:
            Color.clear
        case .privacyVeil:
            ZDRPrivacyVeil()
        case .locked(let errorMessage):
            ZStack {
                ZDRPrivacyVeil()

                VStack(spacing: ZDRSpacing.md) {
                    Spacer()

                    if let errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.dangerText)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, ZDRSpacing.xl)
                    }

                    Button {
                        onUnlock()
                    } label: {
                        Label(unlockPresentation.title, systemImage: unlockPresentation.systemImage)
                            .font(ZDRTypography.control)
                            .frame(minHeight: ZDRSpacing.minTouchTarget)
                            .padding(.horizontal, ZDRSpacing.lg)
                    }
                    .zdrPrimaryGlassButton()
                    .accessibilityIdentifier("privacy.unlockButton")
                    .padding(.bottom, ZDRSpacing.xxl)
                }
            }
        }
    }
}
