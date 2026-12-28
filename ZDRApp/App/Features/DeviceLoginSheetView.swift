import AuthenticationServices
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Main-actor controller for `DeviceLoginSheetView` enabling deterministic testing
/// of device login start, browser launch/cancel, and sensitive code copy reset.
@MainActor
@Observable
final class DeviceLoginFlowController {
    var isStarting: Bool
    var errorMessage: String?
    var copiedCode = false
    var selectionTick = 0

    let authSessionPresenter: WebAuthSessionPresenter
    private var signInTask: Task<Void, Never>?
    private var pollNowTask: Task<Void, Never>?
    private var autoDismissTask: Task<Void, Never>?
    private var copyResetTask: Task<Void, Never>?

    init(
        initialIsStarting: Bool = false,
        initialErrorMessage: String? = nil,
        authSessionPresenter: WebAuthSessionPresenter = WebAuthSessionPresenter()
    ) {
        self.isStarting = initialIsStarting
        self.errorMessage = initialErrorMessage
        self.authSessionPresenter = authSessionPresenter
    }

    func copyCodeBriefly(_ code: String, resetDelay: Duration = .seconds(1.5)) {
        SafePasteboard.copySensitive(code)
        copiedCode = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: resetDelay)
            guard !Task.isCancelled, let self else { return }
            self.copiedCode = false
        }
    }

    func startSignInTask(coordinator: HarnessCoordinator) {
        signInTask?.cancel()
        signInTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.beginSignIn(coordinator: coordinator)
        }
    }

    func beginSignIn(
        coordinator: HarnessCoordinator,
        openBrowser: ((URL) -> Void)? = nil
    ) async {
        isStarting = true
        errorMessage = nil
        coordinator.cloudAuthError = nil
        switch await DeviceLoginSheetView.startSignIn(with: coordinator) {
        case .success(let verifyURL):
            isStarting = false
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
            isStarting = false
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    func copyAndOpenBrowser(
        userCode: String,
        verificationURL: URL,
        coordinator: HarnessCoordinator,
        openBrowser: ((URL) -> Void)? = nil
    ) {
        selectionTick += 1
        copyCodeBriefly(userCode)
        if let openBrowser {
            openBrowser(verificationURL)
        } else {
            authSessionPresenter.open(url: verificationURL) { [weak self] in
                self?.handleBrowserDismissed(coordinator: coordinator)
            }
        }
    }

    /// Keeps RFC 8628 device sign-in alive when the user closes the browser sheet after approving
    /// and immediately polls for token completion instead of canceling the login session.
    func handleBrowserDismissed(coordinator: HarnessCoordinator) {
        pollNowTask?.cancel()
        pollNowTask = Task { @MainActor in
            await coordinator.pollDeviceLoginNow()
        }
    }

    func cancelSignIn(coordinator: HarnessCoordinator) {
        selectionTick += 1
        signInTask?.cancel()
        signInTask = nil
        pollNowTask?.cancel()
        pollNowTask = nil
        isStarting = false
        authSessionPresenter.close()
        coordinator.cancelCloudDeviceLogin()
    }

    func scheduleAutoDismissIfSignedIn(
        state: CloudAuthState,
        delay: Duration = .milliseconds(500),
        onDismiss: @escaping @MainActor () -> Void
    ) {
        guard case .signedIn = state else { return }
        authSessionPresenter.close()
        autoDismissTask?.cancel()
        autoDismissTask = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            onDismiss()
        }
    }

    func cleanup() {
        signInTask?.cancel()
        signInTask = nil
        pollNowTask?.cancel()
        pollNowTask = nil
        autoDismissTask?.cancel()
        autoDismissTask = nil
        copyResetTask?.cancel()
        copyResetTask = nil
        authSessionPresenter.close()
    }
}

/// Clean browser Device Login sheet for ZDR Cloud sign-in via ASWebAuthenticationSession.
struct DeviceLoginSheetView: View {
    /// First-class sign-in copy. The browser session on zdr.sh is the single
    /// place credentials are entered, with passkey offered first there.
    nonisolated static let signInHeadline = "Sign in with ZDR.sh"
    nonisolated static let signInMethodsSummary = "Passkey first. Use your passkey, password, Google or GitHub account on zdr.sh. Your device key stays in this device's Keychain."
    nonisolated static let apiKeySecondaryTitle = "Advanced: use an API key"

    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @State private var flow: DeviceLoginFlowController
    @State private var showManualAPIKey = false
    @State private var remainingAuthSeconds: Int?
    @State private var syncedExpiresAt: Date?

    init(
        coordinator: HarnessCoordinator,
        initialIsStarting: Bool = false,
        initialErrorMessage: String? = nil
    ) {
        self.coordinator = coordinator
        _flow = State(
            initialValue: DeviceLoginFlowController(
                initialIsStarting: initialIsStarting,
                initialErrorMessage: initialErrorMessage
            )
        )
    }

    private var displayedErrorMessage: String? {
        if let local = flow.errorMessage, !local.isEmpty {
            return local
        }
        if let coordError = coordinator.cloudAuthError, !coordError.isEmpty {
            return coordError
        }
        return nil
    }

    private var authorizingExpiresAt: Date? {
        if case .authorizing(_, _, let expiresAt) = coordinator.cloudAuthState {
            return expiresAt
        }
        return nil
    }

    private var countdownTaskKey: String {
        guard scenePhase == .active, let expiresAt = authorizingExpiresAt else {
            return "inactive"
        }
        return "active-\(expiresAt.timeIntervalSinceReferenceDate)"
    }

    private func currentRemainingSeconds(until expiresAt: Date) -> Int {
        if let remainingAuthSeconds, syncedExpiresAt == expiresAt {
            return remainingAuthSeconds
        }
        return Self.remainingSeconds(until: expiresAt, at: Date())
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: ZDRSpacing.xl) {
                        if !dynamicTypeSize.isAccessibilitySize {
                            Spacer(minLength: ZDRSpacing.md)
                        }

                        ZDRWordmark(size: .regular)

                        switch coordinator.cloudAuthState {
                        case .signedOut:
                            VStack(spacing: ZDRSpacing.sm) {
                                Text(Self.signInHeadline)
                                    .font(ZDRTypography.sheetTitle)
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                    .multilineTextAlignment(.center)
                                Text(Self.signInMethodsSummary)
                                    .font(ZDRTypography.metadata)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                                    .multilineTextAlignment(.center)
                            }
                            .padding(.horizontal, ZDRSpacing.md)

                        case .authorizing(let userCode, _, let expiresAt):
                            let remaining = currentRemainingSeconds(until: expiresAt)
                            VStack(spacing: ZDRSpacing.md) {
                                VerificationCodeDisplay(
                                    code: userCode,
                                    caption: "Approve on zdr.sh with your passkey. This code is copied automatically when the link needs it."
                                )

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
                                        Text(Self.formatRemaining(remaining))
                                            .font(ZDRTypography.micro.monospacedDigit())
                                            .foregroundStyle(remaining <= 60 ? ZDRColor.warning : ZDRColor.inkTertiary)
                                            .accessibilityIdentifier("deviceLogin.countdownLabel")
                                    }
                                }
                            }

                        case .signedIn(let email, _, _):
                            VStack(spacing: ZDRSpacing.xs) {
                                Image(systemName: "checkmark.shield.fill")
                                    .font(.system(size: 40))
                                    .foregroundStyle(ZDRColor.positive)
                                Text("Signed in")
                                    .font(ZDRTypography.sheetTitle)
                                    .foregroundStyle(ZDRColor.inkPrimary)
                                Text(email)
                                    .font(ZDRTypography.metadata)
                                    .foregroundStyle(ZDRColor.inkSecondary)
                            }
                        }

                        if let displayedErrorMessage {
                            ZDRSectionNotice(
                                systemImage: "exclamationmark.triangle.fill",
                                message: displayedErrorMessage,
                                tone: .danger
                            )
                            .accessibilityIdentifier("deviceLogin.errorNotice")
                        }

                        if !dynamicTypeSize.isAccessibilitySize {
                            Spacer(minLength: ZDRSpacing.md)
                        }
                    }
                    .padding(.horizontal, ZDRSpacing.screenMargin)
                    .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? ZDRSpacing.lg : 0)
                    .frame(
                        maxWidth: .infinity,
                        minHeight: proxy.size.height,
                        alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center
                    )
                }
                .scrollDismissesKeyboard(.interactively)
                .zdrSoftScrollEdge()
            }
            .background(ZDRColor.rail)
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        flow.cancelSignIn(coordinator: coordinator)
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("Close"))
                }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                VStack(spacing: ZDRSpacing.xs) {
                    if case .signedOut = coordinator.cloudAuthState {
                        Button(action: handleStartSignIn) {
                            HStack(spacing: ZDRSpacing.xs) {
                                if flow.isStarting {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(ZDRColor.primaryActionInk)
                                }
                                Text(flow.isStarting ? "Starting sign-in" : "Continue to ZDR.sh")
                                    .font(ZDRTypography.control)
                            }
                            .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .zdrPrimaryGlassButton()
                        .disabled(flow.isStarting)

                        Button(action: handleOpenManualAPIKey) {
                            Text(Self.apiKeySecondaryTitle)
                                .font(ZDRTypography.control)
                                .frame(maxWidth: .infinity, minHeight: 46)
                        }
                        .zdrSecondaryGlassButton()
                        .disabled(flow.isStarting)
                        .accessibilityIdentifier("deviceLogin.manualKeyButton")
                    } else if case let .authorizing(userCode, verificationURL, expiresAt) = coordinator.cloudAuthState {
                        let remaining = currentRemainingSeconds(until: expiresAt)
                        if remaining <= 0 {
                            Button(action: handleStartSignIn) {
                                HStack(spacing: ZDRSpacing.xs) {
                                    if flow.isStarting {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(ZDRColor.primaryActionInk)
                                    }
                                    Text(flow.isStarting ? "Starting sign-in" : "Get a new code")
                                        .font(ZDRTypography.control)
                                }
                                .frame(maxWidth: .infinity, minHeight: 50)
                            }
                            .zdrPrimaryGlassButton()
                            .disabled(flow.isStarting)
                            .accessibilityIdentifier("deviceLogin.requestNewCodeButton")
                        } else {
                            Button { handleCopyAndOpenBrowser(userCode: userCode, verificationURL: verificationURL) } label: {
                                HStack(spacing: ZDRSpacing.xs) {
                                    Image(systemName: flow.copiedCode ? "checkmark" : "doc.on.doc")
                                        .font(.footnote.weight(.medium))
                                        .contentTransition(.symbolEffect(.replace))
                                    Text(flow.copiedCode ? "Code copied, opening browser" : "Copy code and open browser")
                                        .font(ZDRTypography.control)
                                }
                                .frame(maxWidth: .infinity, minHeight: 50)
                            }
                            .zdrPrimaryGlassButton()
                            .accessibilityIdentifier("deviceLogin.copyAndOpenButton")
                        }

                        Button(action: handleCancelSignIn) {
                            Text("Cancel")
                                .font(ZDRTypography.control)
                                .foregroundStyle(ZDRColor.dangerText)
                                .frame(maxWidth: .infinity, minHeight: 46)
                        }
                        .zdrSecondaryGlassButton()
                        .accessibilityIdentifier("deviceLogin.cancelButton")
                    } else if case .signedIn = coordinator.cloudAuthState {
                        Button(action: handleDismissSheet) {
                            Text("Done")
                                .font(ZDRTypography.control)
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .zdrPrimaryGlassButton()
                    }
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.vertical, ZDRSpacing.sm)
            }
            .task(id: countdownTaskKey) {
                await runCountdownLoop()
            }
            .onChange(of: coordinator.cloudAuthState) { _, state in
                handleAuthStateChange(state)
            }
            .sheet(isPresented: $showManualAPIKey) {
                ManualAPIKeySheetView(coordinator: coordinator)
            }
            .onDisappear {
                flow.cleanup()
            }
            .zdrSensoryFeedback(.selection, trigger: flow.selectionTick, enabled: hapticsEnabled)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    internal func handleStartSignIn() {
        flow.startSignInTask(coordinator: coordinator)
    }

    internal func handleOpenManualAPIKey() {
        showManualAPIKey = true
    }

    internal func handleCopyAndOpenBrowser(userCode: String, verificationURL: URL) {
        flow.copyAndOpenBrowser(
            userCode: userCode,
            verificationURL: verificationURL,
            coordinator: coordinator
        )
    }

    internal func handleCancelSignIn() {
        flow.cancelSignIn(coordinator: coordinator)
    }

    internal func handleDismissSheet() {
        dismiss()
    }

    internal func runCountdownLoop(maxTicks: Int = .max, tickInterval: Duration = .seconds(1)) async {
        guard scenePhase == .active, let expiresAt = authorizingExpiresAt else {
            return
        }
        syncedExpiresAt = expiresAt
        var remaining = Self.remainingSeconds(until: expiresAt, at: Date())
        remainingAuthSeconds = remaining
        var ticks = 0
        while remaining > 0 && !Task.isCancelled && ticks < maxTicks {
            ticks += 1
            try? await Task.sleep(for: tickInterval)
            guard !Task.isCancelled else { return }
            remaining = Self.remainingSeconds(until: expiresAt, at: Date())
            remainingAuthSeconds = remaining
        }
    }

    internal func handleAuthStateChange(_ state: CloudAuthState) {
        flow.scheduleAutoDismissIfSignedIn(state: state) {
            dismiss()
        }
    }

    nonisolated static func remainingSeconds(until expiresAt: Date, at now: Date = Date()) -> Int {
        max(0, Int(expiresAt.timeIntervalSince(now).rounded(.down)))
    }

    nonisolated static func formatRemaining(_ seconds: Int) -> String {
        guard seconds > 0 else { return "Code expired" }
        let minutes = seconds / 60
        let remainder = seconds % 60
        return String(format: "%02d:%02d remaining", minutes, remainder)
    }

    @MainActor
    static func startSignIn(with coordinator: HarnessCoordinator) async -> Result<URL, Error> {
        do {
            return .success(try await coordinator.startCloudDeviceLogin())
        } catch {
            return .failure(error)
        }
    }
}

/// Compact SecureField API key fallback sheet.
struct ManualAPIKeySheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled
    @FocusState private var isKeyFieldFocused: Bool
    @State private var apiKey: String
    @State private var isSaving: Bool
    @State private var errorMessage: String?
    @State private var clipboardEmptyNotice = false
    @State private var clipboardNoticeResetTask: Task<Void, Never>?
    @State private var saveTask: Task<Void, Never>?
    @State private var selectionHapticTick = 0
    @State private var successHapticTick = 0
    @State private var errorHapticTick = 0

    init(
        coordinator: HarnessCoordinator,
        initialAPIKey: String = "",
        initialIsSaving: Bool = false,
        initialErrorMessage: String? = nil
    ) {
        self.coordinator = coordinator
        _apiKey = State(initialValue: initialAPIKey)
        _isSaving = State(initialValue: initialIsSaving)
        _errorMessage = State(initialValue: initialErrorMessage)
    }

    var body: some View {
        let fieldShape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ZDRSpacing.md) {
                    Text("Enter your ZDR.sh API key")
                        .font(ZDRTypography.sheetTitle)
                        .foregroundStyle(ZDRColor.inkPrimary)

                    Text("Stored securely in this device's Keychain and never backed up to iCloud.")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)

                    HStack(spacing: ZDRSpacing.xs) {
                        SecureField("zdr-...", text: $apiKey)
                            .font(ZDRTypography.inlineCode)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .keyboardType(.asciiCapable)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                            .submitLabel(.done)
                            .focused($isKeyFieldFocused)
                            .onSubmit(handleSubmitKeyField)
                            .onChange(of: apiKey) { _, _ in
                                handleAPIKeyEdited()
                            }

                        Button { handlePasteFromClipboard() } label: {
                            Text("Paste")
                                .font(ZDRTypography.micro.weight(.medium))
                                .foregroundStyle(ZDRColor.inkPrimary)
                                .padding(.horizontal, ZDRSpacing.sm)
                                .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                                .background(ZDRColor.surfaceElevated, in: Capsule())
                                .zdrHairlineBorder(in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                        .accessibilityIdentifier("manualAPIKey.pasteButton")
                    }
                    .padding(.horizontal, ZDRSpacing.sm)
                    .padding(.vertical, 6)
                    .background(ZDRColor.codeWell, in: fieldShape)
                    .zdrHairlineBorder(in: fieldShape, color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)

                    if clipboardEmptyNotice {
                        Text("Clipboard is empty")
                            .font(ZDRTypography.micro)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .accessibilityIdentifier("manualAPIKey.clipboardEmptyNotice")
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        ZDRSectionNotice(
                            systemImage: "exclamationmark.triangle.fill",
                            message: errorMessage,
                            tone: .danger
                        )
                    }
                }
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.top, ZDRSpacing.lg)
                .padding(.bottom, ZDRSpacing.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .zdrSoftScrollEdge()
            .background(ZDRColor.rail)
            .navigationTitle("API key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("Close"))
                }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                Button {
                    isKeyFieldFocused = false
                    saveTask?.cancel()
                    saveTask = Task { await saveKey() }
                } label: {
                    HStack(spacing: ZDRSpacing.xs) {
                        if isSaving {
                            ProgressView()
                                .controlSize(.small)
                                .tint(ZDRColor.primaryActionInk)
                        }
                        Text(isSaving ? "Verifying key" : "Save key")
                            .font(ZDRTypography.control)
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                }
                .zdrPrimaryGlassButton()
                .disabled(isSaving || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.vertical, ZDRSpacing.sm)
            }
            .onChange(of: scenePhase) { _, newPhase in
                handleScenePhaseChange(newPhase)
            }
            .onDisappear {
                saveTask?.cancel()
                saveTask = nil
                clipboardNoticeResetTask?.cancel()
                clipboardNoticeResetTask = nil
                apiKey = ""
            }
            .zdrSensoryFeedback(.selection, trigger: selectionHapticTick, enabled: hapticsEnabled)
            .zdrSensoryFeedback(.success, trigger: successHapticTick, enabled: hapticsEnabled)
            .zdrSensoryFeedback(.error, trigger: errorHapticTick, enabled: hapticsEnabled)
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    @MainActor
    static func trimmedClipboardKey(
        from readPasteboard: () -> String? = {
            #if canImport(UIKit)
            UIPasteboard.general.string
            #else
            nil
            #endif
        }
    ) -> String? {
        guard let raw = readPasteboard() else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    @MainActor
    static func submitAPIKey(_ rawKey: String, to coordinator: HarnessCoordinator) async -> String? {
        do {
            try await coordinator.signInWithAPIKey(rawKey)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    internal func handleSubmitKeyField() {
        guard !isSaving, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        isKeyFieldFocused = false
        saveTask?.cancel()
        saveTask = Task { await saveKey() }
    }

    internal func handleAPIKeyEdited() {
        if errorMessage != nil {
            errorMessage = nil
        }
        if clipboardEmptyNotice {
            clipboardEmptyNotice = false
        }
    }

    internal func handlePasteFromClipboard(readPasteboard: (() -> String?)? = nil) {
        let pasted: String?
        if let readPasteboard {
            pasted = Self.trimmedClipboardKey(from: readPasteboard)
        } else {
            pasted = Self.trimmedClipboardKey()
        }
        if let pasted {
            selectionHapticTick += 1
            clipboardEmptyNotice = false
            apiKey = pasted
            errorMessage = nil
        } else {
            clipboardEmptyNotice = true
            clipboardNoticeResetTask?.cancel()
            clipboardNoticeResetTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
                clipboardEmptyNotice = false
            }
        }
    }

    internal func handleScenePhaseChange(_ newPhase: ScenePhase) {
        if newPhase == .background {
            isKeyFieldFocused = false
            apiKey = ""
        }
    }

    internal func saveKey() async {
        isSaving = true
        errorMessage = nil
        let submittedKey = apiKey
        if let error = await Self.submitAPIKey(submittedKey, to: coordinator) {
            isSaving = false
            guard !Task.isCancelled else { return }
            errorMessage = error
            errorHapticTick += 1
        } else {
            apiKey = ""
            isSaving = false
            guard !Task.isCancelled else { return }
            successHapticTick += 1
            dismiss()
        }
    }
}

@MainActor
final class WebAuthSessionPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var isClosingProgrammatically = false
    private let sessionLauncher: ((URL, @escaping @MainActor (Error?) -> Void) -> Void)?

    init(sessionLauncher: ((URL, @escaping @MainActor (Error?) -> Void) -> Void)? = nil) {
        self.sessionLauncher = sessionLauncher
        super.init()
    }

    nonisolated static func isUserCancellationError(_ error: Error?) -> Bool {
        guard let authError = error as? ASWebAuthenticationSessionError else {
            return false
        }
        return authError.code == .canceledLogin
    }

    func open(url: URL, onCancel: (@MainActor () -> Void)? = nil) {
        close()
        isClosingProgrammatically = false
        if let sessionLauncher {
            sessionLauncher(url) { [weak self] error in
                self?.handleCompletion(error: error, onCancel: onCancel)
            }
            return
        }
        let authSession = ASWebAuthenticationSession(
            url: url,
            callbackURLScheme: "zdr"
        ) { [weak self] _, error in
            Task { @MainActor [weak self] in
                self?.handleCompletion(error: error, onCancel: onCancel)
            }
        }
        authSession.presentationContextProvider = self
        authSession.prefersEphemeralWebBrowserSession = false
        self.session = authSession
        authSession.start()
    }

    func handleCompletion(error: Error?, onCancel: (@MainActor () -> Void)?) {
        let wasCancelled = Self.isUserCancellationError(error)
        let programmaticClose = isClosingProgrammatically
        session = nil
        isClosingProgrammatically = false
        if wasCancelled && !programmaticClose {
            onCancel?()
        }
    }

    func close() {
        guard let activeSession = session else { return }
        isClosingProgrammatically = true
        activeSession.cancel()
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first {
            return window
        }
        if let firstScene = scenes.first {
            return UIWindow(windowScene: firstScene)
        }
        #endif
        preconditionFailure("No active UIWindowScene available for web authentication.")
    }
}
