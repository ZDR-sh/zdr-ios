import LocalAuthentication
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

// MARK: - Onboarding Flow Controller

/// Main-actor state controller for the 3-step first-run onboarding setup
/// (Welcome, Connect, Ready) with strict zero-residue API key hygiene.
@MainActor
@Observable
final class OnboardingFlowController {
    enum Step: Int, CaseIterable, Sendable {
        case welcome = 0
        case connect = 1
        case ready = 2

        static let totalCount = 3
    }

    var step: Step
    var hasAppeared: Bool
    var isStartingDeviceLogin = false
    var deviceLoginError: String?
    var copiedUserCode = false
    var showInlineAPIKey: Bool
    var apiKey: String
    var isVerifyingAPIKey: Bool
    var apiKeyError: String?
    var clipboardEmptyNotice = false
    var isAuthenticatingFaceID = false
    var faceIDNoticeMessage: String?
    var faceIDNoticeIsError = false

    var selectionHapticTick = 0
    var successHapticTick = 0

    private let authSessionPresenter: WebAuthSessionPresenter
    private let biometricGate: any BiometricAuthenticating
    private let canEvaluateDevicePasscode: @Sendable () -> Bool
    private var deviceLoginTask: Task<Void, Never>?
    private var pollNowTask: Task<Void, Never>?
    private var verifyAPIKeyTask: Task<Void, Never>?
    private var copyCodeResetTask: Task<Void, Never>?
    private var clipboardNoticeResetTask: Task<Void, Never>?
    private var biometricAuthTask: Task<Void, Never>?

    init(
        initialStep: Step = .welcome,
        initialHasAppeared: Bool = false,
        initialShowInlineAPIKey: Bool = false,
        initialAPIKey: String = "",
        initialIsVerifyingAPIKey: Bool = false,
        initialAPIKeyError: String? = nil,
        initialDeviceLoginError: String? = nil,
        authSessionPresenter: WebAuthSessionPresenter = WebAuthSessionPresenter(),
        biometricGate: any BiometricAuthenticating = BiometricApprovalGate(),
        canEvaluateDevicePasscode: @escaping @Sendable () -> Bool = {
            LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        }
    ) {
        self.step = initialStep
        self.hasAppeared = initialHasAppeared
        self.showInlineAPIKey = initialShowInlineAPIKey
        self.apiKey = initialAPIKey
        self.isVerifyingAPIKey = initialIsVerifyingAPIKey
        self.apiKeyError = initialAPIKeyError
        self.deviceLoginError = initialDeviceLoginError
        self.authSessionPresenter = authSessionPresenter
        self.biometricGate = biometricGate
        self.canEvaluateDevicePasscode = canEvaluateDevicePasscode
    }

    var canVerifyAPIKey: Bool {
        !isVerifyingAPIKey && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func markAppeared() {
        if !hasAppeared {
            hasAppeared = true
        }
    }

    func goToConnect() {
        selectionHapticTick += 1
        step = .connect
    }

    func goToReady() {
        selectionHapticTick += 1
        step = .ready
    }

    func goBack(coordinator: HarnessCoordinator) {
        selectionHapticTick += 1
        switch step {
        case .welcome:
            break
        case .connect:
            cancelDeviceLoginIfAuthorizing(coordinator: coordinator)
            clearSensitiveKeyInput()
            step = .welcome
        case .ready:
            step = .connect
        }
    }

    func skipToApp(coordinator: HarnessCoordinator, onComplete: () -> Void) {
        selectionHapticTick += 1
        cancelDeviceLoginIfAuthorizing(coordinator: coordinator)
        cleanup()
        onComplete()
    }

    func continueWithoutSigningIn(coordinator: HarnessCoordinator) {
        selectionHapticTick += 1
        cancelDeviceLoginIfAuthorizing(coordinator: coordinator)
        clearSensitiveKeyInput()
        step = .ready
    }

    func finishSetup(onComplete: () -> Void) {
        successHapticTick += 1
        cleanup()
        onComplete()
    }

    func toggleInlineAPIKey() {
        selectionHapticTick += 1
        showInlineAPIKey.toggle()
        apiKeyError = nil
        if !showInlineAPIKey {
            apiKey = ""
        }
    }

    func handleAPIKeyEdited() {
        if apiKeyError != nil {
            apiKeyError = nil
        }
        if clipboardEmptyNotice {
            clipboardEmptyNotice = false
        }
    }

    @discardableResult
    func pasteAPIKey(from readPasteboard: () -> String? = {
        #if canImport(UIKit)
        UIPasteboard.general.string
        #else
        nil
        #endif
    }) -> Bool {
        guard let raw = readPasteboard() else {
            showClipboardEmptyNotice()
            return false
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showClipboardEmptyNotice()
            return false
        }
        clipboardEmptyNotice = false
        clipboardNoticeResetTask?.cancel()
        apiKey = trimmed
        apiKeyError = nil
        selectionHapticTick += 1
        return true
    }

    private func showClipboardEmptyNotice() {
        clipboardEmptyNotice = true
        clipboardNoticeResetTask?.cancel()
        clipboardNoticeResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self else { return }
            self.clipboardEmptyNotice = false
        }
    }

    func beginDeviceLogin(
        coordinator: HarnessCoordinator,
        openBrowser: ((URL) -> Void)? = nil
    ) {
        deviceLoginTask?.cancel()
        selectionHapticTick += 1
        deviceLoginTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runDeviceLoginStart(coordinator: coordinator, openBrowser: openBrowser)
        }
    }

    func runDeviceLoginStart(
        coordinator: HarnessCoordinator,
        openBrowser: ((URL) -> Void)? = nil
    ) async {
        isStartingDeviceLogin = true
        deviceLoginError = nil
        coordinator.cloudAuthError = nil
        switch await DeviceLoginSheetView.startSignIn(with: coordinator) {
        case .success(let verifyURL):
            isStartingDeviceLogin = false
            guard !Task.isCancelled else { return }
            if case let .authorizing(userCode, _, _) = coordinator.cloudAuthState {
                SafePasteboard.copySensitive(userCode)
            }
            if let openBrowser {
                openBrowser(verifyURL)
            } else {
                authSessionPresenter.open(url: verifyURL) { [weak self] in
                    self?.handleBrowserDismissed(coordinator: coordinator)
                }
            }
        case .failure(let error):
            isStartingDeviceLogin = false
            guard !Task.isCancelled else { return }
            deviceLoginError = error.localizedDescription
        }
    }

    func openVerificationURL(_ url: URL, onCancel: (@MainActor () -> Void)? = nil) {
        selectionHapticTick += 1
        authSessionPresenter.open(url: url, onCancel: onCancel)
    }

    func copyCodeAndOpenVerificationURL(
        userCode: String,
        verificationURL: URL,
        coordinator: HarnessCoordinator
    ) {
        copyUserCode(userCode)
        authSessionPresenter.open(url: verificationURL) { [weak self] in
            self?.handleBrowserDismissed(coordinator: coordinator)
        }
    }

    /// Keeps RFC 8628 sign-in alive when the user closes the browser sheet after approving
    /// and immediately polls for token completion instead of canceling the login session.
    func handleBrowserDismissed(coordinator: HarnessCoordinator) {
        pollNowTask?.cancel()
        pollNowTask = Task { @MainActor in
            await coordinator.pollDeviceLoginNow()
        }
    }

    func setLockWithFaceID(_ enabled: Bool, coordinator: HarnessCoordinator) {
        if enabled {
            guard canEvaluateDevicePasscode() else {
                coordinator.lockWithFaceID = false
                faceIDNoticeMessage = "Set a device passcode in Settings before turning on Face ID lock."
                faceIDNoticeIsError = false
                return
            }
            faceIDNoticeMessage = nil
            faceIDNoticeIsError = false
            coordinator.lockWithFaceID = true
        } else {
            biometricAuthTask?.cancel()
            biometricAuthTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.confirmDisableFaceIDLock(coordinator: coordinator)
            }
        }
    }

    @discardableResult
    func confirmDisableFaceIDLock(coordinator: HarnessCoordinator) async -> Bool {
        guard !isAuthenticatingFaceID else { return false }
        isAuthenticatingFaceID = true
        faceIDNoticeMessage = nil
        faceIDNoticeIsError = false
        defer { isAuthenticatingFaceID = false }
        do {
            let confirmed = try await biometricGate.confirmHighRiskApproval(
                reason: "Confirm disabling Face ID app lock."
            )
            guard !Task.isCancelled else { return false }
            if confirmed {
                coordinator.lockWithFaceID = false
                return true
            }
            return false
        } catch {
            guard !Task.isCancelled else { return false }
            faceIDNoticeMessage = error.localizedDescription
            faceIDNoticeIsError = true
            return false
        }
    }

    func copyUserCode(_ code: String, resetDelay: Duration = .seconds(1.5)) {
        SafePasteboard.copySensitive(code)
        selectionHapticTick += 1
        copiedUserCode = true
        copyCodeResetTask?.cancel()
        copyCodeResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: resetDelay)
            guard !Task.isCancelled, let self else { return }
            self.copiedUserCode = false
        }
    }

    func cancelDeviceLogin(coordinator: HarnessCoordinator) {
        selectionHapticTick += 1
        deviceLoginTask?.cancel()
        deviceLoginTask = nil
        pollNowTask?.cancel()
        pollNowTask = nil
        isStartingDeviceLogin = false
        authSessionPresenter.close()
        coordinator.cancelCloudDeviceLogin()
    }

    func beginVerifyAPIKey(coordinator: HarnessCoordinator) {
        guard canVerifyAPIKey else { return }
        verifyAPIKeyTask?.cancel()
        verifyAPIKeyTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runVerifyAPIKey(coordinator: coordinator)
        }
    }

    @discardableResult
    func runVerifyAPIKey(coordinator: HarnessCoordinator) async -> Bool {
        let submittedKey = apiKey
        isVerifyingAPIKey = true
        apiKeyError = nil
        if let error = await ManualAPIKeySheetView.submitAPIKey(submittedKey, to: coordinator) {
            isVerifyingAPIKey = false
            guard !Task.isCancelled else { return false }
            apiKeyError = error
            return false
        }
        apiKey = ""
        isVerifyingAPIKey = false
        guard !Task.isCancelled else { return false }
        successHapticTick += 1
        step = .ready
        return true
    }

    func handleCloudAuthStateChange(_ state: CloudAuthState) {
        if case .signedIn = state {
            authSessionPresenter.close()
            deviceLoginError = nil
            apiKeyError = nil
            apiKey = ""
            if step == .connect {
                successHapticTick += 1
                step = .ready
            }
        }
    }

    func handlePairedHarnessCountChange(oldCount: Int, newCount: Int) {
        if newCount > oldCount, step == .connect {
            clearSensitiveKeyInput()
            successHapticTick += 1
            step = .ready
        }
    }

    func handleScenePhaseChange(_ newPhase: ScenePhase) {
        if newPhase == .background {
            apiKey = ""
        }
    }

    func clearSensitiveKeyInput() {
        apiKey = ""
        apiKeyError = nil
    }

    func cleanup() {
        deviceLoginTask?.cancel()
        deviceLoginTask = nil
        pollNowTask?.cancel()
        pollNowTask = nil
        verifyAPIKeyTask?.cancel()
        verifyAPIKeyTask = nil
        copyCodeResetTask?.cancel()
        copyCodeResetTask = nil
        clipboardNoticeResetTask?.cancel()
        clipboardNoticeResetTask = nil
        biometricAuthTask?.cancel()
        biometricAuthTask = nil
        authSessionPresenter.close()
        apiKey = ""
    }

    private func cancelDeviceLoginIfAuthorizing(coordinator: HarnessCoordinator) {
        if case .authorizing = coordinator.cloudAuthState {
            coordinator.cancelCloudDeviceLogin()
        }
        authSessionPresenter.close()
    }
}

// MARK: - First-Run Onboarding Setup Screen

/// Serene native iOS 26/27 Liquid Glass first-run setup flow presented seamlessly
/// over the live root canvas. Supports full Obsidian Dark, Warm Paper Light,
/// High Contrast, AX2 Dynamic Type, and Reduce Motion parity.
struct OnboardingSetupView: View {
    nonisolated static let connectSubtitle = "Passkey first. Use your passkey, password, Google or GitHub account on zdr.sh."
    nonisolated static let apiKeySecondaryTitle = "Advanced: use an API key"
    nonisolated static let apiKeySecondarySubtitle = "For existing keys. Stored in this device's Keychain."
    nonisolated static let welcomeHeadline = "Private AI inference. Zero data retention."
    @Bindable var coordinator: HarnessCoordinator
    let onPairComputer: () -> Void
    let onComplete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @ScaledMetric(relativeTo: .body) private var iconColumnWidth: CGFloat = 26
    @FocusState private var isAPIKeyFocused: Bool
    @State private var flow: OnboardingFlowController
    @State private var keyboardScrollTask: Task<Void, Never>?
    @State private var apiKeyFocusTask: Task<Void, Never>?

    init(
        coordinator: HarnessCoordinator,
        onPairComputer: @escaping () -> Void,
        onComplete: @escaping () -> Void,
        initialStep: OnboardingFlowController.Step = .welcome,
        initialHasAppeared: Bool = false,
        initialShowInlineAPIKey: Bool = false,
        initialAPIKey: String = "",
        initialIsVerifyingAPIKey: Bool = false,
        initialAPIKeyError: String? = nil,
        initialDeviceLoginError: String? = nil,
        initialFlow: OnboardingFlowController? = nil,
        biometricGate: any BiometricAuthenticating = BiometricApprovalGate(),
        canEvaluateDevicePasscode: @escaping @Sendable () -> Bool = {
            LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        }
    ) {
        self.coordinator = coordinator
        self.onPairComputer = onPairComputer
        self.onComplete = onComplete
        _flow = State(
            initialValue: initialFlow ?? OnboardingFlowController(
                initialStep: initialStep,
                initialHasAppeared: initialHasAppeared,
                initialShowInlineAPIKey: initialShowInlineAPIKey,
                initialAPIKey: initialAPIKey,
                initialIsVerifyingAPIKey: initialIsVerifyingAPIKey,
                initialAPIKeyError: initialAPIKeyError,
                initialDeviceLoginError: initialDeviceLoginError,
                biometricGate: biometricGate,
                canEvaluateDevicePasscode: canEvaluateDevicePasscode
            )
        )
    }

    private var isHeroActive: Bool {
        scenePhase == .active && !reduceMotion
    }

    private var rowDividerInset: CGFloat {
        ZDRSpacing.md + iconColumnWidth + ZDRSpacing.sm
    }

    private var chatModels: [ZdrModelInfo] {
        coordinator.models.filter { !$0.isEmbedding }
    }

    private var nearbyPeers: [DiscoveredHarnessPeer] {
        coordinator.discoveredPeers.filter { peer in
            !coordinator.pairedHarnesses.contains(where: { $0.id == peer.harnessID })
        }
    }

    private var displayedDeviceLoginError: String? {
        if let local = flow.deviceLoginError, !local.isEmpty {
            return local
        }
        if let coordError = coordinator.cloudAuthError, !coordError.isEmpty {
            return coordError
        }
        return nil
    }

    private var activeModelContextLabel: String? {
        guard let model = chatModels.first(where: { $0.id == coordinator.selectedModelID }) else {
            return nil
        }
        return CloudModelPickerView.compactContextLabel(model.contextWindow)
    }

    var body: some View {
        ZStack {
            ZDRColor.canvas
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topChromeBar

                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: ZDRSpacing.lg) {
                            ZDROnboardingHeroView(
                                step: flow.step.rawValue,
                                isActive: isHeroActive,
                                compact: flow.step == .connect,
                                wordmarkSize: flow.step == .connect ? .regular : .large
                            )
                            .zdrLaunchReveal(
                                appeared: flow.hasAppeared,
                                delay: 0.0,
                                offsetY: 8,
                                blurRadius: 3,
                                scale: 0.97
                            )

                            switch flow.step {
                            case .welcome:
                                welcomeStepContent
                                    .transition(.opacity)
                            case .connect:
                                connectStepContent
                                    .transition(.opacity)
                            case .ready:
                                readyStepContent
                                    .transition(.opacity)
                            }
                        }
                        .frame(maxWidth: ZDRSpacing.proseMaxWidth)
                        .padding(.horizontal, ZDRSpacing.screenMargin)
                        .padding(.top, ZDRSpacing.xs)
                        .padding(.bottom, ZDRSpacing.xl)
                        .frame(maxWidth: .infinity)
                    }
                    .zdrSoftScrollEdge()
                    .scrollDismissesKeyboard(.interactively)
                    .safeAreaBar(edge: .bottom, spacing: 0) {
                        if flow.step != .connect {
                            bottomActionBar
                        }
                    }
                    .onChange(of: flow.showInlineAPIKey) { _, isExpanded in
                        guard isExpanded else { return }
                        scheduleScrollToVerifyAPIKey(using: scrollProxy)
                    }
                    .onChange(of: isAPIKeyFocused) { _, focused in
                        guard focused, flow.showInlineAPIKey else { return }
                        scheduleScrollToVerifyAPIKey(using: scrollProxy)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.container")
        .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: flow.step)
        .onAppear {
            flow.markAppeared()
        }
        .onDisappear {
            keyboardScrollTask?.cancel()
            keyboardScrollTask = nil
            apiKeyFocusTask?.cancel()
            apiKeyFocusTask = nil
            isAPIKeyFocused = false
            flow.cleanup()
        }
        .onChange(of: coordinator.cloudAuthState) { _, newState in
            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                flow.handleCloudAuthStateChange(newState)
            }
        }
        .onChange(of: coordinator.pairedHarnesses.count) { oldCount, newCount in
            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                flow.handlePairedHarnessCountChange(oldCount: oldCount, newCount: newCount)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            handleScenePhaseChanged(newPhase)
        }
        .zdrSensoryFeedback(.selection, trigger: flow.selectionHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.success, trigger: flow.successHapticTick, enabled: hapticsEnabled)
    }

    internal func handleScenePhaseChanged(_ newPhase: ScenePhase) {
        if newPhase == .background {
            apiKeyFocusTask?.cancel()
            apiKeyFocusTask = nil
            isAPIKeyFocused = false
        }
        flow.handleScenePhaseChange(newPhase)
    }

    internal func handleBackTap() {
        apiKeyFocusTask?.cancel()
        apiKeyFocusTask = nil
        isAPIKeyFocused = false
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            flow.goBack(coordinator: coordinator)
        }
    }

    // MARK: - Top Navigation Chrome

    private var topChromeBar: some View {
        GlassEffectContainer(spacing: ZDRSpacing.sm) {
            HStack(spacing: ZDRSpacing.xs) {
                if flow.step != .welcome {
                    Button(action: handleBackTap) {
                        Image(systemName: "chevron.left")
                            .font(.body.weight(.medium))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .zdrGlassChrome(in: Circle(), interactive: true)
                    .accessibilityIdentifier("onboarding.backButton")
                    .accessibilityLabel(Text("Back"))
                } else {
                    Color.clear
                        .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                        .accessibilityHidden(true)
                }

                Spacer(minLength: ZDRSpacing.xs)

                ZDROnboardingStepIndicator(
                    currentStep: flow.step.rawValue,
                    totalSteps: OnboardingFlowController.Step.totalCount
                )
                .accessibilityIdentifier("onboarding.stepIndicator")

                Spacer(minLength: ZDRSpacing.xs)

                if flow.step == .connect {
                    Button {
                        isAPIKeyFocused = false
                        flow.skipToApp(coordinator: coordinator, onComplete: onComplete)
                    } label: {
                        Text("Skip")
                            .font(ZDRTypography.control)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ZDRPressScaleButtonStyle())
                    .accessibilityIdentifier("onboarding.skipButton")
                } else {
                    Color.clear
                        .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.vertical, ZDRSpacing.xs)
        }
    }

    // MARK: - Step 0: Welcome

    private var welcomeStepContent: some View {
        let cardShape = RoundedRectangle(cornerRadius: ZDRRadius.sheetCard, style: .continuous)

        return VStack(spacing: ZDRSpacing.lg) {
            VStack(spacing: ZDRSpacing.xs) {
                Text(Self.welcomeHeadline)
                    .font(.title2.weight(.semibold))
                    .tracking(-0.4)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text("Private AI inference and encrypted control for your computer.")
                    .font(ZDRTypography.metadata)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, ZDRSpacing.sm)
            }
            .zdrLaunchReveal(
                appeared: flow.hasAppeared,
                delay: 0.05,
                offsetY: 8,
                blurRadius: 0,
                scale: 0.99
            )

            VStack(spacing: 0) {
                welcomePillarRow(
                    systemImage: "lock.shield",
                    iconColor: ZDRColor.positive,
                    title: "Zero data retention",
                    subtitle: "Prompts and replies are never stored or used for training."
                )
                .zdrLaunchReveal(appeared: flow.hasAppeared, delay: 0.10, offsetY: 10)

                ZDRHairlineDivider(leadingInset: rowDividerInset)

                welcomePillarRow(
                    systemImage: Self.onDeviceLockSymbol,
                    iconColor: ZDRColor.inkPrimary,
                    title: "Encrypted on this device",
                    subtitle: "Conversation history stays locked with hardware security."
                )
                .zdrLaunchReveal(appeared: flow.hasAppeared, delay: 0.16, offsetY: 10)

                ZDRHairlineDivider(leadingInset: rowDividerInset)

                welcomePillarRow(
                    systemImage: "desktopcomputer",
                    iconColor: ZDRColor.inkPrimary,
                    title: "Control your computer",
                    subtitle: "Pair with ZDR on Mac or Linux over an encrypted connection."
                )
                .zdrLaunchReveal(appeared: flow.hasAppeared, delay: 0.22, offsetY: 10)
            }
            .background(ZDRColor.surface, in: cardShape)
            .clipShape(cardShape)
            .zdrHairlineBorder(in: cardShape)
        }
    }

    private static var onDeviceLockSymbol: String {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad ? "lock.ipad" : "lock.iphone"
        #else
        "lock.shield"
        #endif
    }

    private func welcomePillarRow(
        systemImage: String,
        iconColor: Color,
        title: String,
        subtitle: String
    ) -> some View {
        HStack(alignment: .top, spacing: ZDRSpacing.sm) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .foregroundStyle(iconColor)
                .frame(width: iconColumnWidth, alignment: .center)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(ZDRTypography.listTitle)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(subtitle)
                    .font(ZDRTypography.metadata)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, ZDRSpacing.md)
        .padding(.vertical, ZDRSpacing.sm + 2)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Step 1: Connect Account or API Key

    private var connectStepContent: some View {
        VStack(spacing: ZDRSpacing.md) {
            VStack(spacing: ZDRSpacing.xs) {
                Text(coordinator.isCloudSignedIn ? "Connected to ZDR.sh" : "Connect to ZDR.sh")
                    .font(ZDRTypography.sheetTitle)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text(
                    coordinator.isCloudSignedIn
                        ? "Your account is active with zero data retention."
                        : Self.connectSubtitle
                )
                .font(ZDRTypography.metadata)
                .foregroundStyle(ZDRColor.inkSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, ZDRSpacing.sm)
            }

            if case let .signedIn(email, _, _) = coordinator.cloudAuthState {
                signedInConnectStack(email: email)
                    .transition(.opacity)
            } else if case let .authorizing(userCode, verificationURL, expiresAt) = coordinator.cloudAuthState {
                inlineDeviceLoginCard(
                    userCode: userCode,
                    verificationURL: verificationURL,
                    expiresAt: expiresAt
                )
                .transition(.opacity)
            } else {
                connectChoicesStack
                    .transition(.opacity)
            }
        }
    }

    internal func handleSignedInContinue() {
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            flow.goToReady()
        }
    }

    internal func handlePairComputerTap() {
        isAPIKeyFocused = false
        flow.selectionHapticTick += 1
        onPairComputer()
    }

    internal func handleRequestNewCode() {
        flow.beginDeviceLogin(coordinator: coordinator)
    }

    internal func handleCopyAndOpenVerification(userCode: String, verificationURL: URL) {
        flow.copyCodeAndOpenVerificationURL(
            userCode: userCode,
            verificationURL: verificationURL,
            coordinator: coordinator
        )
    }

    internal func handleCopyUserCode(_ userCode: String) {
        flow.copyUserCode(userCode)
    }

    internal func handleCancelDeviceLogin() {
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            flow.cancelDeviceLogin(coordinator: coordinator)
        }
    }

    internal func handleStartDeviceLoginFromChoices() {
        apiKeyFocusTask?.cancel()
        apiKeyFocusTask = nil
        isAPIKeyFocused = false
        flow.beginDeviceLogin(coordinator: coordinator)
    }

    internal func handleToggleInlineAPIKey() {
        apiKeyFocusTask?.cancel()
        apiKeyFocusTask = nil
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            flow.toggleInlineAPIKey()
        }
        if flow.showInlineAPIKey {
            apiKeyFocusTask = Task { @MainActor in
                await Task.yield()
                guard !Task.isCancelled, flow.showInlineAPIKey else { return }
                isAPIKeyFocused = true
            }
        } else {
            isAPIKeyFocused = false
        }
    }

    internal func handleSubmitAPIKey() {
        guard flow.canVerifyAPIKey else { return }
        isAPIKeyFocused = false
        flow.beginVerifyAPIKey(coordinator: coordinator)
    }

    internal func handlePasteAPIKey() {
        _ = flow.pasteAPIKey()
    }

    internal func handleVerifyAPIKeyTap() {
        isAPIKeyFocused = false
        flow.beginVerifyAPIKey(coordinator: coordinator)
    }

    internal func handleContinueWithoutSignIn() {
        isAPIKeyFocused = false
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            flow.continueWithoutSigningIn(coordinator: coordinator)
        }
    }

    internal func handleSelectReadyModel(_ modelID: String) {
        flow.selectionHapticTick += 1
        Task { await coordinator.selectModel(modelID) }
    }

    internal func handleSetFaceID(_ newValue: Bool) {
        flow.setLockWithFaceID(newValue, coordinator: coordinator)
    }

    internal func handleGoToConnect() {
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            flow.goToConnect()
        }
    }

    internal func handleSkipToApp() {
        flow.skipToApp(coordinator: coordinator, onComplete: onComplete)
    }

    @ViewBuilder
    internal var readyModelMenuContent: some View {
        ForEach(CloudModelCatalogPresentation.groups(chatModels)) { group in
            Section(group.title) {
                ForEach(group.models) { model in
                    Button { handleSelectReadyModel(model.id) } label: {
                        if model.id == coordinator.selectedModelID {
                            Label(model.displayName, systemImage: "checkmark")
                        } else {
                            Text(model.displayName)
                        }
                    }
                }
            }
        }
    }

    private func signedInConnectStack(email: String) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: ZDRRadius.sheetCard, style: .continuous)

        return VStack(spacing: ZDRSpacing.sm) {
            HStack(spacing: ZDRSpacing.sm) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.body.weight(.medium))
                    .foregroundStyle(ZDRColor.positive)
                    .frame(width: iconColumnWidth, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Signed in as \(email)")
                        .font(ZDRTypography.listTitle)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                    Text("Zero retention active")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.positive)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, ZDRSpacing.md)
            .padding(.vertical, ZDRSpacing.sm + 2)
            .background(ZDRColor.surface, in: cardShape)
            .clipShape(cardShape)
            .zdrHairlineBorder(in: cardShape)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.signedInStatusCard")

            Button(action: handleSignedInContinue) {
                Text("Continue")
                    .font(ZDRTypography.control)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .zdrPrimaryGlassButton()
            .accessibilityIdentifier("onboarding.signedInContinueButton")

            if !nearbyPeers.isEmpty {
                nearbyPeersCard
            }

            Button(action: handlePairComputerTap) {
                HStack(spacing: ZDRSpacing.sm) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.body.weight(.medium))
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .frame(width: iconColumnWidth, alignment: .center)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pair a computer")
                            .font(ZDRTypography.listTitle)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Control ZDR on Mac or Linux privately")
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, ZDRSpacing.md)
                .padding(.vertical, ZDRSpacing.sm + 2)
                .frame(minHeight: 56)
                .background(ZDRColor.surface, in: cardShape)
                .zdrHairlineBorder(in: cardShape)
                .contentShape(cardShape)
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .accessibilityIdentifier("onboarding.pairComputerButton")
        }
    }

    private func inlineDeviceLoginCard(
        userCode: String,
        verificationURL: URL,
        expiresAt: Date
    ) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: ZDRRadius.sheetCard, style: .continuous)

        return TimelineView(.animation(minimumInterval: 1.0, paused: scenePhase != .active || ZDRMotion.isAnimationsDisabledForTesting)) { context in
            let remaining = DeviceLoginSheetView.remainingSeconds(until: expiresAt, at: context.date)

            VStack(spacing: ZDRSpacing.md) {
                VerificationCodeDisplay(
                    code: userCode,
                    caption: "Approve on zdr.sh with your passkey. This code is copied automatically when the link needs it."
                )
                .accessibilityIdentifier("onboarding.deviceLoginCode")

                VStack(spacing: ZDRSpacing.xxs) {
                    HStack(spacing: ZDRSpacing.xs) {
                        if remaining > 0 {
                            ProgressView()
                                .controlSize(.small)
                                .tint(ZDRColor.inkSecondary)
                        }
                        Text(remaining > 0 ? "Waiting for approval in browser" : "Code expired")
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(remaining > 0 ? ZDRColor.inkSecondary : ZDRColor.warning)
                    }

                    if remaining > 0 {
                        Text(DeviceLoginSheetView.formatRemaining(remaining))
                            .font(ZDRTypography.micro.monospacedDigit())
                            .foregroundStyle(remaining <= 60 ? ZDRColor.warning : ZDRColor.inkTertiary)
                            .accessibilityIdentifier("onboarding.deviceLoginCountdown")
                    }
                }

                if let displayedDeviceLoginError {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle.fill",
                        message: displayedDeviceLoginError,
                        tone: .danger
                    )
                    .accessibilityIdentifier("onboarding.deviceLoginError")
                }

                if remaining <= 0 {
                    Button(action: handleRequestNewCode) {
                        HStack(spacing: ZDRSpacing.xs) {
                            if flow.isStartingDeviceLogin {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(ZDRColor.primaryActionInk)
                            }
                            Text(flow.isStartingDeviceLogin ? "Starting sign-in" : "Get a new code")
                                .font(ZDRTypography.control)
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .zdrPrimaryGlassButton()
                    .disabled(flow.isStartingDeviceLogin)
                    .accessibilityIdentifier("onboarding.requestNewCodeButton")
                } else {
                    Button { handleCopyAndOpenVerification(userCode: userCode, verificationURL: verificationURL) } label: {
                        HStack(spacing: ZDRSpacing.xs) {
                            Image(systemName: flow.copiedUserCode ? "checkmark" : "doc.on.doc")
                                .font(.footnote.weight(.medium))
                                .contentTransition(.symbolEffect(.replace))
                            Text(flow.copiedUserCode ? "Code copied, opening browser" : "Copy code and open browser")
                                .font(ZDRTypography.control)
                        }
                        .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .zdrPrimaryGlassButton()
                    .accessibilityIdentifier("onboarding.openBrowserButton")
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: ZDRSpacing.xs) {
                        copyCodeButton(userCode)
                        cancelDeviceLoginButton
                    }

                    VStack(spacing: ZDRSpacing.xs) {
                        copyCodeButton(userCode)
                        cancelDeviceLoginButton
                    }
                }
            }
            .padding(ZDRSpacing.md)
            .background(ZDRColor.surface, in: cardShape)
            .clipShape(cardShape)
            .zdrHairlineBorder(in: cardShape)
        }
    }

    private func copyCodeButton(_ userCode: String) -> some View {
        Button { handleCopyUserCode(userCode) } label: {
            HStack(spacing: 6) {
                Image(systemName: flow.copiedUserCode ? "checkmark" : "doc.on.doc")
                    .font(.footnote.weight(.medium))
                    .contentTransition(.symbolEffect(.replace))
                Text(flow.copiedUserCode ? "Copied" : "Copy code")
                    .font(ZDRTypography.control)
            }
            .foregroundStyle(flow.copiedUserCode ? ZDRColor.positive : ZDRColor.inkPrimary)
            .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget)
        }
        .zdrSecondaryGlassButton()
        .accessibilityIdentifier("onboarding.copyCodeButton")
    }

    private var cancelDeviceLoginButton: some View {
        Button(action: handleCancelDeviceLogin) {
            Text("Cancel")
                .font(ZDRTypography.control)
                .foregroundStyle(ZDRColor.dangerText)
                .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget)
        }
        .zdrSecondaryGlassButton()
        .accessibilityIdentifier("onboarding.cancelDeviceLoginButton")
    }

    private var connectChoicesStack: some View {
        let cardShape = RoundedRectangle(cornerRadius: ZDRRadius.sheetCard, style: .continuous)
        let fieldShape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)

        return VStack(spacing: ZDRSpacing.sm) {
            Button(action: handleStartDeviceLoginFromChoices) {
                HStack(spacing: ZDRSpacing.xs) {
                    if flow.isStartingDeviceLogin {
                        ProgressView()
                            .controlSize(.small)
                            .tint(ZDRColor.primaryActionInk)
                    }
                    Text(flow.isStartingDeviceLogin ? "Starting sign-in" : "Sign in with ZDR.sh")
                        .font(ZDRTypography.control)
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .zdrPrimaryGlassButton()
            .disabled(flow.isStartingDeviceLogin)
            .accessibilityIdentifier("onboarding.signInButton")

            if let error = displayedDeviceLoginError {
                ZDRSectionNotice(
                    systemImage: "exclamationmark.triangle.fill",
                    message: error,
                    tone: .danger
                )
                .accessibilityIdentifier("onboarding.deviceLoginError")
            }

            // Inline API key disclosure card (zero nested sheet pileups)
            VStack(alignment: .leading, spacing: 0) {
                Button(action: handleToggleInlineAPIKey) {
                    HStack(spacing: ZDRSpacing.sm) {
                        Image(systemName: "key")
                            .font(.body.weight(.medium))
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .frame(width: iconColumnWidth, alignment: .center)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(Self.apiKeySecondaryTitle)
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(Self.apiKeySecondarySubtitle)
                                .font(ZDRTypography.metadata)
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .rotationEffect(.degrees(flow.showInlineAPIKey ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, ZDRSpacing.md)
                    .padding(.vertical, ZDRSpacing.sm + 2)
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ZDRPressScaleButtonStyle())
                .accessibilityIdentifier("onboarding.apiKeyExpandButton")
                .accessibilityValue(Text(flow.showInlineAPIKey ? "Expanded" : "Collapsed"))

                if flow.showInlineAPIKey {
                    ZDRHairlineDivider()

                    VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                        Text("Stored securely in this device's Keychain and never backed up to iCloud.")
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: ZDRSpacing.xs) {
                            SecureField("zdr-...", text: $flow.apiKey)
                                .font(ZDRTypography.inlineCode)
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .keyboardType(.asciiCapable)
                                .autocorrectionDisabled(true)
                                .textInputAutocapitalization(.never)
                                .submitLabel(.go)
                                .focused($isAPIKeyFocused)
                                .onSubmit(handleSubmitAPIKey)
                                .onChange(of: flow.apiKey) { _, _ in
                                    flow.handleAPIKeyEdited()
                                }
                                .accessibilityIdentifier("onboarding.apiKeyField")

                            Button(action: handlePasteAPIKey) {
                                Text("Paste")
                                    .font(ZDRTypography.metadata.weight(.medium))
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .padding(.horizontal, ZDRSpacing.sm)
                                    .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                                    .background(ZDRColor.surfaceElevated, in: Capsule())
                                    .zdrHairlineBorder(in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(ZDRPressScaleButtonStyle())
                            .accessibilityIdentifier("onboarding.pasteAPIKeyButton")
                        }
                        .padding(.horizontal, ZDRSpacing.sm)
                        .padding(.vertical, 6)
                        .background(ZDRColor.codeWell, in: fieldShape)
                        .zdrHairlineBorder(in: fieldShape, color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)

                        if flow.clipboardEmptyNotice {
                            Text("Clipboard is empty")
                                .font(ZDRTypography.micro)
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .accessibilityIdentifier("onboarding.clipboardEmptyNotice")
                        }

                        if let apiKeyError = flow.apiKeyError, !apiKeyError.isEmpty {
                            ZDRSectionNotice(
                                systemImage: "exclamationmark.triangle.fill",
                                message: apiKeyError,
                                tone: .danger
                            )
                            .accessibilityIdentifier("onboarding.apiKeyError")
                        }

                        Button(action: handleVerifyAPIKeyTap) {
                            HStack(spacing: ZDRSpacing.xs) {
                                if flow.isVerifyingAPIKey {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(ZDRColor.primaryActionInk)
                                }
                                Text(flow.isVerifyingAPIKey ? "Verifying key" : "Verify and continue")
                                    .font(ZDRTypography.control)
                            }
                            .frame(maxWidth: .infinity, minHeight: 46)
                        }
                        .zdrPrimaryGlassButton()
                        .disabled(!flow.canVerifyAPIKey)
                        .accessibilityIdentifier("onboarding.verifyAPIKeyButton")
                    }
                    .padding(ZDRSpacing.md)
                    .id("onboarding.verifyAPIKeyAnchor")
                }
            }
            .background(ZDRColor.surface, in: cardShape)
            .clipShape(cardShape)
            .zdrHairlineBorder(in: cardShape)

            if !nearbyPeers.isEmpty {
                nearbyPeersCard
            }

            // Pair a computer instead
            Button(action: handlePairComputerTap) {
                HStack(spacing: ZDRSpacing.sm) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.body.weight(.medium))
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .frame(width: iconColumnWidth, alignment: .center)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pair a computer instead")
                            .font(ZDRTypography.listTitle)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Control ZDR on Mac or Linux privately")
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, ZDRSpacing.md)
                .padding(.vertical, ZDRSpacing.sm + 2)
                .frame(minHeight: 56)
                .background(ZDRColor.surface, in: cardShape)
                .zdrHairlineBorder(in: cardShape)
                .contentShape(cardShape)
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .accessibilityIdentifier("onboarding.pairComputerButton")

            Button(action: handleContinueWithoutSignIn) {
                Text("Continue without signing in")
                    .font(ZDRTypography.metadata.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ZDRPressScaleButtonStyle())
            .padding(.top, ZDRSpacing.xxs)
            .accessibilityIdentifier("onboarding.continueWithoutSignInButton")
        }
    }

    private var nearbyPeersCard: some View {
        let cardShape = RoundedRectangle(cornerRadius: ZDRRadius.sheetCard, style: .continuous)

        return VStack(alignment: .leading, spacing: 0) {
            Text("Nearby on Wi-Fi")
                .font(ZDRTypography.micro.weight(.medium))
                .foregroundStyle(ZDRColor.inkSecondary)
                .padding(.horizontal, ZDRSpacing.md)
                .padding(.top, ZDRSpacing.sm)
                .padding(.bottom, ZDRSpacing.xs)
                .accessibilityAddTraits(.isHeader)

            ForEach(Array(nearbyPeers.enumerated()), id: \.element.id) { index, peer in
                if index > 0 {
                    ZDRHairlineDivider(leadingInset: rowDividerInset)
                }
                Button(action: handlePairComputerTap) {
                    HStack(spacing: ZDRSpacing.sm) {
                        Image(systemName: peer.kind == .desktop ? "desktopcomputer" : "terminal")
                            .font(.body.weight(.medium))
                            .foregroundStyle(ZDRColor.positive)
                            .frame(width: iconColumnWidth, alignment: .center)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(peer.displayName)
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Available to pair")
                                .font(ZDRTypography.metadata)
                                .foregroundStyle(ZDRColor.inkSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "qrcode.viewfinder")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, ZDRSpacing.md)
                    .padding(.vertical, ZDRSpacing.sm)
                    .frame(minHeight: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ZDRPressScaleButtonStyle())
                .accessibilityIdentifier("onboarding.nearbyPeer.\(peer.id)")
            }
        }
        .background(ZDRColor.surface, in: cardShape)
        .clipShape(cardShape)
        .zdrHairlineBorder(in: cardShape)
    }

    // MARK: - Step 2: Ready

    private var readySubtitle: String {
        if coordinator.isCloudSignedIn {
            return "Your account is connected with zero data retention."
        }
        if !coordinator.pairedHarnesses.isEmpty {
            return "Your paired computer is ready for private remote sessions."
        }
        return "You can sign in or pair a computer anytime in Settings."
    }

    private var readyStepContent: some View {
        let cardShape = RoundedRectangle(cornerRadius: ZDRRadius.sheetCard, style: .continuous)

        return VStack(spacing: ZDRSpacing.lg) {
            VStack(spacing: ZDRSpacing.xs) {
                Text("You're all set")
                    .font(.title2.weight(.semibold))
                    .tracking(-0.4)
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                Text(readySubtitle)
                    .font(ZDRTypography.metadata)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, ZDRSpacing.sm)
            }

            VStack(spacing: 0) {
                readyAccountSummaryRow

                ZDRHairlineDivider(leadingInset: rowDividerInset)

                readyModelPickerRow

                ZDRHairlineDivider(leadingInset: rowDividerInset)

                readyFaceIDRow
            }
            .background(ZDRColor.surface, in: cardShape)
            .clipShape(cardShape)
            .zdrHairlineBorder(in: cardShape)

            if let faceIDNotice = flow.faceIDNoticeMessage, !faceIDNotice.isEmpty {
                ZDRSectionNotice(
                    systemImage: flow.faceIDNoticeIsError ? "exclamationmark.triangle.fill" : "info.circle",
                    message: faceIDNotice,
                    tone: flow.faceIDNoticeIsError ? .danger : .neutral
                )
                .accessibilityIdentifier("onboarding.faceIDNotice")
            }
        }
    }

    @ViewBuilder
    private var readyAccountSummaryRow: some View {
        switch coordinator.cloudAuthState {
        case .signedIn(let email, _, _):
            HStack(spacing: ZDRSpacing.sm) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.body.weight(.medium))
                    .foregroundStyle(ZDRColor.positive)
                    .frame(width: iconColumnWidth, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(email)
                        .font(ZDRTypography.listTitle)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.middle)
                    Text("Zero retention active")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.positive)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, ZDRSpacing.md)
            .padding(.vertical, ZDRSpacing.sm + 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.summaryAccountRow")

        case .signedOut, .authorizing:
            let pairedDevice = coordinator.pairedHarnesses.first
            HStack(spacing: ZDRSpacing.sm) {
                Image(systemName: "desktopcomputer")
                    .font(.body.weight(.medium))
                    .foregroundStyle(pairedDevice != nil ? ZDRColor.positive : ZDRColor.inkSecondary)
                    .frame(width: iconColumnWidth, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(pairedDevice?.displayName ?? "Ready for local pairing")
                        .font(ZDRTypography.listTitle)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(pairedDevice != nil ? "Encrypted connection ready" : "Sign in anytime in Settings")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(pairedDevice != nil ? ZDRColor.positive : ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, ZDRSpacing.md)
            .padding(.vertical, ZDRSpacing.sm + 2)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("onboarding.summaryAccountRow")
        }
    }

    private var readyModelPickerRow: some View {
        Menu {
            readyModelMenuContent
        } label: {
            let stacked = HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                Image(systemName: "cpu")
                    .font(.body.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(width: iconColumnWidth, alignment: .center)
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Default model")
                        .font(ZDRTypography.listTitle)
                        .foregroundStyle(ZDRColor.inkPrimary)
                    HStack(spacing: 5) {
                        Text(coordinator.activeModelDisplayName)
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                        if let ctx = activeModelContextLabel {
                            Text("·")
                                .font(ZDRTypography.metadata)
                                .foregroundStyle(ZDRColor.inkTertiary)
                                .accessibilityHidden(true)
                            Text(ctx)
                                .font(ZDRTypography.metadata.monospacedDigit())
                                .foregroundStyle(ZDRColor.inkTertiary)
                        }
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(ZDRColor.inkTertiary)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    stacked
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: ZDRSpacing.sm) {
                            Image(systemName: "cpu")
                                .font(.body.weight(.medium))
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .frame(width: iconColumnWidth, alignment: .center)
                                .accessibilityHidden(true)

                            Text("Default model")
                                .font(ZDRTypography.listTitle)
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .fixedSize(horizontal: true, vertical: false)

                            Spacer(minLength: ZDRSpacing.xs)

                            HStack(spacing: 5) {
                                Text(coordinator.activeModelDisplayName)
                                    .font(ZDRTypography.metadata)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .lineLimit(1)
                                if let ctx = activeModelContextLabel {
                                    Text(ctx)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(ZDRColor.inkTertiary)
                                }
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(ZDRColor.inkTertiary)
                                    .accessibilityHidden(true)
                            }
                        }

                        stacked
                    }
                }
            }
            .padding(.horizontal, ZDRSpacing.md)
            .padding(.vertical, ZDRSpacing.sm + 2)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("onboarding.modelPicker")
    }

    private var readyFaceIDRow: some View {
        let faceIDBinding = Binding<Bool>(
            get: { coordinator.lockWithFaceID },
            set: handleSetFaceID
        )

        return Toggle(isOn: faceIDBinding) {
            HStack(spacing: ZDRSpacing.sm) {
                Image(systemName: "faceid")
                    .font(.body.weight(.medium))
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .frame(width: iconColumnWidth, alignment: .center)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Lock with Face ID")
                        .font(ZDRTypography.listTitle)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Require authentication when returning to ZDR")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(ZDRColor.positive)
        .disabled(flow.isAuthenticatingFaceID)
        .padding(.horizontal, ZDRSpacing.md)
        .padding(.vertical, ZDRSpacing.sm + 2)
        .accessibilityIdentifier("onboarding.faceIDToggle")
    }

    private func scheduleScrollToVerifyAPIKey(using scrollProxy: ScrollViewProxy) {
        keyboardScrollTask?.cancel()
        keyboardScrollTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                scrollProxy.scrollTo("onboarding.verifyAPIKeyAnchor", anchor: .bottom)
            }
        }
    }

    // MARK: - Bottom Docked CTA Bar

    @ViewBuilder
    private var bottomActionBar: some View {
        switch flow.step {
        case .welcome:
            VStack(spacing: ZDRSpacing.xs) {
                Button(action: handleGoToConnect) {
                    Text("Get started")
                        .font(ZDRTypography.control)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .zdrPrimaryGlassButton()
                .accessibilityIdentifier("onboarding.getStartedButton")

                Button(action: handleSkipToApp) {
                    Text("Skip for now")
                        .font(ZDRTypography.metadata.weight(.medium))
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .frame(maxWidth: .infinity, minHeight: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ZDRPressScaleButtonStyle())
                .accessibilityIdentifier("onboarding.skipForNowButton")
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.top, ZDRSpacing.sm)
            .padding(.bottom, ZDRSpacing.xs)

        case .connect:
            EmptyView()

        case .ready:
            Button { flow.finishSetup(onComplete: onComplete) } label: {
                Text("Start chatting")
                    .font(ZDRTypography.control)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .zdrPrimaryGlassButton()
            .accessibilityIdentifier("onboarding.startChattingButton")
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.vertical, ZDRSpacing.sm)
        }
    }
}
