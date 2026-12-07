import CoreGraphics
import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRDesignSystem

// MARK: - Pure Math & Matcher Logic Tests

@Suite("Onboarding & Slash Command Logic", .serialized)
struct OnboardingDesignSystemLogicTests {
    private let sampleCommands: [ZDRSlashCommandItem] = [
        ZDRSlashCommandItem(
            id: "image",
            command: "/image",
            title: "Create a picture",
            subtitle: "Generate an image with ZDR.sh",
            systemImage: "photo.badge.plus"
        ),
        ZDRSlashCommandItem(
            id: "new",
            command: "/new",
            title: "New conversation",
            subtitle: "",
            systemImage: "square.and.pencil"
        ),
        ZDRSlashCommandItem(
            id: "plan",
            command: "/plan",
            title: "Plan mode",
            subtitle: "Review changes before running",
            systemImage: "list.bullet.clipboard"
        ),
        ZDRSlashCommandItem(
            id: "build",
            command: "/build",
            title: "Build mode",
            subtitle: "Apply edits directly",
            systemImage: "hammer"
        ),
        ZDRSlashCommandItem(
            id: "models",
            command: "/models",
            title: "Targets and models",
            subtitle: "Switch cloud model or computer",
            systemImage: "cpu"
        ),
        ZDRSlashCommandItem(
            id: "burn",
            command: "/burn",
            title: "Burn local history",
            subtitle: "Erase saved sessions on this device",
            systemImage: "flame"
        )
    ]

    @Test func constellationDotClampsPositiveMixAndComputesBoundingRect() {
        let low = ZDROnboardingConstellationDot(x: 10, y: 20, radius: 2.5, opacity: 0.4, positiveMix: -0.5)
        #expect(low.positiveMix == 0.0)
        #expect(low.boundingRect == CGRect(x: 7.5, y: 17.5, width: 5.0, height: 5.0))

        let high = ZDROnboardingConstellationDot(x: 0, y: 0, radius: 1.5, opacity: 0.5, positiveMix: 2.4)
        #expect(high.positiveMix == 1.0)
        #expect(low != high)
    }

    @Test func constellationClampingAndOpticalClearingMath() {
        #expect(ZDROnboardingConstellationMath.clampedStep(-4) == 0)
        #expect(ZDROnboardingConstellationMath.clampedStep(0) == 0)
        #expect(ZDROnboardingConstellationMath.clampedStep(1) == 1)
        #expect(ZDROnboardingConstellationMath.clampedStep(2) == 2)
        #expect(ZDROnboardingConstellationMath.clampedStep(99) == 2)

        #expect(ZDROnboardingConstellationMath.clampedStepProgress(-1.2) == 0.0)
        #expect(ZDROnboardingConstellationMath.clampedStepProgress(0.75) == 0.75)
        #expect(ZDROnboardingConstellationMath.clampedStepProgress(5.0) == 2.0)
        #expect(ZDROnboardingConstellationMath.clampedStepProgress(.nan) == 0.0)
        #expect(ZDROnboardingConstellationMath.clampedStepProgress(.infinity) == 0.0)

        // Dead center behind ZDR.sh wordmark is completely cleared
        #expect(ZDROnboardingConstellationMath.opticalClearingFactor(nx: 0.0, ny: 0.0) == 0.0)
        #expect(ZDROnboardingConstellationMath.opticalClearingFactor(nx: 0.15, ny: 0.10) == 0.0)

        // Transition band smoothly ramps between 0 and 1
        let edgeClearing = ZDROnboardingConstellationMath.opticalClearingFactor(nx: 0.40, ny: 0.0)
        #expect(edgeClearing > 0.0 && edgeClearing < 1.0)

        // Outer constellation reaches full optical weight
        #expect(ZDROnboardingConstellationMath.opticalClearingFactor(nx: 0.85, ny: 0.50) == 1.0)
    }

    @Test func constellationComputeDotsCoversStepsThemesContrastAndReduceMotion() {
        // Degenerate sizes produce empty field
        #expect(
            ZDROnboardingConstellationMath.computeDots(
                size: .zero,
                time: 0.0,
                step: 0,
                isDark: true
            ).isEmpty
        )
        #expect(
            ZDROnboardingConstellationMath.computeDots(
                size: CGSize(width: 1.0, height: 100.0),
                time: 0.0,
                step: 0,
                isDark: false
            ).isEmpty
        )

        let heroSize = CGSize(width: 360, height: 164)
        let step0 = ZDROnboardingConstellationMath.computeDots(
            size: heroSize,
            time: 0.8,
            step: 0,
            isDark: true,
            isHighContrast: false,
            reduceMotion: false
        )
        let step1 = ZDROnboardingConstellationMath.computeDots(
            size: heroSize,
            time: 0.8,
            step: 1,
            isDark: true,
            isHighContrast: false,
            reduceMotion: false
        )
        let step2 = ZDROnboardingConstellationMath.computeDots(
            size: heroSize,
            time: 0.8,
            step: 2,
            isDark: true,
            isHighContrast: false,
            reduceMotion: false
        )
        let blendedMid = ZDROnboardingConstellationMath.computeDots(
            size: heroSize,
            time: .nan,
            stepProgress: 1.5,
            isDark: false,
            isHighContrast: true,
            reduceMotion: false,
            columns: 2,
            rows: 2
        )

        #expect(step0.count >= 40)
        #expect(step0.count == step1.count)
        #expect(step1.count == step2.count)
        #expect(!blendedMid.isEmpty)

        // Every dot stays inside canvas bounds, has positive radius/opacity, and respects optical clearing
        let centerX = heroSize.width * 0.5
        let centerY = heroSize.height * 0.5
        for dot in step0 + step1 + step2 {
            #expect(dot.x >= 0 && dot.x <= heroSize.width)
            #expect(dot.y >= 0 && dot.y <= heroSize.height)
            #expect(dot.radius > 0.5 && dot.radius < 4.5)
            #expect(dot.opacity > 0.0 && dot.opacity <= 0.75)
            let insideWordmarkCore = abs(dot.x - centerX) < 32 && abs(dot.y - centerY) < 16
            #expect(!insideWordmarkCore)
        }

        // Step 0 is wider horizon than Step 1's converging rings
        let avgAbsX0 = step0.map { abs($0.x - centerX) }.reduce(0, +) / CGFloat(step0.count)
        let avgAbsX1 = step1.map { abs($0.x - centerX) }.reduce(0, +) / CGFloat(step1.count)
        #expect(avgAbsX0 > avgAbsX1)

        // Steps 0 and 1 are 100% pure monochrome; Step 2 introduces serene emerald completion mix
        #expect(step0.allSatisfy { $0.positiveMix == 0.0 })
        #expect(step1.allSatisfy { $0.positiveMix == 0.0 })
        #expect(step2.contains { $0.positiveMix > 0.5 })

        // High contrast increases average dot visibility in both light and dark modes
        let lightStandard = ZDROnboardingConstellationMath.computeDots(
            size: heroSize,
            time: 0.0,
            step: 0,
            isDark: false,
            isHighContrast: false,
            reduceMotion: true
        )
        let lightHC = ZDROnboardingConstellationMath.computeDots(
            size: heroSize,
            time: 0.0,
            step: 0,
            isDark: false,
            isHighContrast: true,
            reduceMotion: true
        )
        let avgStdOpacity = lightStandard.map(\.opacity).reduce(0, +) / Double(lightStandard.count)
        let avgHCOpacity = lightHC.map(\.opacity).reduce(0, +) / Double(lightHC.count)
        #expect(avgHCOpacity > avgStdOpacity)

        // Reduce motion eliminates positional drift across time
        let reducedT0 = ZDROnboardingConstellationMath.computeDots(
            size: heroSize,
            time: 0.0,
            step: 1,
            isDark: true,
            reduceMotion: true
        )
        let reducedT2 = ZDROnboardingConstellationMath.computeDots(
            size: heroSize,
            time: 2.3,
            step: 1,
            isDark: true,
            reduceMotion: true
        )
        for (a, b) in zip(reducedT0, reducedT2) {
            #expect(abs(a.x - b.x) < 0.0001)
            #expect(abs(a.y - b.y) < 0.0001)
        }

        // Active motion introduces subtle non-zero positional drift
        let animatedT0 = ZDROnboardingConstellationMath.computeDots(
            size: heroSize,
            time: 0.0,
            step: 1,
            isDark: true,
            reduceMotion: false
        )
        let animatedT2 = ZDROnboardingConstellationMath.computeDots(
            size: heroSize,
            time: 2.3,
            step: 1,
            isDark: true,
            reduceMotion: false
        )
        let movedCount = zip(animatedT0, animatedT2).filter { abs($0.x - $1.x) > 0.05 || abs($0.y - $1.y) > 0.05 }.count
        #expect(movedCount > 0)
    }

    @Test func stepIndicatorGeometryAndAccessibilityStrings() {
        #expect(ZDROnboardingStepIndicator.pillWidth(for: 0, currentStep: 0) == 22)
        #expect(ZDROnboardingStepIndicator.pillWidth(for: 1, currentStep: 0) == 6)
        #expect(ZDROnboardingStepIndicator.pillWidth(for: 2, currentStep: 0) == 6)
        #expect(ZDROnboardingStepIndicator.pillWidth(for: 1, currentStep: 1) == 22)

        #expect(ZDROnboardingStepIndicator.accessibilityDescription(currentStep: 0, totalSteps: 3) == "Step 1 of 3")
        #expect(ZDROnboardingStepIndicator.accessibilityDescription(currentStep: 1, totalSteps: 3) == "Step 2 of 3")
        #expect(ZDROnboardingStepIndicator.accessibilityDescription(currentStep: 2, totalSteps: 3) == "Step 3 of 3")
        #expect(ZDROnboardingStepIndicator.accessibilityDescription(currentStep: -2, totalSteps: 3) == "Step 1 of 3")
        #expect(ZDROnboardingStepIndicator.accessibilityDescription(currentStep: 9, totalSteps: 3) == "Step 3 of 3")
        #expect(ZDROnboardingStepIndicator.accessibilityDescription(currentStep: 0, totalSteps: 0) == "Step 1 of 1")
    }

    @Test func slashCommandMatcherCoversAllDraftEdgeCases() {
        // Normalization
        #expect(ZDRSlashCommandMatcher.normalizedCommand("/image") == "/image")
        #expect(ZDRSlashCommandMatcher.normalizedCommand("plan") == "/plan")
        #expect(ZDRSlashCommandMatcher.normalizedCommand("  /models  ") == "/models")
        #expect(ZDRSlashCommandMatcher.normalizedCommand("   ") == "/")

        // Empty and non-slash drafts never trigger
        #expect(ZDRSlashCommandMatcher.filter(draft: "", commands: sampleCommands).isEmpty)
        #expect(ZDRSlashCommandMatcher.filter(draft: "hello", commands: sampleCommands).isEmpty)
        #expect(ZDRSlashCommandMatcher.filter(draft: "run /image", commands: sampleCommands).isEmpty)
        #expect(ZDRSlashCommandMatcher.filter(draft: " /image", commands: sampleCommands).isEmpty)

        // Bare slash returns all commands in original order
        #expect(ZDRSlashCommandMatcher.filter(draft: "/", commands: sampleCommands) == sampleCommands)
        #expect(ZDRSlashCommandMatcher.filter(draft: "/", commands: []).isEmpty)

        // Exact and partial prefix matching
        #expect(ZDRSlashCommandMatcher.filter(draft: "/image", commands: sampleCommands).map(\.id) == ["image"])
        #expect(ZDRSlashCommandMatcher.filter(draft: "/im", commands: sampleCommands).map(\.id) == ["image"])
        #expect(ZDRSlashCommandMatcher.filter(draft: "/pl", commands: sampleCommands).map(\.id) == ["plan"])
        #expect(ZDRSlashCommandMatcher.filter(draft: "/b", commands: sampleCommands).map(\.id) == ["build", "burn"])

        // Case-insensitive matching
        #expect(ZDRSlashCommandMatcher.filter(draft: "/IM", commands: sampleCommands).map(\.id) == ["image"])
        #expect(ZDRSlashCommandMatcher.filter(draft: "/MODELS", commands: sampleCommands).map(\.id) == ["models"])
        #expect(ZDRSlashCommandMatcher.filter(draft: "/Bu", commands: sampleCommands).map(\.id) == ["build", "burn"])

        // Substring fallback ordered after prefix matches
        let substringHits = ZDRSlashCommandMatcher.filter(draft: "/od", commands: sampleCommands)
        #expect(substringHits.map(\.id) == ["models"])

        let mixedPriority = [
            ZDRSlashCommandItem(id: "sub", command: "/replan", title: "Replan", systemImage: "arrow.clockwise"),
            ZDRSlashCommandItem(id: "pre", command: "plan", title: "Plan", systemImage: "list.bullet")
        ]
        #expect(ZDRSlashCommandMatcher.filter(draft: "/pl", commands: mixedPriority).map(\.id) == ["pre", "sub"])

        // Space, tab, or newline terminated drafts stop matching immediately
        #expect(ZDRSlashCommandMatcher.filter(draft: "/ ", commands: sampleCommands).isEmpty)
        #expect(ZDRSlashCommandMatcher.filter(draft: "/image ", commands: sampleCommands).isEmpty)
        #expect(ZDRSlashCommandMatcher.filter(draft: "/image obsidian monolith", commands: sampleCommands).isEmpty)
        #expect(ZDRSlashCommandMatcher.filter(draft: "/new\n", commands: sampleCommands).isEmpty)
        #expect(ZDRSlashCommandMatcher.filter(draft: "/plan\t", commands: sampleCommands).isEmpty)

        // Unknown command returns empty
        #expect(ZDRSlashCommandMatcher.filter(draft: "/doesnotexist", commands: sampleCommands).isEmpty)

        // Accessibility label formatting
        #expect(
            ZDRSlashCommandBar.rowAccessibilityLabel(for: sampleCommands[0])
                == "/image, Create a picture, Generate an image with ZDR.sh"
        )
        #expect(
            ZDRSlashCommandBar.rowAccessibilityLabel(for: sampleCommands[1])
                == "/new, New conversation"
        )
    }
}

// MARK: - Live SwiftUI Rendering Tests

#if canImport(UIKit)

@MainActor
private final class OnboardingRenderHarness {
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
                fatalError("Unable to create UIWindow for onboarding SwiftUI rendering")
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
        spinSeconds: TimeInterval = 0.05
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
        window.rootViewController = nil
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }
}

@Observable
@MainActor
private final class OnboardingHeroHostModel {
    var step: Int = 0
    var isActive: Bool = true
}

private struct OnboardingHeroHostView: View {
    let model: OnboardingHeroHostModel

    var body: some View {
        VStack(spacing: 16) {
            ZDROnboardingStepIndicator(currentStep: model.step, totalSteps: 3)
            ZDROnboardingHeroView(step: model.step, isActive: model.isActive)
        }
        .padding()
    }
}

@Suite("Onboarding & Slash Command Live Rendering", .serialized)
@MainActor
struct OnboardingDesignSystemRenderingTests {
    @Test func renderOnboardingHeroAndStepIndicatorAcrossAllStepsThemesContrastAndReduceMotion() {
        let harness = OnboardingRenderHarness()
        defer { harness.unmount() }

        let showcase = ScrollView {
            VStack(spacing: 16) {
                ZDROnboardingStepIndicator(currentStep: 0, totalSteps: 3)
                ZDROnboardingStepIndicator(currentStep: 1, totalSteps: 3)
                ZDROnboardingStepIndicator(currentStep: 2, totalSteps: 3)

                ZDROnboardingHeroView(step: 0, isActive: true)
                ZDROnboardingHeroView(step: 1, isActive: true, compact: true, wordmarkSize: .regular)
                ZDROnboardingHeroView(step: 2, isActive: true)
                ZDROnboardingHeroView(step: 2, isActive: false)
                ZDROnboardingHeroView(
                    step: 1,
                    isActive: true,
                    compact: false,
                    wordmarkSize: .large,
                    reduceMotionOverride: true
                )
            }
            .padding()
        }

        let darkVC = harness.mount(showcase, colorScheme: .dark, contrast: .standard, dynamicTypeSize: .large)
        #expect(darkVC.view.bounds.width > 0)

        let lightHC = harness.mount(
            showcase,
            colorScheme: .light,
            contrast: .increased,
            dynamicTypeSize: .accessibility2
        )
        #expect(lightHC.view.bounds.height > 0)

        // Drive live step transitions (0 -> 1 -> 2) and active -> inactive -> active toggle
        let model = OnboardingHeroHostModel()
        _ = harness.mount(OnboardingHeroHostView(model: model), colorScheme: .dark, spinSeconds: 0.05)

        model.step = 1
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))

        model.step = 2
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))

        model.isActive = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))

        model.isActive = true
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
    }

    @Test func renderSlashCommandBarAcrossThemesContrastEmptyAndAX2() {
        let harness = OnboardingRenderHarness()
        defer { harness.unmount() }

        let items: [ZDRSlashCommandItem] = [
            ZDRSlashCommandItem(
                id: "image",
                command: "/image",
                title: "Create a picture",
                subtitle: "Generate an image with ZDR.sh",
                systemImage: "photo.badge.plus"
            ),
            ZDRSlashCommandItem(
                id: "new",
                command: "/new",
                title: "Start a fresh conversation",
                subtitle: "",
                systemImage: "square.and.pencil"
            ),
            ZDRSlashCommandItem(
                id: "plan",
                command: "/plan",
                title: "Switch to Plan mode",
                subtitle: "Review steps before applying edits",
                systemImage: "list.bullet.clipboard"
            ),
            ZDRSlashCommandItem(
                id: "models",
                command: "/models",
                title: "Targets and models",
                subtitle: "",
                systemImage: "cpu"
            ),
            ZDRSlashCommandItem(
                id: "burn",
                command: "/burn",
                title: "Burn all local sessions",
                subtitle: "Wipe device vault",
                systemImage: "flame"
            )
        ]

        let showcase = VStack(spacing: 16) {
            ZDRSlashCommandBar(commands: []) { _ in }
            ZDRSlashCommandBar(commands: Array(items.prefix(1))) { _ in }
            ZDRSlashCommandBar(commands: items) { _ in }
        }
        .padding()

        let darkVC = harness.mount(showcase, colorScheme: .dark, contrast: .standard, dynamicTypeSize: .large)
        #expect(darkVC.view.bounds.width > 0)

        let lightVC = harness.mount(showcase, colorScheme: .light, contrast: .standard, dynamicTypeSize: .large)
        #expect(lightVC.view.bounds.width > 0)

        let axHC = harness.mount(
            showcase,
            colorScheme: .dark,
            contrast: .increased,
            dynamicTypeSize: .accessibility2
        )
        #expect(axHC.view.bounds.height > 0)
    }
}
#endif
