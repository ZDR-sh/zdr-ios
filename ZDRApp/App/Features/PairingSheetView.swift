import AVFoundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

/// Screen 4: Device Pairing Flow (QR Camera Scanner + 6-Digit Verification Code).
/// Zero cryptographic jargon; explicit user verification before trusting any device.
struct PairingSheetView: View {
    @Bindable var coordinator: HarnessCoordinator

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @FocusState private var isManualFieldFocused: Bool
    @State private var manualCode: String
    @State private var manualEntryError: String?
    @State private var submittedFromManualEntry = false
    @State private var clipboardEmptyNotice: Bool
    @State private var clipboardNoticeResetTask: Task<Void, Never>?
    @State private var copiedPairCommand = false
    @State private var copyCommandResetTask: Task<Void, Never>?
    @State private var pairSuccessBounceTick = 0
    @State private var selectionHapticTick = 0
    @State private var cameraAuthStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var successHapticTick = 0
    @State private var errorHapticTick = 0

    init(
        coordinator: HarnessCoordinator,
        initialManualCode: String = "",
        initialManualEntryError: String? = nil,
        initialClipboardEmptyNotice: Bool = false
    ) {
        self.coordinator = coordinator
        _manualCode = State(initialValue: initialManualCode)
        _manualEntryError = State(initialValue: initialManualEntryError)
        _clipboardEmptyNotice = State(initialValue: initialClipboardEmptyNotice)
    }

    private var pairingStateTransitionKey: String {
        switch coordinator.pairingState {
        case .scanning: return "scanning"
        case .manualEntry: return "manualEntry"
        case .connecting: return "connecting"
        case .verifying(let pending): return "verifying-\(pending.harnessID)"
        case .confirming: return "confirming"
        case .paired(let name): return "paired-\(name)"
        case .failed: return "failed"
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch coordinator.pairingState {
                case .scanning:
                    scanningView
                        .transition(.opacity)
                case .manualEntry:
                    manualEntryView
                        .transition(.opacity)
                case .connecting:
                    progressStateView(
                        title: "Connecting to device",
                        subtitle: "Establishing an end-to-end encrypted link."
                    )
                    .transition(.opacity)
                case .verifying(let pending):
                    verificationView(pending)
                        .transition(.opacity)
                case .confirming:
                    progressStateView(
                        title: "Completing pairing",
                        subtitle: "Saving verified device credentials."
                    )
                    .transition(.opacity)
                case .paired(let deviceName):
                    pairedSuccessView(deviceName: deviceName)
                        .transition(.opacity)
                case .failed(let message):
                    failedView(message: message)
                        .transition(.opacity)
                }
            }
            .animation(ZDRMotion.snappy(reduceMotion: reduceMotion), value: pairingStateTransitionKey)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ZDRColor.rail)
            .navigationTitle("Pair device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await coordinator.cancelPendingPairing() }
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(Text("Close"))
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                cameraAuthStatus = AVCaptureDevice.authorizationStatus(for: .video)
            } else if newPhase == .background {
                isManualFieldFocused = false
                manualCode = ""
            }
        }
        .onChange(of: coordinator.pairingState) { _, newState in
            switch newState {
            case .verifying:
                manualCode = ""
                manualEntryError = nil
                submittedFromManualEntry = false
            case .paired:
                manualCode = ""
                manualEntryError = nil
                submittedFromManualEntry = false
                successHapticTick += 1
            case .failed:
                errorHapticTick += 1
            default:
                break
            }
        }
        .zdrSensoryFeedback(.success, trigger: successHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.error, trigger: errorHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.selection, trigger: selectionHapticTick, enabled: hapticsEnabled)
        .onDisappear {
            copyCommandResetTask?.cancel()
            copyCommandResetTask = nil
            clipboardNoticeResetTask?.cancel()
            clipboardNoticeResetTask = nil
            manualCode = ""
            manualEntryError = nil
            submittedFromManualEntry = false
            clipboardEmptyNotice = false
        }
    }

    // MARK: - Step 1: QR Camera Scan

    private var scanningView: some View {
        ScrollView {
            VStack(spacing: ZDRSpacing.lg) {
                cameraViewfinder
                    .frame(maxWidth: 320)
                    .aspectRatio(1, contentMode: .fit)
                    .padding(.top, ZDRSpacing.md)

                VStack(spacing: ZDRSpacing.xs) {
                    let commandText = Text("zdr remote pair")
                        .font(.callout.monospaced())
                        .foregroundStyle(ZDRColor.inkPrimary)
                    let copyIconText = Text(Image(systemName: copiedPairCommand ? "checkmark" : "doc.on.doc"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(copiedPairCommand ? ZDRColor.positive : ZDRColor.inkTertiary)

                    Button {
                        selectionHapticTick += 1
                        copyPairCommand()
                    } label: {
                        Text("Run \(commandText) on your computer \(copyIconText)")
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, ZDRSpacing.sm)
                            .padding(.vertical, ZDRSpacing.xxs)
                            .frame(minHeight: ZDRSpacing.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ZDRPressScaleButtonStyle())
                    .accessibilityIdentifier("pairing.copyCommandButton")
                    .accessibilityLabel(Text(copiedPairCommand ? "Copied zdr remote pair" : "Copy zdr remote pair command"))

                    Text("ZDR Desktop: Settings, Remote")
                        .font(ZDRTypography.micro)
                        .foregroundStyle(ZDRColor.inkTertiary)

                    Text("Point the camera at the QR code shown in your terminal or desktop app.")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, ZDRSpacing.md)

                Button {
                    coordinator.pairingState = .manualEntry
                } label: {
                    Text("Enter code manually")
                        .font(ZDRTypography.control)
                        .frame(maxWidth: 320, minHeight: 50)
                }
                .zdrSecondaryGlassButton()
                .accessibilityIdentifier("pairing.enterManualButton")
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.bottom, ZDRSpacing.xl)
            .frame(maxWidth: .infinity)
        }
        .zdrSoftScrollEdge()
    }

    @ViewBuilder
    private var cameraViewfinder: some View {
        let shape = RoundedRectangle(cornerRadius: ZDRRadius.composer, style: .continuous)
        ZStack {
            #if targetEnvironment(simulator)
            simulatorCameraPlaceholder
            #else
            switch cameraAuthStatus {
            case .authorized:
                QRCodeScannerView { scannedValue in
                    Task {
                        await coordinator.submitPairingURI(scannedValue, deviceName: currentDeviceName)
                    }
                }
            case .notDetermined:
                VStack(spacing: ZDRSpacing.sm) {
                    Image(systemName: "camera")
                        .font(.title2)
                        .foregroundStyle(ZDRColor.inkSecondary)
                    Text("Camera permission is needed to scan the pairing code.")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .multilineTextAlignment(.center)
                    Button("Allow camera") {
                        Task {
                            let granted = await AVCaptureDevice.requestAccess(for: .video)
                            cameraAuthStatus = granted ? .authorized : .denied
                        }
                    }
                    .zdrPrimaryGlassButton()
                }
                .padding(ZDRSpacing.lg)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ZDRColor.codeWell)
            case .denied, .restricted:
                cameraDeniedPlaceholder
            @unknown default:
                cameraDeniedPlaceholder
            }
            #endif

            ViewfinderCornerBrackets()
                .stroke(ZDRColor.inkPrimary.opacity(0.85), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .padding(ZDRSpacing.lg)
                .allowsHitTesting(false)
        }
        .clipShape(shape)
        .zdrHairlineBorder(in: shape, color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)
    }

    private var simulatorCameraPlaceholder: some View {
        VStack(spacing: ZDRSpacing.sm) {
            Image(systemName: "qrcode.viewfinder")
                .font(.largeTitle.weight(.light))
                .foregroundStyle(ZDRColor.inkTertiary)
            Text("Camera preview requires a physical device.")
                .font(ZDRTypography.metadata)
                .foregroundStyle(ZDRColor.inkSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, ZDRSpacing.lg)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ZDRColor.codeWell)
    }

    internal func handleOpenAppSettings() { handleOpenAppSettings(urlOpener: nil) }
    internal func handleOpenAppSettings(urlOpener: ((URL) -> Void)?) {
        #if canImport(UIKit)
        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
            ZDRURLOpening.open(settingsURL, using: openURL, override: urlOpener)
        }
        #endif
    }

    internal func handleManualCodeChanged() {
        if manualEntryError != nil {
            manualEntryError = nil
        }
        if clipboardEmptyNotice {
            clipboardEmptyNotice = false
        }
    }

    internal func handlePastePairingURI(readPasteboard: (() -> String?)? = nil) {
        let pasted: String?
        if let readPasteboard {
            pasted = Self.trimmedClipboardPairingURI(from: readPasteboard)
        } else {
            pasted = Self.trimmedClipboardPairingURI()
        }
        if let pasted {
            selectionHapticTick += 1
            clipboardEmptyNotice = false
            manualEntryError = nil
            manualCode = pasted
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

    internal func handleSubmitManualPairingURI() async {
        isManualFieldFocused = false
        manualEntryError = nil
        clipboardEmptyNotice = false
        submittedFromManualEntry = true
        let value = manualCode
        await coordinator.submitPairingURI(value, deviceName: currentDeviceName)
        if case .failed(let message) = coordinator.pairingState, submittedFromManualEntry {
            manualEntryError = message
            coordinator.pairingState = .manualEntry
        } else if case .verifying = coordinator.pairingState {
            manualCode = ""
            manualEntryError = nil
            submittedFromManualEntry = false
        }
    }

    var cameraDeniedPlaceholder: some View {
        VStack(spacing: ZDRSpacing.sm) {
            Image(systemName: "video.slash")
                .font(.title2)
                .foregroundStyle(ZDRColor.inkSecondary)
            Text("Camera access is off")
                .font(ZDRTypography.listTitle)
                .foregroundStyle(ZDRColor.inkPrimary)
            Text("Enable camera access in Settings or paste the pairing link manually.")
                .font(ZDRTypography.metadata)
                .foregroundStyle(ZDRColor.inkSecondary)
                .multilineTextAlignment(.center)
            #if canImport(UIKit)
            if URL(string: UIApplication.openSettingsURLString) != nil {
                Button("Open Settings", action: handleOpenAppSettings)
                    .zdrSecondaryGlassButton()
                    .padding(.top, ZDRSpacing.xxs)
            }
            #endif
        }
        .padding(ZDRSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ZDRColor.codeWell)
    }

    // MARK: - Step 1b: Manual Pairing URI Entry

    private var manualEntryView: some View {
        let fieldShape = RoundedRectangle(cornerRadius: ZDRRadius.tool, style: .continuous)
        return ScrollView {
            VStack(alignment: .leading, spacing: ZDRSpacing.md) {
                Text("Enter pairing link")
                    .font(ZDRTypography.sheetTitle)
                    .foregroundStyle(ZDRColor.inkPrimary)

                Text("Copy the pairing link printed by zdr remote pair on your computer and paste it below.")
                    .font(ZDRTypography.metadata)
                    .foregroundStyle(ZDRColor.inkSecondary)

                HStack(alignment: .top, spacing: ZDRSpacing.xs) {
                    TextField("zdr://pair/v1?...", text: $manualCode, axis: .vertical)
                        .font(ZDRTypography.inlineCode)
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .lineLimit(2...5)
                        .keyboardType(.asciiCapable)
                        .autocorrectionDisabled(true)
                        .textInputAutocapitalization(.never)
                        .focused($isManualFieldFocused)
                        .onChange(of: manualCode) { _, _ in
                            handleManualCodeChanged()
                        }
                        .accessibilityIdentifier("pairing.manualTextField")

                    Button { handlePastePairingURI() } label: {
                        Text("Paste")
                            .font(ZDRTypography.micro.weight(.medium))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .padding(.horizontal, ZDRSpacing.sm)
                            .frame(minWidth: ZDRSpacing.minTouchTarget, minHeight: ZDRSpacing.minTouchTarget)
                            .background(ZDRColor.surfaceElevated, in: Capsule())
                            .zdrHairlineBorder(in: Capsule())
                            .contentShape(Capsule())
                    }
                    .buttonStyle(ZDRPressScaleButtonStyle())
                    .accessibilityIdentifier("pairing.pasteButton")
                }
                .padding(ZDRSpacing.sm)
                .background(ZDRColor.codeWell, in: fieldShape)
                .zdrHairlineBorder(in: fieldShape, color: ZDRColor.hairlineStrong, strongColor: ZDRColor.hairlineStrong)

                if clipboardEmptyNotice {
                    Text("Clipboard is empty")
                        .font(ZDRTypography.micro)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .accessibilityIdentifier("pairing.clipboardEmptyNotice")
                }

                if let manualEntryError, !manualEntryError.isEmpty {
                    ZDRSectionNotice(
                        systemImage: "exclamationmark.triangle.fill",
                        message: manualEntryError,
                        tone: .danger
                    )
                    .accessibilityIdentifier("pairing.manualErrorNotice")
                }

                VStack(spacing: ZDRSpacing.xs) {
                    Button {
                        Task { await handleSubmitManualPairingURI() }
                    } label: {
                        Text("Continue")
                            .font(ZDRTypography.control)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .zdrPrimaryGlassButton()
                    .disabled(manualCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        isManualFieldFocused = false
                        manualEntryError = nil
                        submittedFromManualEntry = false
                        coordinator.pairingState = .scanning
                    } label: {
                        Text("Scan QR code instead")
                            .font(ZDRTypography.control)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .zdrSecondaryGlassButton()
                }
                .padding(.top, ZDRSpacing.xs)
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.top, ZDRSpacing.lg)
        }
        .scrollDismissesKeyboard(.interactively)
        .zdrSoftScrollEdge()
    }

    // MARK: - Step 2: Verification Code Confirmation

    private func verificationView(_ pending: PendingPairingVerification) -> some View {
        PairingVerificationBodyView(
            coordinator: coordinator,
            pending: pending
        )
    }

    // MARK: - Step 3: Paired Success, Connecting & Failure

    private func progressStateView(title: String, subtitle: String) -> some View {
        VStack(spacing: ZDRSpacing.md) {
            ProgressView()
                .controlSize(.regular)
                .tint(ZDRColor.inkPrimary)
            Text(title)
                .font(ZDRTypography.sheetTitle)
                .foregroundStyle(ZDRColor.inkPrimary)
            Text(subtitle)
                .font(ZDRTypography.metadata)
                .foregroundStyle(ZDRColor.inkSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, ZDRSpacing.xl)
    }

    private func pairedSuccessView(deviceName: String) -> some View {
        VStack(spacing: ZDRSpacing.sm) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(ZDRColor.positive)
                .symbolEffect(.bounce, value: pairSuccessBounceTick)
                .accessibilityHidden(true)

            Text(Self.successTitle(for: deviceName))
                .font(ZDRTypography.sheetTitle)
                .foregroundStyle(ZDRColor.inkPrimary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("pairing.successTitle")

            Text(Self.successDetail(for: deviceName))
                .font(ZDRTypography.metadata)
                .foregroundStyle(ZDRColor.inkSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, ZDRSpacing.xl)
        .onAppear {
            guard !reduceMotion else { return }
            pairSuccessBounceTick += 1
        }
    }

    internal func copyPairCommand() {
        SafePasteboard.copySensitive("zdr remote pair")
        copiedPairCommand = true
        copyCommandResetTask?.cancel()
        copyCommandResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copiedPairCommand = false
        }
    }

    @MainActor
    static func trimmedClipboardPairingURI(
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

    /// One clear confirmation naming the computer being paired.
    nonisolated static func confirmationTitle(for deviceName: String) -> String {
        "Pair \(deviceName)"
    }

    /// The single primary action on the confirmation screen.
    nonisolated static func confirmationButtonTitle(for deviceName: String) -> String {
        "Pair \(deviceName)"
    }

    /// Clear success state naming the computer that is now paired.
    nonisolated static func successTitle(for deviceName: String) -> String {
        "Paired with \(deviceName)"
    }

    nonisolated static func successDetail(for deviceName: String) -> String {
        "\(deviceName) is ready for private remote sessions."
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

    private func failedView(message: String) -> some View {
        VStack(spacing: ZDRSpacing.md) {
            ZDRSectionNotice(
                systemImage: "exclamationmark.triangle.fill",
                message: message,
                tone: .danger
            )

            Button { coordinator.pairingState = .scanning } label: {
                Text("Try again")
                    .font(ZDRTypography.control)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .zdrPrimaryGlassButton()
        }
        .padding(.horizontal, ZDRSpacing.screenMargin)
    }

    private var currentDeviceName: String {
        #if canImport(UIKit)
        return UIDevice.current.name
        #else
        return "ZDR Mobile"
        #endif
    }

    nonisolated static func verificationIconName(
        for pending: PendingPairingVerification,
        discoveredPeers: [DiscoveredHarnessPeer],
        pairedHarnesses: [PairedHarnessStatus]
    ) -> String {
        if let peer = discoveredPeers.first(where: { $0.harnessID == pending.harnessID }) {
            return peer.kind == .desktop ? "desktopcomputer" : "terminal"
        }
        if let harness = pairedHarnesses.first(where: { $0.id == pending.harnessID }) {
            return harness.kind == .desktop ? "desktopcomputer" : "terminal"
        }
        let lower = pending.displayName.lowercased()
        if lower.contains("cli") || lower.contains("terminal") || lower.contains("linux") || lower.contains("server") {
            return "terminal"
        }
        return "desktopcomputer"
    }
}

// MARK: - Viewfinder Corner Registration Brackets

struct ViewfinderCornerBrackets: Shape {
    func path(in rect: CGRect) -> Path {
        let len: CGFloat = min(rect.width, rect.height) * 0.14
        var p = Path()

        // Top-left
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + len))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + len, y: rect.minY))

        // Top-right
        p.move(to: CGPoint(x: rect.maxX - len, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + len))

        // Bottom-right
        p.move(to: CGPoint(x: rect.maxX, y: rect.maxY - len))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.maxX - len, y: rect.maxY))

        // Bottom-left
        p.move(to: CGPoint(x: rect.minX + len, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - len))

        return p
    }
}

// MARK: - Real AVFoundation QR Scanner (Device Only)

#if !targetEnvironment(simulator) && canImport(UIKit)
private final class CaptureSessionRunner: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "sh.zdr.ios.camera.session")

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stop() {
        queue.async { [self] in
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }
}

private struct QRCodeScannerView: UIViewControllerRepresentable {
    let onDetect: @MainActor (String) -> Void

    func makeUIViewController(context: Context) -> QRCodeScannerController {
        QRCodeScannerController(onDetect: onDetect)
    }

    func updateUIViewController(_ uiViewController: QRCodeScannerController, context: Context) {}

    static func dismantleUIViewController(_ uiViewController: QRCodeScannerController, coordinator: ()) {
        uiViewController.stopCaptureSession()
    }
}

@MainActor
private final class QRCodeScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let onDetect: @MainActor (String) -> Void
    private let runner = CaptureSessionRunner()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var captureDevice: AVCaptureDevice?
    private var torchButton: UIButton?
    private var isTorchOn = false
    private var isSessionConfigured = false
    private var didEmitCode = false

    init(onDetect: @escaping @MainActor (String) -> Void) {
        self.onDetect = onDetect
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        configureCaptureSession()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        didEmitCode = false
        if isSessionConfigured {
            runner.start()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setTorch(enabled: false)
        runner.stop()
    }

    func stopCaptureSession() {
        setTorch(enabled: false)
        runner.stop()
    }

    deinit {
        runner.stop()
    }

    private func configureCaptureSession() {
        let session = runner.session
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            showCameraUnavailableFallback()
            return
        }
        session.addInput(input)

        let metadataOutput = AVCaptureMetadataOutput()
        guard session.canAddOutput(metadataOutput) else {
            showCameraUnavailableFallback()
            return
        }
        session.addOutput(metadataOutput)
        metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
        metadataOutput.metadataObjectTypes = [.qr]

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        self.previewLayer = preview
        self.captureDevice = device
        self.isSessionConfigured = true

        if device.hasTorch && device.isTorchAvailable {
            installTorchButton()
        }

        runner.start()
    }

    private func showCameraUnavailableFallback() {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        let iconView = UIImageView(image: UIImage(systemName: "video.slash"))
        iconView.tintColor = .secondaryLabel
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 24, weight: .regular)

        let label = UILabel()
        label.text = "Camera is unavailable on this device. Enter the pairing link manually below."
        label.font = UIFont.preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 0

        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(label)
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24)
        ])
    }

    private func installTorchButton() {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        button.tintColor = .white
        button.layer.cornerRadius = 22
        button.clipsToBounds = true
        button.accessibilityIdentifier = "pairing.torchButton"
        button.addAction(
            UIAction { [weak self] _ in
                self?.toggleTorch()
            },
            for: .touchUpInside
        )
        view.addSubview(button)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
            button.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            button.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12)
        ])
        self.torchButton = button
        updateTorchButtonAppearance()
    }

    private func toggleTorch() {
        setTorch(enabled: !isTorchOn)
    }

    private func setTorch(enabled: Bool) {
        guard let device = captureDevice, device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            if enabled && device.isTorchAvailable {
                try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
                isTorchOn = true
            } else {
                device.torchMode = .off
                isTorchOn = false
            }
            device.unlockForConfiguration()
        } catch {
            isTorchOn = false
        }
        updateTorchButtonAppearance()
    }

    private func updateTorchButtonAppearance() {
        guard let torchButton else { return }
        let symbolName = isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill"
        let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        torchButton.setImage(UIImage(systemName: symbolName, withConfiguration: config), for: .normal)
        torchButton.accessibilityLabel = isTorchOn ? "Turn off flashlight" : "Turn on flashlight"
    }

    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let code = readable.stringValue,
              !code.isEmpty else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self, !self.didEmitCode else { return }
            self.didEmitCode = true
            self.setTorch(enabled: false)
            self.runner.stop()
            self.onDetect(code)
        }
    }
}
#endif

/// Isolated pairing verification body (`P1.5`) confining the 1 Hz countdown tick strictly to
/// `PairingCountdownLabelLeaf` instead of re-rendering the entire `ScrollView` and `safeAreaBar`.
internal struct PairingVerificationBodyView: View {
    let coordinator: HarnessCoordinator
    let pending: PendingPairingVerification

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isExpired: Bool

    init(coordinator: HarnessCoordinator, pending: PendingPairingVerification) {
        self.coordinator = coordinator
        self.pending = pending
        _isExpired = State(initialValue: PairingSheetView.remainingSeconds(until: pending.expiresAt, at: Date()) <= 0)
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: ZDRSpacing.xl) {
                    if !dynamicTypeSize.isAccessibilitySize {
                        Spacer(minLength: ZDRSpacing.md)
                    }

                    VStack(spacing: ZDRSpacing.xs) {
                        Image(
                            systemName: PairingSheetView.verificationIconName(
                                for: pending,
                                discoveredPeers: coordinator.discoveredPeers,
                                pairedHarnesses: coordinator.pairedHarnesses
                            )
                        )
                        .font(.largeTitle.weight(.regular))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .accessibilityHidden(true)

                        Text(PairingSheetView.confirmationTitle(for: pending.displayName))
                            .font(ZDRTypography.sheetTitle)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("pairing.confirmationTitle")

                        StatusPillBadge(
                            systemImage: "lock.shield.fill",
                            label: pending.connectionLabel,
                            tone: .positive
                        )
                    }

                    VStack(spacing: ZDRSpacing.xs) {
                        VerificationCodeDisplay(
                            code: pending.verificationCode,
                            caption: "Check that the code on \(pending.displayName) matches this one."
                        )
                        .accessibilityIdentifier("pairing.verificationCode")

                        PairingCountdownLabelLeaf(
                            expiresAt: pending.expiresAt,
                            isExpired: isExpired
                        )
                    }

                    if isExpired {
                        ZDRSectionNotice(
                            systemImage: "clock.badge.exclamationmark",
                            message: "This pairing code expired. Start a fresh pairing code on your computer.",
                            tone: .warning
                        )
                        .accessibilityIdentifier("pairing.expiredNotice")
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
            .zdrSoftScrollEdge()
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(spacing: ZDRSpacing.xs) {
                if isExpired {
                    Button(action: handleScanNewCode) {
                        Text("Scan a new code")
                            .font(ZDRTypography.control)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .zdrPrimaryGlassButton()
                    .accessibilityIdentifier("pairing.scanNewCodeButton")
                } else {
                    Button(action: handleConfirmPairing) {
                        Text(PairingSheetView.confirmationButtonTitle(for: pending.displayName))
                            .font(ZDRTypography.control)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .zdrPrimaryGlassButton()
                    .accessibilityIdentifier("pairing.confirmButton")

                    Button(action: handleMismatchCancel) {
                        Text("Codes do not match")
                            .font(ZDRTypography.control)
                            .foregroundStyle(ZDRColor.dangerText)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .zdrSecondaryGlassButton()
                    .accessibilityIdentifier("pairing.mismatchButton")
                }
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.vertical, ZDRSpacing.sm)
        }
        .task(id: pending.expiresAt) {
            let remaining = PairingSheetView.remainingSeconds(until: pending.expiresAt, at: Date())
            if remaining <= 0 {
                isExpired = true
                return
            }
            isExpired = false
            try? await Task.sleep(for: .seconds(remaining))
            guard !Task.isCancelled else { return }
            if PairingSheetView.remainingSeconds(until: pending.expiresAt, at: Date()) <= 0 {
                isExpired = true
            }
        }
    }

    internal func handleScanNewCode() {
        Task { await coordinator.resetPendingPairingToScan() }
    }

    internal func handleConfirmPairing() {
        Task { await coordinator.confirmPendingPairing() }
    }

    internal func handleMismatchCancel() {
        Task { await coordinator.cancelPendingPairing() }
    }
}

private struct PairingCountdownLabelLeaf: View {
    let expiresAt: Date
    let isExpired: Bool

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0, paused: isExpired || scenePhase != .active || ZDRMotion.isAnimationsDisabledForTesting)) { context in
            let remaining = PairingSheetView.remainingSeconds(until: expiresAt, at: context.date)
            Text(PairingSheetView.formatRemaining(remaining))
                .font(ZDRTypography.micro.monospacedDigit())
                .foregroundStyle((remaining <= 30 || isExpired) ? ZDRColor.warning : ZDRColor.inkTertiary)
                .accessibilityIdentifier("pairing.countdownLabel")
        }
    }
}
