import AppIntents
import Foundation
import Observation
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

// MARK: - App Intent Routing

public extension Notification.Name {
    static let zdrAppIntentAction = Notification.Name("sh.zdr.ios.appIntentAction")
}

/// Actions dispatched by Siri, Shortcuts, Spotlight, Control Center, or the Action Button.
enum ZDRAppIntentAction: Equatable, Sendable {
    case newPrivateChat
    case ask(prompt: String)
    case createPicture(prompt: String?)
    case burnVault
}

/// Shared main-actor router bridging `AppIntents` execution to the live `HarnessCoordinator`.
@MainActor
@Observable
final class ZDRIntentRouter {
    static let shared = ZDRIntentRouter()

    private(set) var pendingAction: ZDRAppIntentAction?
    weak var attachedCoordinator: HarnessCoordinator?

    /// Test seam allowing deterministic verification of `BurnZDRVaultIntent` confirmation & burn paths.
    var burnConfirmationOverride: (@MainActor () async throws -> Void)?
    var customBurnHandler: (@MainActor () async throws -> Void)?

    init() {}

    func enqueue(_ action: ZDRAppIntentAction) {
        pendingAction = action
        NotificationCenter.default.post(
            name: .zdrAppIntentAction,
            object: self,
            userInfo: ["action": action]
        )
    }

    func clearPendingAction() {
        pendingAction = nil
    }

    func consumePendingAction(with coordinator: HarnessCoordinator) async {
        guard let action = pendingAction else { return }
        pendingAction = nil
        await execute(action, with: coordinator)
    }

    func execute(_ action: ZDRAppIntentAction, with coordinator: HarnessCoordinator) async {
        switch action {
        case .newPrivateChat:
            coordinator.activeSheet = nil
            coordinator.isImageCreationMode = false
            coordinator.startNewSession()

        case .ask(let prompt):
            coordinator.activeSheet = nil
            coordinator.isImageCreationMode = false
            coordinator.startNewSession()
            let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                await coordinator.sendPrompt(trimmed)
            }

        case .createPicture(let prompt):
            coordinator.activeSheet = nil
            coordinator.startNewSession()
            coordinator.isImageCreationMode = true
            if let trimmed = prompt?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmed.isEmpty {
                await coordinator.generateImage(prompt: trimmed)
            }

        case .burnVault:
            coordinator.activeSheet = nil
            await coordinator.burnAllSessions()
            Self.wipeVolatileCaches()
        }
    }

    static func wipeVolatileCaches() {
        ZDRMarkdownCache.shared.clearAll()
        ZDRDecodedImageCache.shared.clearAll()
        URLCache.shared.removeAllCachedResponses()
    }

    func performVaultBurn(
        keychain: any KeychainStorage = SystemKeychainStorage(),
        vaultDirectoryURL: URL? = nil
    ) async throws {
        if let customBurnHandler {
            try await customBurnHandler()
            Self.wipeVolatileCaches()
            return
        }
        if let coordinator = attachedCoordinator {
            coordinator.activeSheet = nil
            await coordinator.burnAllSessions()
            Self.wipeVolatileCaches()
            return
        }
        let vault = EphemeralLocalVault(
            mode: .encryptedOnDevice,
            keychain: keychain,
            vaultDirectoryURL: vaultDirectoryURL
        )
        let burnService = VaultBurnService(vault: vault, keychain: keychain)
        try await burnService.burnLocalSessions()
        Self.wipeVolatileCaches()
    }
}

// MARK: - Native AppIntents (Siri, Shortcuts, Spotlight, Control Center, Action Button)

struct NewPrivateChatIntent: AppIntent {
    static let title: LocalizedStringResource = "New Private Chat"
    static let description = IntentDescription(
        "Open ZDR to a fresh private conversation with zero data retention."
    )
    static let openAppWhenRun: Bool = true

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        ZDRIntentRouter.shared.enqueue(.newPrivateChat)
        return .result(dialog: "Starting a new private chat.")
    }
}

struct AskZDRIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask ZDR"
    static let description = IntentDescription(
        "Open ZDR and send a prompt in a new private conversation."
    )
    static let openAppWhenRun: Bool = true

    @Parameter(
        title: "Prompt",
        requestValueDialog: "What would you like to ask?"
    )
    var prompt: String

    init() {}

    init(prompt: String) {
        self.prompt = prompt
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            ZDRIntentRouter.shared.enqueue(.newPrivateChat)
            return .result(dialog: "Opening a new private chat.")
        }
        ZDRIntentRouter.shared.enqueue(.ask(prompt: trimmed))
        return .result(dialog: "Sending your prompt to ZDR.")
    }
}

struct CreateZDRPictureIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Picture"
    static let description = IntentDescription(
        "Open ZDR.sh in picture creation mode."
    )
    static let openAppWhenRun: Bool = true

    @Parameter(title: "Prompt")
    var prompt: String?

    init() {}

    init(prompt: String? = nil) {
        self.prompt = prompt
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = prompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        ZDRIntentRouter.shared.enqueue(.createPicture(prompt: normalized))
        if normalized != nil {
            return .result(dialog: "Creating your picture with ZDR.sh.")
        }
        return .result(dialog: "Open ZDR.sh in picture creation mode.")
    }
}

struct BurnZDRVaultIntent: AppIntent {
    static let title: LocalizedStringResource = "Burn Local History"
    static let description = IntentDescription(
        "Permanently erase all locally stored conversations on this device."
    )
    static let openAppWhenRun: Bool = false

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let override = ZDRIntentRouter.shared.burnConfirmationOverride {
            try await override()
        } else {
            try await requestConfirmation(
                actionName: .custom(
                    acceptLabel: "Burn History",
                    acceptAlternatives: ["Erase", "Burn"],
                    denyLabel: "Cancel",
                    denyAlternatives: ["Keep"],
                    destructive: true
                ),
                dialog: "Erase all local conversations on this device? This cannot be undone."
            )
        }
        try await ZDRIntentRouter.shared.performVaultBurn()
        return .result(dialog: "Erased all local conversations on this device.")
    }
}

// MARK: - App Shortcuts Provider

struct ZDRAppShortcuts: AppShortcutsProvider {
    static var shortcutTileColor: ShortcutTileColor { .navy }

    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: NewPrivateChatIntent(),
            phrases: [
                "Start a private chat in \(.applicationName)",
                "New private chat in \(.applicationName)"
            ],
            shortTitle: "New Private Chat",
            systemImageName: "bubble.left.and.text.bubble.right"
        )
        AppShortcut(
            intent: AskZDRIntent(),
            phrases: [
                "Ask \(.applicationName)"
            ],
            shortTitle: "Ask ZDR",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: CreateZDRPictureIntent(),
            phrases: [
                "Create a picture in \(.applicationName)"
            ],
            shortTitle: "Create Picture",
            systemImageName: "wand.and.stars"
        )
    }
}
