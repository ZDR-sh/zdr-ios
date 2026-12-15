import Observation
import Photos
import SwiftUI
import UniformTypeIdentifiers
import ZDRDesignSystem
import ZDRProtocol

// MARK: - Lightbox Payload

struct LightboxImagePayload: Identifiable, Equatable {
    let id: String
    let prompt: String
    let styleLabel: String
    let imageData: Data
    let messageID: String?
    let imageItemID: String?

    var canRegenerate: Bool {
        messageID != nil && imageItemID != nil
    }

    var isJPEG: Bool {
        ZDRTransferableImage.detectFormat(from: imageData) == .jpeg
    }

    static func forAttachedPhoto(_ photo: AttachedPhotoItem) -> LightboxImagePayload {
        LightboxImagePayload(
            id: photo.id,
            prompt: photo.filename,
            styleLabel: "Photo",
            imageData: photo.jpegData,
            messageID: nil,
            imageItemID: nil
        )
    }

    static func forGeneratedImage(
        _ item: GeneratedImageItem,
        messageID: String
    ) -> LightboxImagePayload? {
        guard let data = item.pngData else { return nil }
        return LightboxImagePayload(
            id: item.id,
            prompt: item.prompt,
            styleLabel: item.style.displayName,
            imageData: data,
            messageID: messageID,
            imageItemID: item.id
        )
    }
}

// MARK: - Deterministic Zoom / Pan Transform State

/// Pure, deterministic transform state for pinch-to-zoom, pan, double-tap zoom, and swipe-down dismiss.
struct LightboxTransformState: Equatable, Sendable {
    var settledScale: CGFloat = 1.0
    var liveMagnification: CGFloat = 1.0
    var settledOffset: CGSize = .zero
    var liveDragOffset: CGSize = .zero

    var effectiveScale: CGFloat {
        max(1.0, min(4.0, settledScale * liveMagnification))
    }

    var effectiveOffset: CGSize {
        CGSize(
            width: settledOffset.width + liveDragOffset.width,
            height: settledOffset.height + liveDragOffset.height
        )
    }

    mutating func handleMagnifyChanged(_ magnification: CGFloat) {
        guard magnification.isFinite, magnification > 0 else { return }
        liveMagnification = magnification
    }

    mutating func handleMagnifyEnded(_ magnification: CGFloat, containerSize: CGSize) {
        let safeMagnification = (magnification.isFinite && magnification > 0) ? magnification : 1.0
        let target = max(1.0, min(4.0, settledScale * safeMagnification))
        settledScale = target
        liveMagnification = 1.0
        if target <= 1.01 {
            settledOffset = .zero
            liveDragOffset = .zero
        } else {
            settledOffset = Self.clampedOffset(settledOffset, scale: target, size: containerSize)
        }
    }

    mutating func handleDragChanged(_ translation: CGSize, containerSize: CGSize? = nil) {
        if effectiveScale > 1.02 {
            if let containerSize, containerSize.width > 0, containerSize.height > 0 {
                let combined = CGSize(
                    width: settledOffset.width + translation.width,
                    height: settledOffset.height + translation.height
                )
                let clamped = Self.clampedOffset(combined, scale: effectiveScale, size: containerSize)
                liveDragOffset = CGSize(
                    width: clamped.width - settledOffset.width,
                    height: clamped.height - settledOffset.height
                )
            } else {
                liveDragOffset = translation
            }
        } else if translation.height > 0 {
            liveDragOffset = CGSize(width: 0, height: translation.height)
        } else {
            liveDragOffset = .zero
        }
    }

    /// Returns `true` when the gesture crossed the swipe-down dismiss threshold.
    /// Swipe-down dismiss is ONLY allowed when zoom is at 1.0x (`effectiveScale <= 1.02`).
    mutating func handleDragEnded(
        translation: CGSize,
        predictedEndTranslation: CGSize,
        containerSize: CGSize
    ) -> Bool {
        if effectiveScale > 1.02 {
            let combined = CGSize(
                width: settledOffset.width + translation.width,
                height: settledOffset.height + translation.height
            )
            settledOffset = Self.clampedOffset(combined, scale: effectiveScale, size: containerSize)
            liveDragOffset = .zero
            return false
        }
        if translation.height > 110 || predictedEndTranslation.height > 200 {
            return true
        }
        liveDragOffset = .zero
        return false
    }

    mutating func toggleDoubleTapZoom() {
        settledScale = Self.nextDoubleTapScale(from: settledScale)
        settledOffset = .zero
        liveMagnification = 1.0
        liveDragOffset = .zero
    }

    static func clampedOffset(_ offset: CGSize, scale: CGFloat, size: CGSize) -> CGSize {
        let maxX = max(0, (size.width * (scale - 1.0)) * 0.5)
        let maxY = max(0, (size.height * (scale - 1.0)) * 0.5)
        return CGSize(
            width: max(-maxX, min(maxX, offset.width)),
            height: max(-maxY, min(maxY, offset.height))
        )
    }

    static func nextDoubleTapScale(from currentScale: CGFloat) -> CGFloat {
        currentScale > 1.2 ? 1.0 : 2.0
    }
}

// MARK: - Observable Lightbox Controller

@MainActor
@Observable
final class LightboxViewModel {
    var transform: LightboxTransformState
    var chromeVisible: Bool
    var saveState: ImageLightboxView.PhotoSaveState
    var saveErrorRequiresSettings: Bool = false
    var copiedImage: Bool
    var successHapticTick = 0
    var selectionHapticTick = 0

    private let photoSaver: @Sendable (Data) async -> ZDRPhotoSaveResult
    private let feedbackResetDelay: Duration
    private var feedbackResetTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?

    init(
        photoSaver: @escaping @Sendable (Data) async -> ZDRPhotoSaveResult = { await ZDRPhotoLibrarySaver.saveImageData($0) },
        initialScale: CGFloat = 1.0,
        initialChromeVisible: Bool = true,
        initialSaveState: ImageLightboxView.PhotoSaveState = .idle,
        initialCopiedImage: Bool = false,
        feedbackResetDelay: Duration = .seconds(1.8)
    ) {
        self.photoSaver = photoSaver
        self.transform = LightboxTransformState(settledScale: initialScale)
        self.chromeVisible = initialChromeVisible
        self.saveState = initialSaveState
        if case let .error(message) = initialSaveState {
            self.saveErrorRequiresSettings = message.localizedCaseInsensitiveContains("Settings")
        }
        self.copiedImage = initialCopiedImage
        self.feedbackResetDelay = feedbackResetDelay
    }

    func toggleChrome() {
        chromeVisible.toggle()
    }

    func toggleDoubleTapZoom() {
        selectionHapticTick += 1
        transform.toggleDoubleTapZoom()
    }

    func dismissError() {
        saveState = .idle
        saveErrorRequiresSettings = false
    }

    func saveToPhotos(imageData: Data) async {
        guard saveState != .saving else { return }
        saveState = .saving
        saveErrorRequiresSettings = false
        let result = await photoSaver(imageData)
        guard !Task.isCancelled else {
            if saveState == .saving {
                saveState = .idle
            }
            return
        }
        let nextState = ImageLightboxView.saveStateAfterResult(result)
        if nextState == .saved {
            successHapticTick += 1
            saveState = .saved
            saveErrorRequiresSettings = false
            scheduleFeedbackReset()
        } else {
            saveState = nextState
            saveErrorRequiresSettings = (result == .permissionDenied)
        }
    }

    func startSaveToPhotos(imageData: Data) {
        guard saveState != .saving else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.saveToPhotos(imageData: imageData)
        }
    }

    func handleMagnifyChanged(_ magnification: CGFloat) {
        transform.handleMagnifyChanged(magnification)
    }

    func handleMagnifyEnded(_ magnification: CGFloat, containerSize: CGSize) {
        transform.handleMagnifyEnded(magnification, containerSize: containerSize)
    }

    func handleDragChanged(_ translation: CGSize, containerSize: CGSize? = nil) {
        transform.handleDragChanged(translation, containerSize: containerSize)
    }

    func handleDragEnded(
        translation: CGSize,
        predictedEndTranslation: CGSize,
        containerSize: CGSize
    ) -> Bool {
        transform.handleDragEnded(
            translation: translation,
            predictedEndTranslation: predictedEndTranslation,
            containerSize: containerSize
        )
    }

    func triggerClose(dismiss: () -> Void) {
        selectionHapticTick += 1
        dismiss()
    }

    func triggerRegenerate(dismiss: () -> Void, onRegenerate: () -> Void) {
        selectionHapticTick += 1
        dismiss()
        onRegenerate()
    }

    func copyImageToPasteboard(uiImage: UIImage?, fallbackData: Data) {
        guard ImageLightboxView.copyPNGToPasteboard(uiImage: uiImage, fallbackData: fallbackData) else {
            return
        }
        selectionHapticTick += 1
        copiedImage = true
        scheduleFeedbackReset()
    }

    func scheduleFeedbackReset() {
        feedbackResetTask?.cancel()
        let delay = feedbackResetDelay
        feedbackResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            if self.saveState == .saved {
                self.saveState = .idle
            }
            self.copiedImage = false
        }
    }

    func cancelFeedbackReset() {
        feedbackResetTask?.cancel()
        feedbackResetTask = nil
        saveTask?.cancel()
        saveTask = nil
    }
}

// MARK: - Full-Screen Obsidian Zoomable Image Lightbox

/// Full-screen obsidian image viewer supporting pinch-to-zoom, pan when zoomed,
/// double-tap 2x zoom, swipe-down dismissal, and floating Liquid Glass actions
/// (Save to Photos, Share, Copy, and Regenerate).
struct ImageLightboxView: View {
    let payload: LightboxImagePayload
    let isGenerating: Bool
    let onRegenerate: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var model: LightboxViewModel
    @State private var decodedImage: UIImage?
    @State private var isDecodingImage: Bool

    enum PhotoSaveState: Equatable {
        case idle
        case saving
        case saved
        case error(String)
    }

    init(
        payload: LightboxImagePayload,
        isGenerating: Bool = false,
        onRegenerate: (() -> Void)? = nil,
        photoSaver: @escaping @Sendable (Data) async -> ZDRPhotoSaveResult = { await ZDRPhotoLibrarySaver.saveImageData($0) },
        initialScale: CGFloat = 1.0,
        initialChromeVisible: Bool = true,
        initialSaveState: PhotoSaveState = .idle,
        initialCopiedImage: Bool = false
    ) {
        self.payload = payload
        self.isGenerating = isGenerating
        self.onRegenerate = onRegenerate
        let cached = ZDRDecodedImageCache.shared.cachedImage(
            forKey: payload.id,
            data: payload.imageData,
            bucket: .full
        )
        _decodedImage = State(initialValue: cached)
        _isDecodingImage = State(initialValue: cached == nil && !payload.imageData.isEmpty)
        _model = State(
            initialValue: LightboxViewModel(
                photoSaver: photoSaver,
                initialScale: initialScale,
                initialChromeVisible: initialChromeVisible,
                initialSaveState: initialSaveState,
                initialCopiedImage: initialCopiedImage
            )
        )
    }

    var body: some View {
        let uiImage = decodedImage

        ZStack {
            ZDRColor.privacyObsidian
                .ignoresSafeArea()

            if let uiImage {
                GeometryReader { proxy in
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .scaleEffect(model.transform.effectiveScale)
                        .offset(model.transform.effectiveOffset)
                        .contentShape(Rectangle())
                        .accessibilityLabel(Text(payload.prompt.isEmpty ? "Picture" : payload.prompt))
                        .accessibilityHint(Text("Double tap to zoom."))
                        .gesture(zoomAndPanGestures(containerSize: proxy.size))
                        .onTapGesture(count: 2) {
                            withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
                                model.toggleDoubleTapZoom()
                            }
                        }
                        .onTapGesture(count: 1) {
                            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                                model.toggleChrome()
                            }
                        }
                }
                .ignoresSafeArea()
            } else if isDecodingImage {
                ProgressView()
                    .controlSize(.regular)
                    .tint(ZDRColor.inkSecondary)
                    .accessibilityLabel(Text("Loading picture"))
            } else {
                VStack(spacing: ZDRSpacing.xs) {
                    Image(systemName: "photo")
                        .font(.title2.weight(.light))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .accessibilityHidden(true)
                    Text("Unable to display picture.")
                        .font(ZDRTypography.metadata)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
                .padding(.horizontal, ZDRSpacing.xl)
            }

            if model.chromeVisible {
                VStack(spacing: 0) {
                    topGlassBar
                    Spacer(minLength: 0)
                    if case let .error(message) = model.saveState {
                        if model.saveErrorRequiresSettings {
                            ZDRSectionNotice(
                                systemImage: "exclamationmark.circle",
                                message: message,
                                tone: .warning,
                                actionTitle: "Open Settings",
                                onAction: handleOpenAppSettings,
                                secondaryActionTitle: "Dismiss",
                                onSecondaryAction: model.dismissError
                            )
                            .padding(.horizontal, ZDRSpacing.screenMargin)
                            .padding(.bottom, ZDRSpacing.sm)
                            .accessibilityIdentifier("lightbox.saveErrorNotice")
                        } else {
                            ZDRSectionNotice(
                                systemImage: "exclamationmark.circle",
                                message: message,
                                tone: .warning,
                                actionTitle: "Dismiss",
                                onAction: model.dismissError
                            )
                            .padding(.horizontal, ZDRSpacing.screenMargin)
                            .padding(.bottom, ZDRSpacing.sm)
                            .accessibilityIdentifier("lightbox.saveErrorNotice")
                        }
                    }
                    bottomGlassToolbar(uiImage: uiImage)
                }
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(!model.chromeVisible)
        .zdrSensoryFeedback(.success, trigger: model.successHapticTick, enabled: hapticsEnabled)
        .zdrSensoryFeedback(.selection, trigger: model.selectionHapticTick, enabled: hapticsEnabled)
        .task(id: payload.id) {
            if let cached = ZDRDecodedImageCache.shared.cachedImage(
                forKey: payload.id,
                data: payload.imageData,
                bucket: .full
            ) {
                decodedImage = cached
                isDecodingImage = false
                return
            }
            guard !payload.imageData.isEmpty else {
                decodedImage = nil
                isDecodingImage = false
                return
            }
            isDecodingImage = true
            let loaded = await ZDRDecodedImageCache.shared.loadImageAsync(
                forKey: payload.id,
                data: payload.imageData,
                bucket: .full
            )
            guard !Task.isCancelled else { return }
            decodedImage = loaded
            isDecodingImage = false
        }
        .onDisappear {
            model.cancelFeedbackReset()
        }
    }

    internal func handleOpenAppSettings() { handleOpenAppSettings(urlOpener: nil) }
    internal func handleOpenAppSettings(urlOpener: ((URL) -> Void)?) {
        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
            ZDRURLOpening.open(settingsURL, using: openURL, override: urlOpener)
        }
    }

    internal func handleSaveToPhotos() {
        model.startSaveToPhotos(imageData: payload.imageData)
    }

    internal func handleRegenerate() {
        guard let onRegenerate else { return }
        model.triggerRegenerate(dismiss: { dismiss() }, onRegenerate: onRegenerate)
    }

    internal func handleMagnifyEnded(_ magnification: CGFloat, containerSize: CGSize) {
        withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            model.handleMagnifyEnded(magnification, containerSize: containerSize)
        }
    }

    private var topGlassBar: some View {
        GlassEffectContainer(spacing: ZDRSpacing.sm) {
            HStack(spacing: ZDRSpacing.xs) {
                if !payload.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(spacing: 6) {
                        if !payload.styleLabel.isEmpty {
                            Text(payload.styleLabel)
                                .font(ZDRTypography.micro.weight(.semibold))
                                .foregroundStyle(ZDRColor.inkSecondary)
                            Text("·")
                                .font(ZDRTypography.micro)
                                .foregroundStyle(ZDRColor.inkTertiary)
                                .accessibilityHidden(true)
                        }
                        Text(payload.prompt)
                            .font(ZDRTypography.metadata)
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: ZDRSpacing.minTouchTarget)
                    .zdrGlassChrome(in: Capsule(), interactive: false)
                }

                Spacer(minLength: ZDRSpacing.xs)

                Button {
                    model.triggerClose { dismiss() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .frame(width: ZDRSpacing.minTouchTarget, height: ZDRSpacing.minTouchTarget)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .zdrGlassChrome(in: Circle(), interactive: true)
                .accessibilityIdentifier("lightbox.closeButton")
                .accessibilityLabel(Text("Close"))
            }
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.top, ZDRSpacing.sm)
        }
    }

    private func bottomGlassToolbar(uiImage: UIImage?) -> some View {
        GlassEffectContainer(spacing: ZDRSpacing.sm) {
            HStack(spacing: ZDRSpacing.sm) {
                Button(action: handleSaveToPhotos) {
                    VStack(spacing: 3) {
                        Image(systemName: model.saveState == .saved ? "checkmark" : "square.and.arrow.down")
                            .font(.subheadline.weight(.medium))
                            .contentTransition(.symbolEffect(.replace))
                        Text(model.saveState == .saved ? "Saved" : (model.saveState == .saving ? "Saving" : "Save"))
                            .font(ZDRTypography.micro.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(model.saveState == .saved ? ZDRColor.positive : ZDRColor.inkPrimary)
                    .frame(minWidth: 56, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(uiImage == nil || model.saveState == .saving)
                .opacity(uiImage == nil ? 0.4 : 1.0)
                .accessibilityIdentifier("lightbox.saveButton")
                .accessibilityLabel(Text(model.saveState == .saved ? "Saved to Photos" : "Save to Photos"))

                if let uiImage {
                    ShareLink(
                        item: ZDRTransferableImage(
                            pngData: payload.imageData,
                            caption: payload.prompt,
                            format: payload.isJPEG ? .jpeg : .png
                        ),
                        preview: SharePreview(
                            payload.prompt.isEmpty ? "Picture" : payload.prompt,
                            image: Image(uiImage: uiImage)
                        )
                    ) {
                        VStack(spacing: 3) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.subheadline.weight(.medium))
                            Text("Share")
                                .font(ZDRTypography.micro.weight(.medium))
                        }
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .frame(minWidth: 56, minHeight: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("lightbox.shareButton")
                    .accessibilityLabel(Text("Share picture"))
                }

                Button {
                    model.copyImageToPasteboard(uiImage: uiImage, fallbackData: payload.imageData)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: model.copiedImage ? "checkmark" : "doc.on.doc")
                            .font(.subheadline.weight(.medium))
                            .contentTransition(.symbolEffect(.replace))
                        Text(model.copiedImage ? "Copied" : "Copy")
                            .font(ZDRTypography.micro.weight(.medium))
                    }
                    .foregroundStyle(model.copiedImage ? ZDRColor.positive : ZDRColor.inkPrimary)
                    .frame(minWidth: 56, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(uiImage == nil)
                .opacity(uiImage == nil ? 0.4 : 1.0)
                .accessibilityIdentifier("lightbox.copyButton")
                .accessibilityLabel(Text(model.copiedImage ? "Copied picture" : "Copy picture"))

                if payload.canRegenerate, onRegenerate != nil {
                    Button(action: handleRegenerate) {
                        VStack(spacing: 3) {
                            Image(systemName: "arrow.clockwise")
                                .font(.subheadline.weight(.medium))
                            Text("Regenerate")
                                .font(ZDRTypography.micro.weight(.medium))
                        }
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .frame(minWidth: 68, minHeight: ZDRSpacing.minTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isGenerating)
                    .opacity(isGenerating ? 0.45 : 1.0)
                    .accessibilityIdentifier("lightbox.regenerateButton")
                    .accessibilityLabel(Text("Regenerate picture"))
                }
            }
            .padding(.horizontal, ZDRSpacing.md)
            .padding(.vertical, ZDRSpacing.xs)
            .zdrGlassChrome(in: Capsule(), interactive: true)
            .padding(.horizontal, ZDRSpacing.screenMargin)
            .padding(.bottom, ZDRSpacing.md)
        }
    }

    private func zoomAndPanGestures(containerSize: CGSize) -> some Gesture {
        let magnify = MagnifyGesture()
            .onChanged { model.handleMagnifyChanged($0.magnification) }
            .onEnded { value in
                handleMagnifyEnded(value.magnification, containerSize: containerSize)
            }

        let drag = DragGesture(minimumDistance: 8)
            .onChanged { model.handleDragChanged($0.translation, containerSize: containerSize) }
            .onEnded { value in
                handleDragGestureEnded(
                    translation: value.translation,
                    predictedEndTranslation: value.predictedEndTranslation,
                    containerSize: containerSize
                )
            }

        return magnify.simultaneously(with: drag)
    }

    internal func handleDragGestureEnded(
        translation: CGSize,
        predictedEndTranslation: CGSize,
        containerSize: CGSize
    ) {
        let shouldDismiss = withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
            model.handleDragEnded(
                translation: translation,
                predictedEndTranslation: predictedEndTranslation,
                containerSize: containerSize
            )
        }
        if shouldDismiss { dismiss() }
    }

    static func clampedOffset(_ offset: CGSize, scale: CGFloat, size: CGSize) -> CGSize {
        LightboxTransformState.clampedOffset(offset, scale: scale, size: size)
    }

    static func nextDoubleTapScale(from currentScale: CGFloat) -> CGFloat {
        LightboxTransformState.nextDoubleTapScale(from: currentScale)
    }

    static func saveStateAfterResult(_ result: ZDRPhotoSaveResult) -> PhotoSaveState {
        switch result {
        case .saved:
            return .saved
        case .permissionDenied:
            return .error("Allow photo library access in Settings to save pictures.")
        case .failed:
            return .error("Could not save picture to Photos.")
        }
    }

    private nonisolated static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    nonisolated static func isPNGData(_ data: Data) -> Bool {
        data.count >= 8 && data.starts(with: pngSignature)
    }

    @discardableResult
    static func copyPNGToPasteboard(uiImage: UIImage?, fallbackData: Data) -> Bool {
        let pngBytes: Data?
        if isPNGData(fallbackData) {
            pngBytes = fallbackData
        } else {
            pngBytes = uiImage?.pngData() ?? (fallbackData.isEmpty ? nil : fallbackData)
        }
        guard let pngBytes else {
            return false
        }
        let expiry = Date().addingTimeInterval(120)
        UIPasteboard.general.setItems(
            [[UTType.png.identifier: pngBytes]],
            options: [
                .localOnly: true,
                .expirationDate: expiry
            ]
        )
        return true
    }
}

// MARK: - Private Photo Library Saver Helper

enum ZDRPhotoSaveResult: Sendable, Equatable {
    case saved
    case permissionDenied
    case failed
}

enum ZDRPhotoLibrarySaver {
    static func saveImageData(
        _ data: Data,
        requestAuthorization: @Sendable () async -> PHAuthorizationStatus = { await PHPhotoLibrary.requestAuthorization(for: .addOnly) },
        performWrite: @Sendable (Data) async throws -> Void = { payload in
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: payload, options: nil)
            }
        }
    ) async -> ZDRPhotoSaveResult {
        let status = await requestAuthorization()
        guard status == .authorized || status == .limited else {
            return .permissionDenied
        }
        do {
            try await performWrite(data)
            return .saved
        } catch {
            return .failed
        }
    }
}
