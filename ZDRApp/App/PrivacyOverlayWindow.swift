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
    #endif

    private init() {}

    func update(
        mode: PrivacyOverlayMode,
        onUnlock: @escaping @MainActor () -> Void
    ) {
        #if canImport(UIKit)
        switch mode {
        case .hidden:
            overlayWindow?.isHidden = true
            overlayWindow?.rootViewController = nil
            overlayWindow = nil
            hostingController = nil

        case .privacyVeil, .locked:
            let contentView = PrivacyOverlayContainerView(mode: mode, onUnlock: onUnlock)
            if let hostingController, let overlayWindow {
                hostingController.rootView = contentView
                overlayWindow.isHidden = false
                overlayWindow.makeKeyAndVisible()
            } else if let scene = activeWindowScene() {
                let window = UIWindow(windowScene: scene)
                window.windowLevel = UIWindow.Level.alert + 1
                window.backgroundColor = UIColor(red: 8.0 / 255.0, green: 8.0 / 255.0, blue: 11.0 / 255.0, alpha: 1.0)
                let host = UIHostingController(rootView: contentView)
                host.view.backgroundColor = window.backgroundColor
                window.rootViewController = host
                window.isHidden = false
                window.makeKeyAndVisible()
                self.overlayWindow = window
                self.hostingController = host
            }
        }
        #endif
    }

    #if canImport(UIKit)
    private func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
    }
    #endif
}

private struct PrivacyOverlayContainerView: View {
    let mode: PrivacyOverlayMode
    let onUnlock: @MainActor () -> Void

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
                        Label("Unlock with Face ID", systemImage: "faceid")
                            .font(ZDRTypography.control)
                            .frame(minHeight: ZDRSpacing.minTouchTarget)
                            .padding(.horizontal, ZDRSpacing.lg)
                    }
                    .zdrPrimaryGlassButton()
                    .padding(.bottom, ZDRSpacing.xxl)
                }
            }
        }
    }
}
