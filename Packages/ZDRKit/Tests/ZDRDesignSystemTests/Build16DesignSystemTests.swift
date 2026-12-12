import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

#if canImport(UIKit)
@MainActor
private final class Build16WindowHarness {
    private let window: UIWindow
    private let size: CGSize

    init(size: CGSize = CGSize(width: 393, height: 852)) {
        self.size = size
        let bounds = CGRect(origin: .zero, size: size)
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let win = UIWindow(windowScene: scene)
            win.frame = bounds
            win.makeKeyAndVisible()
            self.window = win
        } else {
            let windowClass: UIView.Type = UIWindow.self
            guard let win = windowClass.init(frame: bounds) as? UIWindow else {
                fatalError("Unable to create UIWindow for Build 16 SwiftUI rendering")
            }
            win.makeKeyAndVisible()
            self.window = win
        }
    }

    func mount<V: View>(
        _ view: V,
        colorScheme: ColorScheme = .dark,
        contrast: ColorSchemeContrast = .standard,
        dynamicTypeSize: DynamicTypeSize = .large,
        spinSeconds: TimeInterval = 0.03
    ) -> UIHostingController<AnyView> {
        let wrapped = AnyView(
            view
                .environment(\.colorScheme, colorScheme)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.zdrHapticsEnabled, false)
        )
        let controller = UIHostingController(rootView: wrapped)
        controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        if contrast == .increased {
            controller.traitOverrides.accessibilityContrast = .high
        }
        window.rootViewController = controller
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: spinSeconds))
        return controller
    }

    func unmount() {
        window.isHidden = true
        window.rootViewController = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }
}

@MainActor
private func makeBuild16PNGData() -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48), format: format)
    let image = renderer.image { ctx in
        UIColor(red: 0.08, green: 0.09, blue: 0.12, alpha: 1.0).setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
    }
    return image.pngData() ?? Data()
}

@MainActor
private func makeBuild16JPEGData() -> Data {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 48), format: format)
    let image = renderer.image { ctx in
        UIColor(red: 0.15, green: 0.14, blue: 0.13, alpha: 1.0).setFill()
        ctx.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
    }
    return image.jpegData(compressionQuality: 0.85) ?? Data()
}

@Observable
@MainActor
private final class Build16DynamicHostModel {
    var isListening: Bool = true
    var isPaused: Bool = false
    var elapsedSeconds: Int = 0
    var audioLevel: Double = 0.65
    var canSend: Bool = false
    var findQuery: String = "swift"
    var saveFeedback = ZDRTransientFeedbackState()
    var copyFeedback = ZDRTransientFeedbackState()
    var saveController = ZDRImageSaveController()
    var scenePhase: ScenePhase = .active
    var hapticsEnabled: Bool = true
}

private struct Build16FindBarHost: View {
    @Binding var query: String
    let counter: String?
    let hasMatches: Bool
    @FocusState var focused: Bool

    var body: some View {
        ZDRConversationFindBar(
            query: $query,
            matchCounterLabel: counter,
            hasMatches: hasMatches,
            isFocused: $focused,
            onPrevious: {},
            onNext: {},
            onClose: {}
        )
    }
}

private struct Build16DynamicHostView: View {
    @Bindable var model: Build16DynamicHostModel
    let pngData: Data

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ZDRVoiceWaveformView(
                    audioLevel: model.audioLevel,
                    isListening: model.isListening,
                    isPaused: model.isPaused,
                    elapsedSeconds: model.elapsedSeconds,
                    languageBadge: "IT",
                    languageOptions: [
                        (id: "auto", title: "Auto", isSelected: false),
                        (id: "it-IT", title: "Italiano", isSelected: true),
                        (id: "en-US", title: "English", isSelected: false)
                    ],
                    onSelectLanguage: { _ in },
                    canSend: model.canSend,
                    onTogglePause: {},
                    onDiscard: {},
                    onSend: {},
                    onStop: {}
                )

                ZDRGeneratedImageCard(
                    imageID: "b16-dyn-img",
                    prompt: "Calm monochrome desk lamp",
                    styleLabel: "Editorial",
                    pngData: pngData,
                    isGenerating: false,
                    createdAt: Date().addingTimeInterval(-30),
                    saveFeedback: model.saveFeedback,
                    copyFeedback: model.copyFeedback,
                    saveController: model.saveController,
                    onTapImage: {},
                    onSaveAsync: { true },
                    onCopy: {},
                    onRegenerate: {}
                )

                Build16FindBarHost(
                    query: $model.findQuery,
                    counter: model.findQuery.isEmpty ? nil : "1 of 2",
                    hasMatches: !model.findQuery.isEmpty
                )
            }
            .padding()
        }
        .environment(\.scenePhase, model.scenePhase)
        .environment(\.zdrHapticsEnabled, model.hapticsEnabled)
    }
}
#endif

@Suite("Build 16 DesignSystem Upgrades", .serialized)
struct Build16DesignSystemTests {
    // MARK: - 1. Voice Dictation Math & Status Formatting

    @Test func voiceWaveformMathFormatsElapsedAndAccessibilityStatus() {
        #expect(ZDRVoiceWaveformMath.formattedElapsedTime(-5) == "0:00")
        #expect(ZDRVoiceWaveformMath.formattedElapsedTime(0) == "0:00")
        #expect(ZDRVoiceWaveformMath.formattedElapsedTime(7) == "0:07")
        #expect(ZDRVoiceWaveformMath.formattedElapsedTime(12) == "0:12")
        #expect(ZDRVoiceWaveformMath.formattedElapsedTime(60) == "1:00")
        #expect(ZDRVoiceWaveformMath.formattedElapsedTime(125) == "2:05")

        #expect(ZDRVoiceWaveformMath.statusText(isListening: true, isPaused: false, elapsedSeconds: 0) == "Listening")
        #expect(ZDRVoiceWaveformMath.statusText(isListening: true, isPaused: true, elapsedSeconds: 0) == "Paused")
        #expect(ZDRVoiceWaveformMath.statusText(isListening: false, isPaused: false, elapsedSeconds: 0) == "Paused")
        #expect(ZDRVoiceWaveformMath.statusText(isListening: true, isPaused: false, elapsedSeconds: 12) == "0:12")
        #expect(ZDRVoiceWaveformMath.statusText(isListening: true, isPaused: true, elapsedSeconds: 12) == "0:12")

        #expect(
            ZDRVoiceWaveformMath.accessibilityStatusLabel(isListening: true, isPaused: false, elapsedSeconds: 0)
                == "On-device voice dictation active"
        )
        #expect(
            ZDRVoiceWaveformMath.accessibilityStatusLabel(isListening: true, isPaused: true, elapsedSeconds: 0)
                == "Voice dictation paused"
        )
        #expect(
            ZDRVoiceWaveformMath.accessibilityStatusLabel(isListening: true, isPaused: false, elapsedSeconds: 12)
                == "On-device voice dictation active, 0:12"
        )
        #expect(
            ZDRVoiceWaveformMath.accessibilityStatusLabel(isListening: true, isPaused: true, elapsedSeconds: 65)
                == "Voice dictation paused, 1:05"
        )
    }

    // MARK: - 2. AX-Safe ZDRSectionNotice Stacking Logic

    @Test func sectionNoticeStacksActionsForAXAndLargeDualActions() {
        // No actions never stack
        #expect(!ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .large, hasPrimaryAction: false, hasSecondaryAction: false))
        #expect(!ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .accessibility3, hasPrimaryAction: false, hasSecondaryAction: false))

        // Single action stays inline below AX, stacks at AX
        #expect(!ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .large, hasPrimaryAction: true, hasSecondaryAction: false))
        #expect(!ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .xxxLarge, hasPrimaryAction: true, hasSecondaryAction: false))
        #expect(ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .accessibility1, hasPrimaryAction: true, hasSecondaryAction: false))
        #expect(ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .accessibility2, hasPrimaryAction: false, hasSecondaryAction: true))

        // Dual actions stay inline at standard .large, stack at .xLarge+ and AX
        #expect(!ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .medium, hasPrimaryAction: true, hasSecondaryAction: true))
        #expect(!ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .large, hasPrimaryAction: true, hasSecondaryAction: true))
        #expect(ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .xLarge, hasPrimaryAction: true, hasSecondaryAction: true))
        #expect(ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .xxLarge, hasPrimaryAction: true, hasSecondaryAction: true))
        #expect(ZDRSectionNotice.shouldStackActions(dynamicTypeSize: .accessibility2, hasPrimaryAction: true, hasSecondaryAction: true))
    }

    // MARK: - 3. Format-Aware ZDRTransferableImage (PNG & JPEG)

    @Test func transferableImageExportsAccuratePNGAndJPEGRepresentations() async throws {
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])

        #expect(ZDRTransferableImage.detectFormat(from: pngBytes) == .png)
        #expect(ZDRTransferableImage.detectFormat(from: jpegBytes) == .jpeg)
        #expect(ZDRTransferableImage.detectFormat(from: Data()) == .png)
        #expect(ZDRTransferableImage.detectFormat(from: Data([0xFF, 0xD8])) == .png)
        #expect(ZDRTransferableImage.detectFormat(from: Data([0x01, 0x02, 0x03])) == .png)

        // Default init preserves PNG format for 100% backwards compatibility
        let pngItem = ZDRTransferableImage(pngData: pngBytes, caption: "Editorial PNG")
        #expect(pngItem.format == .png)
        #expect(pngItem.contentType == .png)
        #expect(pngItem.exportedContentTypes() == [.png])
        let pngProvider = NSItemProvider()
        pngProvider.register(pngItem)
        #expect(pngProvider.registeredContentTypes == [.png])
        let exportedPNG = try await pngItem.exported(as: .png)
        #expect(exportedPNG == pngBytes)

        var pngExportedAsJPEG = false
        do {
            _ = try await pngItem.exported(as: .jpeg)
            pngExportedAsJPEG = true
        } catch {
            pngExportedAsJPEG = false
        }
        #expect(!pngExportedAsJPEG)

        // Explicit JPEG format exports strictly as UTType.jpeg and never mislabels as .png
        let jpegItem = ZDRTransferableImage(pngData: jpegBytes, caption: "Editorial JPEG", format: .jpeg)
        #expect(jpegItem.format == .jpeg)
        #expect(jpegItem.contentType == .jpeg)
        #expect(jpegItem.exportedContentTypes() == [.jpeg])
        let jpegProvider = NSItemProvider()
        jpegProvider.register(jpegItem)
        #expect(jpegProvider.registeredContentTypes == [.jpeg])
        let exportedJPEG = try await jpegItem.exported(as: .jpeg)
        #expect(exportedJPEG == jpegBytes)

        var jpegExportedAsPNG = false
        do {
            _ = try await jpegItem.exported(as: .png)
            jpegExportedAsPNG = true
        } catch {
            jpegExportedAsPNG = false
        }
        #expect(!jpegExportedAsPNG)
    }

    // MARK: - 4. Honest Async Image Save Controller

    @Test @MainActor func imageSaveControllerShowsSavedFeedbackOnlyAfterConfirmedSuccess() async {
        let controller = ZDRImageSaveController()
        let feedback = ZDRTransientFeedbackState()

        // 1. Confirmed async success activates feedback only after await resolves
        var asyncCalls = 0
        var successContinuation: CheckedContinuation<Bool, Never>?
        controller.performSave(
            onSaveAsync: {
                asyncCalls += 1
                return await withCheckedContinuation { continuation in
                    successContinuation = continuation
                }
            },
            onSave: nil,
            feedback: feedback,
            feedbackDuration: 0.2
        )
        while successContinuation == nil {
            await Task.yield()
        }
        #expect(controller.isSaving)
        #expect(!feedback.isActive)

        // Re-entrant tap while saving is ignored
        controller.performSave(
            onSaveAsync: {
                asyncCalls += 1
                return true
            },
            onSave: nil,
            feedback: feedback
        )
        #expect(asyncCalls == 1)

        let successTask = controller.saveTask
        successContinuation?.resume(returning: true)
        await successTask?.value
        #expect(!controller.isSaving)
        #expect(asyncCalls == 1)
        #expect(feedback.isActive)
        feedback.cancel()

        // 2. Denied/failed async save NEVER activates green Saved checkmark
        let failFeedback = ZDRTransientFeedbackState()
        var failContinuation: CheckedContinuation<Bool, Never>?
        controller.performSave(
            onSaveAsync: {
                await withCheckedContinuation { continuation in
                    failContinuation = continuation
                }
            },
            onSave: nil,
            feedback: failFeedback,
            feedbackDuration: 0.5
        )
        while failContinuation == nil {
            await Task.yield()
        }
        #expect(controller.isSaving)
        let failTask = controller.saveTask
        failContinuation?.resume(returning: false)
        await failTask?.value
        #expect(!controller.isSaving)
        #expect(!failFeedback.isActive)

        // 3. Cancellation on disappear resets isSaving without activating feedback
        let cancelFeedback = ZDRTransientFeedbackState()
        controller.performSave(
            onSaveAsync: {
                try? await Task.sleep(for: .seconds(5))
                return true
            },
            onSave: nil,
            feedback: cancelFeedback
        )
        #expect(controller.isSaving)
        let cancelledTask = controller.saveTask
        controller.cancel()
        await cancelledTask?.value
        #expect(!controller.isSaving)
        #expect(!cancelFeedback.isActive)

        // 4. Legacy synchronous onSave fallback remains 100% backwards-compatible
        let syncFeedback = ZDRTransientFeedbackState()
        var syncInvoked = 0
        controller.performSave(
            onSaveAsync: nil,
            onSave: { syncInvoked += 1 },
            feedback: syncFeedback,
            feedbackDuration: 0.2
        )
        #expect(syncInvoked == 1)
        #expect(syncFeedback.isActive)
        syncFeedback.cancel()
    }

    // MARK: - 5. Live UIWindow Rendering Across Dark, Light, High Contrast, xxLarge & AX2

    #if canImport(UIKit)
    @Test @MainActor func renderAllBuild16UpgradesAcrossThemesContrastAndAX2() {
        let harness = Build16WindowHarness()
        defer { harness.unmount() }

        let pngData = makeBuild16PNGData()
        let jpegData = makeBuild16JPEGData()
        let corruptData = Data([0x00, 0x01, 0x02, 0x03])

        let languages: [(id: String, title: String, isSelected: Bool)] = [
            (id: "auto", title: "Auto", isSelected: false),
            (id: "it-IT", title: "Italiano", isSelected: true),
            (id: "en-US", title: "English", isSelected: false)
        ]

        let savingController = ZDRImageSaveController(isSaving: true)
        let savedFeedback = ZDRTransientFeedbackState()
        savedFeedback.trigger(duration: 5.0)
        let copiedFeedback = ZDRTransientFeedbackState()
        copiedFeedback.trigger(duration: 5.0)
        defer {
            savedFeedback.cancel()
            copiedFeedback.cancel()
        }

        let showcase = ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // 1. ZDRVoiceWaveformView variants
                // Legacy single-button mode
                ZDRVoiceWaveformView(
                    audioLevel: 0.55,
                    isListening: true,
                    onStop: {}
                )

                // Upgraded active multilingual bar with timer, menu, discard, pause, keep, and send
                ZDRVoiceWaveformView(
                    audioLevel: 0.72,
                    isListening: true,
                    barCount: 18,
                    isPaused: false,
                    elapsedSeconds: 12,
                    languageBadge: "IT",
                    languageOptions: languages,
                    onSelectLanguage: { _ in },
                    canSend: true,
                    onTogglePause: {},
                    onDiscard: {},
                    onSend: {},
                    onStop: {}
                )

                // Active multilingual bar before speech is ready to send (canSend == false)
                ZDRVoiceWaveformView(
                    audioLevel: 0.25,
                    isListening: true,
                    isPaused: false,
                    elapsedSeconds: 0,
                    languageBadge: "Auto",
                    languageOptions: languages,
                    onSelectLanguage: { _ in },
                    canSend: false,
                    onTogglePause: {},
                    onDiscard: {},
                    onSend: {},
                    onStop: {}
                )

                // Paused bar with amber dot, resume mic icon, and elapsed timer
                ZDRVoiceWaveformView(
                    audioLevel: 0.0,
                    isListening: true,
                    isPaused: true,
                    elapsedSeconds: 47,
                    languageBadge: "EN",
                    languageOptions: languages,
                    onSelectLanguage: { _ in },
                    canSend: true,
                    onTogglePause: {},
                    onDiscard: {},
                    onSend: {},
                    onStop: {}
                )

                // Empty language badge / empty options hides menu pill cleanly; narrow frame caps bars
                ZDRVoiceWaveformView(
                    audioLevel: 0.4,
                    isListening: true,
                    isPaused: false,
                    elapsedSeconds: 0,
                    languageBadge: "   ",
                    languageOptions: languages,
                    onStop: {}
                )
                .frame(width: 220)

                // 2. ZDRSectionNotice variants
                ZDRSectionNotice(
                    systemImage: "exclamationmark.triangle",
                    message: "Photos library permission is required to save generated images.",
                    tone: .warning,
                    actionTitle: "Open Settings",
                    onAction: {},
                    secondaryActionTitle: "Not now",
                    onSecondaryAction: {}
                )
                ZDRSectionNotice(
                    systemImage: "wifi.slash",
                    message: "Offline. Reconnect to resume cloud sandbox.",
                    tone: .danger,
                    actionTitle: "Retry",
                    onAction: {}
                )
                ZDRSectionNotice(
                    systemImage: "info.circle",
                    message: "Local session active on this iPhone.",
                    tone: .neutral
                )

                // 3. ZDRGeneratedImageCard variants
                // Completed PNG with async save, copy, share, regenerate
                ZDRGeneratedImageCard(
                    imageID: "b16-png-1",
                    prompt: "Minimal obsidian studio architecture",
                    styleLabel: "Editorial",
                    pngData: pngData,
                    isGenerating: false,
                    createdAt: Date().addingTimeInterval(-30),
                    onTapImage: {},
                    onSaveAsync: { true },
                    onCopy: {},
                    onRegenerate: {}
                )

                // Completed JPEG with active Saved + Copied states
                ZDRGeneratedImageCard(
                    imageID: "b16-jpg-1",
                    prompt: "Warm stone courtyard in morning light",
                    styleLabel: "Illustration",
                    pngData: jpegData,
                    isGenerating: false,
                    createdAt: Date().addingTimeInterval(-30),
                    saveFeedback: savedFeedback,
                    copyFeedback: copiedFeedback,
                    onTapImage: {},
                    onSaveAsync: { true },
                    onCopy: {},
                    onRegenerate: {}
                )

                // Completed card currently in-flight saving (ProgressView + "Saving")
                ZDRGeneratedImageCard(
                    imageID: "b16-saving-1",
                    prompt: "Saving state verification",
                    styleLabel: "Sketch",
                    pngData: pngData,
                    isGenerating: false,
                    createdAt: Date().addingTimeInterval(-30),
                    saveFeedback: ZDRTransientFeedbackState(),
                    copyFeedback: ZDRTransientFeedbackState(),
                    saveController: savingController,
                    onSaveAsync: { true },
                    onCopy: {},
                    onRegenerate: {}
                )

                // Undecodable corrupt image data with no errorMessage + Regenerate button
                ZDRGeneratedImageCard(
                    imageID: "b16-corrupt-regen",
                    prompt: "Corrupt image payload",
                    styleLabel: "Sketch",
                    pngData: corruptData,
                    isGenerating: false,
                    errorMessage: nil,
                    onRegenerate: {}
                )

                // Undecodable corrupt image data with no errorMessage and no Regenerate button
                ZDRGeneratedImageCard(
                    imageID: "b16-corrupt-plain",
                    prompt: "Corrupt image read-only",
                    styleLabel: "Sketch",
                    pngData: corruptData,
                    isGenerating: false,
                    errorMessage: nil,
                    onRegenerate: nil
                )

                // 4. ZDRConversationFindBar with non-empty query (clear button visible) & empty query
                Build16FindBarHost(query: .constant("actor"), counter: "2 of 5", hasMatches: true)
                Build16FindBarHost(query: .constant(""), counter: nil, hasMatches: false)
            }
            .padding()
        }

        let matrix: [(ColorScheme, ColorSchemeContrast, DynamicTypeSize)] = [
            (.dark, .standard, .large),
            (.light, .standard, .large),
            (.dark, .standard, .xxLarge),
            (.dark, .increased, .accessibility2),
            (.light, .increased, .accessibility2)
        ]

        for (scheme, contrast, dt) in matrix {
            let vc = harness.mount(
                showcase,
                colorScheme: scheme,
                contrast: contrast,
                dynamicTypeSize: dt,
                spinSeconds: 0.03
            )
            #expect(vc.view.bounds.width > 0)
            #expect(vc.view.bounds.height > 0)
        }

        // Dynamic state transitions for voice pause/resume, scenePhase backgrounding, find clear, and async save
        let model = Build16DynamicHostModel()
        _ = harness.mount(
            Build16DynamicHostView(model: model, pngData: pngData),
            colorScheme: .dark,
            dynamicTypeSize: .large,
            spinSeconds: 0.04
        )
        model.elapsedSeconds = 12
        model.canSend = true
        model.isPaused = true
        model.findQuery = ""
        model.saveFeedback.trigger(duration: 0.2)
        model.copyFeedback.trigger(duration: 0.2)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))

        model.isPaused = false
        model.scenePhase = .background
        model.findQuery = "waveform"
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))

        model.saveFeedback.cancel()
        model.copyFeedback.cancel()
        model.saveController.cancel()
    }
    #endif

    // MARK: - 6. Build 16 Static Anti-Slop & Liquid Glass Compliance Guard

    @Test func build16ModifiedFilesObeyStrictAntiSlopAndLayerRules() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let dsRoot = packageRoot.appendingPathComponent("Sources/ZDRDesignSystem")

        let modifiedFiles = [
            "ZDRComponents.swift",
            "ZDRImageCreationView.swift",
            "ZDRConversationFindBar.swift"
        ]
        let layerOneOnlyFiles: Set<String> = [
            "ZDRComponents.swift",
            "ZDRConversationFindBar.swift"
        ]
        let forbiddenTokens = [
            "LinearGradient",
            "AngularGradient",
            "MeshGradient",
            "\u{2014}",
            "\u{2192}"
        ]

        for name in modifiedFiles {
            let source = try String(contentsOf: dsRoot.appendingPathComponent(name), encoding: .utf8)
            for token in forbiddenTokens {
                #expect(!source.contains(token), "Forbidden token '\(token)' found in \(name)")
            }
            if layerOneOnlyFiles.contains(name) {
                #expect(!source.contains(".glassEffect"), "Forbidden .glassEffect in Layer-1 file \(name)")
                #expect(!source.contains(".zdrGlassChrome"), "Forbidden .zdrGlassChrome in Layer-1 file \(name)")
            }
            for scalar in source.unicodeScalars {
                let isEmoji = scalar.properties.isEmojiPresentation || (0x1F300...0x1FAFF).contains(scalar.value)
                #expect(!isEmoji, "Forbidden emoji U+\(String(scalar.value, radix: 16)) found in \(name)")
            }
        }
    }
}
