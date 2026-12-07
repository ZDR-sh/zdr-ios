import Photos
import SwiftUI
import UniformTypeIdentifiers
import ZDRDesignSystem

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
}

// MARK: - Full-Screen Obsidian Zoomable Image Lightbox

/// Full-screen obsidian image viewer supporting pinch-to-zoom, pan when zoomed,
/// double-tap 2x zoom, swipe-down dismissal, and floating Liquid Glass actions
/// (Save to Photos, Share, Copy, and Regenerate).
struct ImageLightboxView: View {
    let payload: LightboxImagePayload
    let onRegenerate: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @State private var settledScale: CGFloat = 1.0
    @State private var liveMagnification: CGFloat = 1.0
    @State private var settledOffset: CGSize = .zero
    @State private var liveDragOffset: CGSize = .zero
    @State private var chromeVisible = true

    @State private var saveState: PhotoSaveState = .idle
    @State private var copiedImage = false
    @State private var feedbackResetTask: Task<Void, Never>?
    @State private var successHapticTick = 0
    @State private var selectionHapticTick = 0

    private enum PhotoSaveState: Equatable {
        case idle
        case saving
        case saved
        case error(String)
    }

    private var effectiveScale: CGFloat {
        max(1.0, min(4.0, settledScale * liveMagnification))
    }

    private var effectiveOffset: CGSize {
        CGSize(
            width: settledOffset.width + liveDragOffset.width,
            height: settledOffset.height + liveDragOffset.height
        )
    }

    var body: some View {
        let uiImage = UIImage(data: payload.imageData)

        ZStack {
            ZDRColor.privacyObsidian
                .ignoresSafeArea()

            if let uiImage {
                GeometryReader { proxy in
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .scaleEffect(effectiveScale)
                        .offset(effectiveOffset)
                        .contentShape(Rectangle())
                        .gesture(zoomAndPanGestures(containerSize: proxy.size))
                        .onTapGesture(count: 2) {
                            toggleDoubleTapZoom()
                        }
                        .onTapGesture(count: 1) {
                            withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                                chromeVisible.toggle()
                            }
                        }
                }
                .ignoresSafeArea()
            }

            if chromeVisible {
                VStack(spacing: 0) {
                    topGlassBar
                    Spacer(minLength: 0)
                    if case let .error(message) = saveState {
                        ZDRSectionNotice(
                            systemImage: "exclamationmark.circle",
                            message: message,
                            tone: .warning,
                            actionTitle: "Dismiss",
                            onAction: { saveState = .idle }
                        )
                        .padding(.horizontal, ZDRSpacing.screenMargin)
                        .padding(.bottom, ZDRSpacing.sm)
                    }
                    bottomGlassToolbar(uiImage: uiImage)
                }
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .statusBarHidden(!chromeVisible)
        .sensoryFeedback(trigger: successHapticTick) {
            hapticsEnabled ? .success : nil
        }
        .sensoryFeedback(trigger: selectionHapticTick) {
            hapticsEnabled ? .selection : nil
        }
        .onDisappear {
            feedbackResetTask?.cancel()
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
                    selectionHapticTick += 1
                    dismiss()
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
                Button {
                    saveToPhotos()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: saveState == .saved ? "checkmark" : "square.and.arrow.down")
                            .font(.subheadline.weight(.medium))
                            .contentTransition(.symbolEffect(.replace))
                        Text(saveState == .saved ? "Saved" : "Save")
                            .font(ZDRTypography.micro.weight(.medium))
                    }
                    .foregroundStyle(saveState == .saved ? ZDRColor.positive : ZDRColor.inkPrimary)
                    .frame(minWidth: 56, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(saveState == .saving)
                .accessibilityIdentifier("lightbox.saveButton")
                .accessibilityLabel(Text(saveState == .saved ? "Saved to Photos" : "Save to Photos"))

                if let uiImage {
                    ShareLink(
                        item: ZDRTransferableImage(pngData: payload.imageData, caption: payload.prompt),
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
                    copyImageToPasteboard(uiImage: uiImage)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: copiedImage ? "checkmark" : "doc.on.doc")
                            .font(.subheadline.weight(.medium))
                            .contentTransition(.symbolEffect(.replace))
                        Text(copiedImage ? "Copied" : "Copy")
                            .font(ZDRTypography.micro.weight(.medium))
                    }
                    .foregroundStyle(copiedImage ? ZDRColor.positive : ZDRColor.inkPrimary)
                    .frame(minWidth: 56, minHeight: ZDRSpacing.minTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lightbox.copyButton")
                .accessibilityLabel(Text(copiedImage ? "Copied picture" : "Copy picture"))

                if payload.canRegenerate, let onRegenerate {
                    Button {
                        selectionHapticTick += 1
                        dismiss()
                        onRegenerate()
                    } label: {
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
            .onChanged { value in
                liveMagnification = value.magnification
            }
            .onEnded { value in
                let target = max(1.0, min(4.0, settledScale * value.magnification))
                withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                    settledScale = target
                    liveMagnification = 1.0
                    if target <= 1.01 {
                        settledOffset = .zero
                        liveDragOffset = .zero
                    } else {
                        settledOffset = clampedOffset(settledOffset, scale: target, size: containerSize)
                    }
                }
            }

        let drag = DragGesture(minimumDistance: 8)
            .onChanged { value in
                if settledScale > 1.02 {
                    liveDragOffset = value.translation
                } else if value.translation.height > 0 {
                    liveDragOffset = CGSize(width: 0, height: value.translation.height)
                }
            }
            .onEnded { value in
                if settledScale > 1.02 {
                    let combined = CGSize(
                        width: settledOffset.width + value.translation.width,
                        height: settledOffset.height + value.translation.height
                    )
                    withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                        settledOffset = clampedOffset(combined, scale: settledScale, size: containerSize)
                        liveDragOffset = .zero
                    }
                } else if value.translation.height > 110 || value.predictedEndTranslation.height > 200 {
                    dismiss()
                } else {
                    withAnimation(ZDRMotion.snappy(reduceMotion: reduceMotion)) {
                        liveDragOffset = .zero
                    }
                }
            }

        return magnify.simultaneously(with: drag)
    }

    private func toggleDoubleTapZoom() {
        selectionHapticTick += 1
        withAnimation(ZDRMotion.smooth(reduceMotion: reduceMotion)) {
            if settledScale > 1.2 {
                settledScale = 1.0
                settledOffset = .zero
            } else {
                settledScale = 2.0
                settledOffset = .zero
            }
            liveMagnification = 1.0
            liveDragOffset = .zero
        }
    }

    private func clampedOffset(_ offset: CGSize, scale: CGFloat, size: CGSize) -> CGSize {
        let maxX = max(0, (size.width * (scale - 1.0)) * 0.5)
        let maxY = max(0, (size.height * (scale - 1.0)) * 0.5)
        return CGSize(
            width: max(-maxX, min(maxX, offset.width)),
            height: max(-maxY, min(maxY, offset.height))
        )
    }

    private func saveToPhotos() {
        saveState = .saving
        Task {
            let result = await ZDRPhotoLibrarySaver.saveImageData(payload.imageData)
            switch result {
            case .saved:
                successHapticTick += 1
                saveState = .saved
                scheduleFeedbackReset()
            case .permissionDenied:
                saveState = .error("Allow photo library access in Settings to save pictures.")
            case .failed:
                saveState = .error("Could not save picture to Photos.")
            }
        }
    }

    private func copyImageToPasteboard(uiImage: UIImage?) {
        guard let pngBytes = uiImage?.pngData() ?? (payload.imageData.isEmpty ? nil : payload.imageData) else {
            return
        }
        let expiry = Date().addingTimeInterval(120)
        UIPasteboard.general.setItems(
            [[UTType.png.identifier: pngBytes]],
            options: [
                .localOnly: true,
                .expirationDate: expiry
            ]
        )
        selectionHapticTick += 1
        copiedImage = true
        scheduleFeedbackReset()
    }

    private func scheduleFeedbackReset() {
        feedbackResetTask?.cancel()
        feedbackResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            if saveState == .saved {
                saveState = .idle
            }
            copiedImage = false
        }
    }
}

// MARK: - Private Photo Library Saver Helper

enum ZDRPhotoSaveResult: Sendable, Equatable {
    case saved
    case permissionDenied
    case failed
}

enum ZDRPhotoLibrarySaver {
    static func saveImageData(_ data: Data) async -> ZDRPhotoSaveResult {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return .permissionDenied
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            }
            return .saved
        } catch {
            return .failed
        }
    }
}
