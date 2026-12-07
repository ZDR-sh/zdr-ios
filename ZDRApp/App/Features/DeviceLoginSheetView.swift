import AuthenticationServices
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ZDRDesignSystem
import ZDRProtocol

/// Clean browser Device Login sheet for ZDR Cloud sign-in via ASWebAuthenticationSession.
struct DeviceLoginSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @State private var isStarting: Bool
    @State private var showManualAPIKey = false
    @State private var errorMessage: String?
    @State private var authSessionPresenter = WebAuthSessionPresenter()
    @State private var signInTask: Task<Void, Never>?
    @State private var autoDismissTask: Task<Void, Never>?

    init(
        coordinator: HarnessCoordinator,
        initialIsStarting: Bool = false,
        initialErrorMessage: String? = nil
    ) {
        self.coordinator = coordinator
        _isStarting = State(initialValue: initialIsStarting)
        _errorMessage = State(initialValue: initialErrorMessage)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: ZDRSpacing.xl) {
                Spacer(minLength: ZDRSpacing.lg)

                ZDRWordmark(size: .regular)

                switch coordinator.cloudAuthState {
                case .signedOut:
                    VStack(spacing: ZDRSpacing.sm) {
                        Text("Sign in with your ZDR.sh account")
                            .font(ZDRTypography.sheetTitle)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .multilineTextAlignment(.center)
                        Text("Confirm sign-in in your browser to receive a dedicated device key stored in your iPhone Keychain.")
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, ZDRSpacing.md)

                case .authorizing(let userCode, let verificationURL, _):
                    VStack(spacing: ZDRSpacing.md) {
                        VerificationCodeDisplay(
                            code: userCode,
                            caption: "Confirm this code in the browser window to finish signing in."
                        )

                        Button {
                            authSessionPresenter.open(url: verificationURL)
                        } label: {
                            Text("Reopen browser")
                                .font(ZDRTypography.control)
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }
                        .zdrSecondaryGlassButton()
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

                if let errorMessage, !errorMessage.isEmpty {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle.fill",
                        message: errorMessage,
                        tone: .danger
                    )
                }

                Spacer()
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .background(ZDRColor.rail)
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        coordinator.cancelCloudDeviceLogin()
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
                        Button {
                            signInTask?.cancel()
                            signInTask = Task { await beginSignIn() }
                        } label: {
                            HStack(spacing: ZDRSpacing.xs) {
                                if isStarting {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(ZDRColor.primaryActionInk)
                                }
                                Text(isStarting ? "Starting sign-in" : "Continue in browser")
                                    .font(ZDRTypography.control)
                            }
                            .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .zdrPrimaryGlassButton()
                        .disabled(isStarting)

                        Button {
                            showManualAPIKey = true
                        } label: {
                            Text("Enter API key")
                                .font(ZDRTypography.control)
                                .frame(maxWidth: .infinity, minHeight: 46)
                        }
                        .zdrSecondaryGlassButton()
                        .disabled(isStarting)
                        .accessibilityIdentifier("deviceLogin.manualKeyButton")
                    } else if case .signedIn = coordinator.cloudAuthState {
                        Button {
                            dismiss()
                        } label: {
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
            .onChange(of: coordinator.cloudAuthState) { _, state in
                if case .signedIn = state {
                    authSessionPresenter.close()
                    autoDismissTask?.cancel()
                    autoDismissTask = Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        guard !Task.isCancelled else { return }
                        dismiss()
                    }
                }
            }
            .sheet(isPresented: $showManualAPIKey) {
                ManualAPIKeySheetView(coordinator: coordinator)
            }
            .onDisappear {
                signInTask?.cancel()
                signInTask = nil
                autoDismissTask?.cancel()
                autoDismissTask = nil
                authSessionPresenter.close()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @MainActor
    static func startSignIn(with coordinator: HarnessCoordinator) async -> Result<URL, Error> {
        do {
            return .success(try await coordinator.startCloudDeviceLogin())
        } catch {
            return .failure(error)
        }
    }

    private func beginSignIn() async {
        isStarting = true
        errorMessage = nil
        switch await Self.startSignIn(with: coordinator) {
        case .success(let verifyURL):
            isStarting = false
            guard !Task.isCancelled else { return }
            authSessionPresenter.open(url: verifyURL)
        case .failure(let error):
            isStarting = false
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

/// Compact SecureField API key fallback sheet.
struct ManualAPIKeySheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var isKeyFieldFocused: Bool
    @State private var apiKey: String
    @State private var isSaving: Bool
    @State private var errorMessage: String?
    @State private var saveTask: Task<Void, Never>?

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
            VStack(alignment: .leading, spacing: ZDRSpacing.md) {
                Text("Enter your ZDR.sh API key")
                    .font(ZDRTypography.sheetTitle)
                    .foregroundStyle(ZDRColor.inkPrimary)

                Text("Stored securely in this iPhone Keychain and never backed up to iCloud.")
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
                        .onSubmit {
                            guard !isSaving, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                return
                            }
                            isKeyFieldFocused = false
                            saveTask?.cancel()
                            saveTask = Task { await saveKey() }
                        }
                        .onChange(of: apiKey) { _, _ in
                            if errorMessage != nil {
                                errorMessage = nil
                            }
                        }

                    Button("Paste") {
                        if let pasted = Self.trimmedClipboardKey() {
                            apiKey = pasted
                            errorMessage = nil
                        }
                    }
                    .font(ZDRTypography.micro.weight(.medium))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .padding(.horizontal, ZDRSpacing.xs)
                    .padding(.vertical, 6)
                    .background(ZDRColor.surfaceElevated, in: Capsule())
                    .zdrHairlineBorder(in: Capsule())
                    .buttonStyle(.plain)
                    .disabled(isSaving)
                    .accessibilityIdentifier("manualAPIKey.pasteButton")
                }
                .padding(.horizontal, ZDRSpacing.sm)
                .padding(.vertical, 10)
                .background(ZDRColor.codeWell, in: fieldShape)
                .zdrHairlineBorder(in: fieldShape, color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)

                if let errorMessage, !errorMessage.isEmpty {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle.fill",
                        message: errorMessage,
                        tone: .danger
                    )
                }

                Spacer()
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.top, ZDRSpacing.lg)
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
                    Text(isSaving ? "Verifying key" : "Save key")
                        .font(ZDRTypography.control)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .zdrPrimaryGlassButton()
                .disabled(isSaving || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .padding(.horizontal, ZDRSpacing.screenMargin)
                .padding(.vertical, ZDRSpacing.sm)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .background {
                    isKeyFieldFocused = false
                    apiKey = ""
                }
            }
            .onDisappear {
                saveTask?.cancel()
                saveTask = nil
                apiKey = ""
            }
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

    private func saveKey() async {
        isSaving = true
        errorMessage = nil
        let submittedKey = apiKey
        if let error = await Self.submitAPIKey(submittedKey, to: coordinator) {
            isSaving = false
            guard !Task.isCancelled else { return }
            errorMessage = error
        } else {
            apiKey = ""
            isSaving = false
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }
}

@MainActor
final class WebAuthSessionPresenter: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func open(url: URL) {
        let authSession = ASWebAuthenticationSession(
            url: url,
            callbackURLScheme: "zdr"
        ) { _, _ in }
        authSession.presentationContextProvider = self
        authSession.prefersEphemeralWebBrowserSession = false
        self.session = authSession
        authSession.start()
    }

    func close() {
        session?.cancel()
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
