import SwiftUI
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

@main
struct ZDRApp: App {
    @Environment(\.scenePhase) private var scenePhase

    @State private var coordinator: HarnessCoordinator
    @State private var isAppLocked: Bool
    @State private var lockErrorMessage: String?
    @State private var isUnlockInProgress = false
    @State private var pendingIncomingURL: URL?
    @State private var hasBootstrapped = false

    private let appLockGate = BiometricApprovalGate()

    init() {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
        #if targetEnvironment(simulator)
        let allowLoopback = true
        #else
        let allowLoopback = false
        #endif
        let coord = HarnessCoordinator(allowLoopbackForTesting: allowLoopback)
        _coordinator = State(initialValue: coord)
        // Enforce Face ID lock from cold launch (prevents swipe-kill bypass) while
        // keeping deterministic DEBUG Simulator QA fixture scenes uncovered when active.
        #if DEBUG
        let isQAScene = ZDRQAScene.fromArguments() != nil
        #else
        let isQAScene = false
        #endif
        _isAppLocked = State(initialValue: coord.lockWithFaceID && !isQAScene)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                ZDRColor.privacyObsidian
                    .ignoresSafeArea()
                RootAgentView(coordinator: coordinator)
                    .opacity(isAppLocked ? 0 : 1)
                    .allowsHitTesting(!isAppLocked)
            }
            .environment(\.zdrHapticsEnabled, coordinator.hapticsEnabled)
                .preferredColorScheme(resolvedColorScheme)
                .task {
                    syncPrivacyOverlayWindow()
                    if isAppLocked {
                        await unlockApp()
                    }
                    guard !hasBootstrapped else { return }
                    hasBootstrapped = true
                    await coordinator.bootstrap()
                }
                .onOpenURL { url in
                    handleIncomingURL(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    handleScenePhaseChange(newPhase)
                }
                .onChange(of: isAppLocked) { _, _ in
                    syncPrivacyOverlayWindow()
                }
                .onChange(of: lockErrorMessage) { _, _ in
                    syncPrivacyOverlayWindow()
                }
        }
    }

    private var resolvedColorScheme: ColorScheme? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--appearance"), args.indices.contains(idx + 1) {
            switch args[idx + 1].lowercased() {
            case "light": return .light
            case "dark": return .dark
            default: return nil
            }
        }
        // In QA fixture mode, follow Simulator system appearance (`simctl ui appearance light|dark`).
        if ZDRQAScene.fromArguments() != nil {
            return nil
        }
        #endif
        switch coordinator.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private var currentOverlayMode: PrivacyOverlayMode {
        if scenePhase != .active {
            return .privacyVeil
        }
        if isAppLocked {
            return .locked(errorMessage: lockErrorMessage)
        }
        return .hidden
    }

    private func syncPrivacyOverlayWindow() {
        PrivacyOverlayWindowController.shared.update(mode: currentOverlayMode) {
            Task { await unlockApp() }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "zdr",
              url.host()?.lowercased() == "pair" else {
            return
        }
        // Defer pairing links while Face ID locked so locked sessions cannot present sheets.
        if isAppLocked {
            pendingIncomingURL = url
            return
        }
        // Always route through the explicit verification sheet; never auto-pair silently.
        coordinator.activeSheet = .pairing
        Task {
            await coordinator.submitPairingURI(url.absoluteString)
        }
    }

    private func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .background:
            #if DEBUG
            let isQAScene = ZDRQAScene.fromArguments() != nil
            #else
            let isQAScene = false
            #endif
            if coordinator.lockWithFaceID && !isQAScene {
                isAppLocked = true
                lockErrorMessage = nil
            }
            syncPrivacyOverlayWindow()
        case .inactive:
            syncPrivacyOverlayWindow()
        case .active:
            syncPrivacyOverlayWindow()
            if isAppLocked {
                Task { await unlockApp() }
            }
        @unknown default:
            syncPrivacyOverlayWindow()
        }
    }

    private func unlockApp() async {
        guard isAppLocked, !isUnlockInProgress else { return }
        isUnlockInProgress = true
        lockErrorMessage = nil
        defer { isUnlockInProgress = false }

        do {
            let unlocked = try await appLockGate.confirmHighRiskApproval(reason: "Unlock zdr.sh")
            if unlocked {
                isAppLocked = false
                syncPrivacyOverlayWindow()
                if let deferredURL = pendingIncomingURL {
                    pendingIncomingURL = nil
                    handleIncomingURL(deferredURL)
                }
            }
        } catch {
            lockErrorMessage = error.localizedDescription
            syncPrivacyOverlayWindow()
        }
    }
}
