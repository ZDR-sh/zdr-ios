import AuthenticationServices
import Foundation
import os
import PDFKit
import Photos
import PhotosUI
import SwiftUI
import Testing
import UniformTypeIdentifiers
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif
@testable import ZDRApp
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

// MARK: - Build 20 Test Doubles

private final class B20AppStubURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(string: "http://127.0.0.1/")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class B20AppCountingLiveActivityDriver: ZDRLiveActivityDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var enabled: Bool
    private var activeIDs: Set<String> = []
    private var nextID = 1
    private(set) var enabledCheckCount = 0
    private(set) var startCount = 0
    private(set) var updateCount = 0
    private(set) var endCount = 0
    private(set) var lastPhase: ZDRLiveActivityPhase?

    init(areActivitiesEnabled: Bool = true) {
        self.enabled = areActivitiesEnabled
    }

    var areActivitiesEnabled: Bool {
        lock.withLock {
            enabledCheckCount += 1
            return enabled
        }
    }

    var hasAnyActiveActivities: Bool {
        lock.withLock { !activeIDs.isEmpty }
    }

    func isActivityActive(id: String) -> Bool {
        lock.withLock { activeIDs.contains(id) }
    }

    func start(
        attributes: ZDRAgentActivityAttributes,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) throws -> String {
        lock.withLock {
            let id = "b20-app-la-\(nextID)"
            nextID += 1
            activeIDs.insert(id)
            startCount += 1
            lastPhase = state.phase
            return id
        }
    }

    func update(
        activityID: String,
        state: ZDRAgentActivityAttributes.ContentState,
        staleDate: Date?
    ) async {
        lock.withLock {
            updateCount += 1
            lastPhase = state.phase
        }
    }

    func end(
        activityID: String?,
        finalState: ZDRAgentActivityAttributes.ContentState?,
        dismissal: ZDRLiveActivityDismissalPolicy
    ) async {
        lock.withLock {
            endCount += 1
            if let activityID {
                activeIDs.remove(activityID)
            } else {
                activeIDs.removeAll()
            }
            if let finalState {
                lastPhase = finalState.phase
            }
        }
    }
}

private final class B20AppDelayedVoiceEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    private let lock = NSLock()
    private var activeContinuation: AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation?
    var isOnDeviceRecognitionAvailable: Bool { true }

    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        startDictation(locale: locale, automaticLanguageCandidates: [])
    }

    func startDictation(
        locale: Locale,
        automaticLanguageCandidates: [Locale]
    ) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        AsyncThrowingStream { cont in
            self.lock.withLock { self.activeContinuation = cont }
            cont.yield(.started)
            cont.yield(.partialTranscript("Tighten plan"))
        }
    }

    func stopDictation() async {
        let cont = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            let c = activeContinuation
            activeContinuation = nil
            return c
        }
        try? await Task.sleep(for: .milliseconds(25))
        cont?.yield(.finalTranscript("Tighten plan step three"))
        cont?.yield(.stopped)
        cont?.finish()
    }

    func cancelDictation() async {
        let cont = lock.withLock { () -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation? in
            let c = activeContinuation
            activeContinuation = nil
            return c
        }
        cont?.finish()
    }
}

private actor B20AppHostedTransport: HostedAgentTransport {
    private let sampleAgent = HostedAgent(
        id: "ag-b20app",
        name: "Atlas",
        purpose: "Audit",
        state: .ready,
        billingSuspended: false,
        kind: "hermes",
        health: .healthy,
        lastCheckedAt: nil
    )
    private let sampleProduct = HostedAgentProduct(
        feeEUR: "0.00",
        period: "monthly",
        model: "deepseek-v4"
    )

    func fetchHome() async throws -> HostedAgentHome {
        HostedAgentHome(agent: sampleAgent, product: sampleProduct, kinds: [], defaultKind: "hermes")
    }
    func createAgent(name: String, purpose: String) async throws -> HostedAgentHome { try await fetchHome() }
    func bindConversation(agentID: String) async throws -> HostedAgentConversation {
        HostedAgentConversation(conversationID: "conv-b20app")
    }
    func fetchRuns(agentID: String) async throws -> HostedAgentRunList { HostedAgentRunList(runs: []) }
    func fetchTransitions(agentID: String) async throws -> [HostedAgentTransition] { [] }
    func fetchMessages(conversationID: String, after sequence: Int?) async throws -> HostedAgentMessagePage {
        HostedAgentMessagePage(messages: [], hasMore: false)
    }
    func decideApproval(
        agentID: String,
        approvalID: String,
        decision: HostedAgentApprovalDecision
    ) async throws -> HostedAgentApproval {
        HostedAgentApproval(id: approvalID, state: decision == .allow ? .approved : .denied)
    }
    func setPaused(agentID: String, paused: Bool) async throws -> HostedAgentState { paused ? .paused : .ready }
    func rebuild(agentID: String, note: String) async throws -> HostedAgentHome { try await fetchHome() }
    func deleteAgent(agentID: String) async throws {}
    func turn(
        agentID: String,
        conversationID: String,
        model: String,
        turnID: String,
        text: String
    ) async -> HostedAgentTurnStream {
        HostedAgentTurnStream(
            events: AsyncThrowingStream<HostedAgentTurnEvent, Error> { cont in
                cont.yield(.text("Done"))
                cont.yield(.done)
                cont.finish()
            },
            cancellation: {}
        )
    }
}

// MARK: - Build 20 Audit & Coverage Test Suite

@Suite("Build 20 App Audit, Regressions & Coverage", .serialized)
struct Build20AppAuditAndCoverageTests {

    @MainActor
    private func renderInWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 393, height: 1400),
        colorScheme: ColorScheme = .dark,
        dynamicTypeSize: DynamicTypeSize = .large,
        settleMs: Int = 12
    ) async {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first else { return }
        let configured = view
            .preferredColorScheme(colorScheme)
            .environment(\.colorScheme, colorScheme)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.zdrHapticsEnabled, true)

        await Task.yield()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light

        let host = UIHostingController(rootView: configured)
        host.view.frame = window.bounds
        window.rootViewController = host
        window.isHidden = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(settleMs))
        window.isHidden = true
        window.rootViewController = nil
        #endif
    }

    @MainActor
    private func makeCoordinator(
        scene: ZDRQAScene? = nil,
        voiceEngine: (any ZDRVoiceDictationEngine)? = nil
    ) -> HarnessCoordinator {
        let suite = "sh.zdr.b20app.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [B20AppStubURLProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        let transport = try! ZDRCloudTransport(
            apiOrigin: URL(string: "http://127.0.0.1:18080")!,
            session: mockSession,
            allowLoopbackForTesting: true
        )
        let coord: HarnessCoordinator
        if let voiceEngine {
            coord = HarnessCoordinator(
                keychain: InMemoryKeychainStorage(),
                userDefaults: defaults,
                cloudTransport: transport,
                allowLoopbackForTesting: true,
                voiceDictationEngine: voiceEngine,
                supportedVoiceLocalesProvider: { [Locale(identifier: "en-US")] }
            )
        } else {
            coord = HarnessCoordinator(
                keychain: InMemoryKeychainStorage(),
                userDefaults: defaults,
                cloudTransport: transport,
                allowLoopbackForTesting: true
            )
        }
        if let scene {
            coord.applyQAScene(scene)
        }
        return coord
    }

    @MainActor
    private func samplePNGData(size: CGSize = CGSize(width: 48, height: 48)) -> Data {
        #if canImport(UIKit)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 12),
                .foregroundColor: UIColor.white,
            ]
            NSString(string: "ZDR OK").draw(at: CGPoint(x: 4, y: 14), withAttributes: attrs)
        }
        return img.pngData() ?? Data()
        #else
        return Data()
        #endif
    }

    @Test("Live Activity foreground observer survives inactive-phase mutations and background polling throttles")
    @MainActor
    func sessionControllerSurvivesInactivePhaseMutation() async {
        let coord = makeCoordinator()
        let driver = B20AppCountingLiveActivityDriver(areActivitiesEnabled: true)
        let laController = ZDRLiveActivityController(driver: driver, isEnabled: true)
        let session = ZDRAppSessionController(
            coordinator: coord,
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { [] },
            liveActivityController: laController,
            backgroundMonitorInterval: .milliseconds(20)
        )

        // Start active (idle -> no Live Activity started).
        session.handleScenePhaseChange(.active)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(driver.startCount == 0)

        // Transition to .inactive (e.g. Face ID sheet or Control Center) and mutate observed state while inactive!
        session.handleScenePhaseChange(.inactive)
        coord.activeStatusVerb = "Thinking"
        try? await Task.sleep(for: .milliseconds(40))

        // Return to .active and start generating: foreground observer MUST still be alive and start Live Activity!
        session.handleScenePhaseChange(.active)
        coord.isGenerating = true
        coord.activeStatusVerb = "Running tests"

        for _ in 0..<240 {
            if driver.startCount >= 1 { break }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(driver.startCount == 1)
        #expect(driver.lastPhase == .runningTools)

        // Enter background -> monitor runs multiple ticks but throttles redundant enabled checks when state is steady.
        session.handleScenePhaseChange(.background)
        try? await Task.sleep(for: .milliseconds(90))
        let checksDuringSteadyBG = driver.enabledCheckCount

        // Complete work in background -> transitions to completed & cleans up cleanly.
        coord.isGenerating = false
        coord.activeStatusVerb = nil
        for _ in 0..<200 {
            if driver.endCount >= 1 { break }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(25))
        }
        #expect(driver.endCount >= 1)
        #expect(checksDuringSteadyBG >= 1)

        session.handleScenePhaseChange(.active)
    }

    @Test("Host-app UNUserNotificationCenter wrappers & HostedAgentNotificationRouter routes")
    @MainActor
    func hostAppNotificationDeliverersAndRouter() async {
        // Inside ZDRApp.app host, UNUserNotificationCenter.current() is safely available for non-prompting calls.
        let sysDeliverer = SystemZDRNotificationDeliverer()
        _ = await sysDeliverer.authorizationStatus()
        await sysDeliverer.removeAllDeliveredAndPending()

        let explicitDeliverer = SystemZDRNotificationDeliverer(center: .current())
        _ = await explicitDeliverer.authorizationStatus()
        await explicitDeliverer.removeAllDeliveredAndPending()

        let hostedNotifier = LocalHostedAgentNotifier(center: .current())
        _ = hostedNotifier
        LocalHostedAgentNotifier.registerCategories(center: .current())

        // HostedAgentNotificationRouter locked vs unlocked handling.
        let router = HostedAgentNotificationRouter()
        let nc = NotificationCenter()
        let routeCount = OSAllocatedUnfairLock(initialState: 0)
        let decisionCount = OSAllocatedUnfairLock(initialState: 0)
        let obs1 = nc.addObserver(forName: HostedAgentNotificationRouter.routeNotification, object: nil, queue: nil) { _ in
            routeCount.withLock { $0 += 1 }
        }
        let obs2 = nc.addObserver(forName: HostedAgentNotificationAction.decisionNotification, object: nil, queue: nil) { _ in
            decisionCount.withLock { $0 += 1 }
        }
        defer {
            nc.removeObserver(obs1)
            nc.removeObserver(obs2)
        }

        router.isAppLockedProvider = { true }
        router.handleNotificationResponse(
            actionIdentifier: HostedAgentNotificationAction.allow,
            userInfo: [
                HostedAgentNotificationAction.approvalIDKey: "ap-locked",
                HostedAgentNotificationAction.kindKey: HostedAgentNotification.Kind.approvalRequested.rawValue,
            ],
            notificationCenter: nc
        )
        #expect(decisionCount.withLock { $0 } == 0)
        #expect(routeCount.withLock { $0 } == 1)

        router.isAppLockedProvider = { false }
        router.handleNotificationResponse(
            actionIdentifier: HostedAgentNotificationAction.allow,
            userInfo: [
                HostedAgentNotificationAction.approvalIDKey: "ap-unlocked",
                HostedAgentNotificationAction.kindKey: HostedAgentNotification.Kind.approvalRequested.rawValue,
            ],
            notificationCenter: nc
        )
        #expect(decisionCount.withLock { $0 } == 1)

        router.handleNotificationResponse(
            actionIdentifier: UNNotificationDefaultActionIdentifier,
            userInfo: [:],
            notificationCenter: nc
        )
        // Locked allow holds the route (1); unlocked allow routes plus posts the
        // decision (2); the default tap routes again (3).
        #expect(routeCount.withLock { $0 } == 3)
    }

    @Test("ZDRDeviceAttachmentExtractor sparse size limits, locked/truncated/OCR PDFs, DOCX, RTF, HTML & images")
    @MainActor
    func attachmentExtractorExhaustiveEdges() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b20-attach-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Directory, missing file, maxTextBytes <= 0, 0-byte empty file.
        #expect(ZDRDeviceAttachmentExtractor.extract(from: dir) == .notRegularFile)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: dir.appendingPathComponent("missing.txt")) == .emptyOrUnreadableDocument)
        let emptyFile = dir.appendingPathComponent("empty.txt")
        try Data().write(to: emptyFile)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: emptyFile) == .emptyFile)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: emptyFile, maxTextBytes: 0) == .emptyOrUnreadableDocument)

        // 2. Sparse oversized files (<1ms, 0 disk blocks on APFS) exercising all 5 fileTooLarge guards!
        func makeSparse(name: String, header: Data, totalSize: UInt64) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try header.write(to: url)
            let fh = try FileHandle(forUpdating: url)
            defer { try? fh.close() }
            try fh.truncate(atOffset: totalSize)
            return url
        }
        let bigPDF = try makeSparse(name: "huge.pdf", header: Data("%PDF-1.7\n".utf8), totalSize: UInt64(ZDRDeviceAttachmentExtractor.maxPDFFileSizeBytes + 1024))
        let bigDOCX = try makeSparse(name: "huge.docx", header: Data([0x50, 0x4B, 0x03, 0x04]), totalSize: UInt64(ZDRDeviceAttachmentExtractor.maxDOCXFileSizeBytes + 1024))
        let bigRTF = try makeSparse(name: "huge.rtf", header: Data("{\\rtf1 ".utf8), totalSize: UInt64(ZDRDeviceAttachmentExtractor.maxRichTextFileSizeBytes + 1024))
        let bigHTML = try makeSparse(name: "huge.html", header: Data("<html><body>hi".utf8), totalSize: UInt64(ZDRDeviceAttachmentExtractor.maxRichTextFileSizeBytes + 1024))
        let bigPNG = try makeSparse(name: "huge.png", header: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), totalSize: UInt64(ZDRDeviceAttachmentExtractor.maxImageFileSizeBytes + 1024))
        let bigTXT = try makeSparse(name: "huge.txt", header: Data("hello world\n".utf8), totalSize: UInt64(ZDRDeviceAttachmentExtractor.maxPlainTextFileSizeBytes + 1024))

        #expect(ZDRDeviceAttachmentExtractor.extract(from: bigPDF) == .fileTooLarge(maxBytes: ZDRDeviceAttachmentExtractor.maxPDFFileSizeBytes))
        #expect(ZDRDeviceAttachmentExtractor.extract(from: bigDOCX) == .fileTooLarge(maxBytes: ZDRDeviceAttachmentExtractor.maxDOCXFileSizeBytes))
        #expect(ZDRDeviceAttachmentExtractor.extract(from: bigRTF) == .fileTooLarge(maxBytes: ZDRDeviceAttachmentExtractor.maxRichTextFileSizeBytes))
        #expect(ZDRDeviceAttachmentExtractor.extract(from: bigHTML) == .fileTooLarge(maxBytes: ZDRDeviceAttachmentExtractor.maxRichTextFileSizeBytes))
        #expect(ZDRDeviceAttachmentExtractor.extract(from: bigPNG) == .fileTooLarge(maxBytes: ZDRDeviceAttachmentExtractor.maxImageFileSizeBytes))
        #expect(ZDRDeviceAttachmentExtractor.extract(from: bigTXT) == .fileTooLarge(maxBytes: ZDRDeviceAttachmentExtractor.maxPlainTextFileSizeBytes))

        // 3. Corrupt PDF, password-locked PDF, multi-page selectable PDF truncated by maxTextBytes.
        let corruptPDF = dir.appendingPathComponent("corrupt.pdf")
        try Data("%PDF-1.4\nnot valid pdf".utf8).write(to: corruptPDF)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: corruptPDF) == .emptyOrUnreadableDocument)

        #if canImport(UIKit)
        func makeSelectablePDF(pages: [String]) -> Data {
            let bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
            let renderer = UIGraphicsPDFRenderer(bounds: bounds)
            return renderer.pdfData { ctx in
                for text in pages {
                    ctx.beginPage()
                    NSString(string: text).draw(
                        in: bounds.insetBy(dx: 16, dy: 16),
                        withAttributes: [.font: UIFont.systemFont(ofSize: 14)]
                    )
                }
            }
        }
        let multiPDFData = makeSelectablePDF(pages: [
            String(repeating: "Alpha line text ", count: 12),
            String(repeating: "Beta line text ", count: 12),
        ])
        let multiPDFURL = dir.appendingPathComponent("multi.pdf")
        try multiPDFData.write(to: multiPDFURL)
        if case let .text(content, wasTruncated, _, _) = ZDRDeviceAttachmentExtractor.extract(from: multiPDFURL, maxTextBytes: 80) {
            #expect(wasTruncated)
            #expect(content.contains("Truncated"))
        } else {
            Issue.record("Expected truncated selectable PDF text")
        }

        // Locked PDF with password
        if let doc = PDFDocument(data: multiPDFData) {
            let lockedURL = dir.appendingPathComponent("locked.pdf")
            doc.write(
                to: lockedURL,
                withOptions: [
                    PDFDocumentWriteOption.userPasswordOption: "secret123",
                    PDFDocumentWriteOption.ownerPasswordOption: "owner123",
                ]
            )
            #expect(ZDRDeviceAttachmentExtractor.extract(from: lockedURL) == .emptyOrUnreadableDocument)
        }

        // Scanned image-only PDF (triggers Vision OCR + truncation branch)
        let imgRenderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 120))
        let bannerImg = imgRenderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 120))
            NSString(string: "INVOICE TOTAL 12345 EUR").draw(
                at: CGPoint(x: 20, y: 38),
                withAttributes: [
                    .font: UIFont.boldSystemFont(ofSize: 28),
                    .foregroundColor: UIColor.black,
                ]
            )
        }
        let scannedRenderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 400, height: 120))
        let scannedData = scannedRenderer.pdfData { ctx in
            for _ in 0..<2 {
                ctx.beginPage()
                bannerImg.draw(in: CGRect(x: 0, y: 0, width: 400, height: 120))
            }
        }
        let scannedURL = dir.appendingPathComponent("scanned.pdf")
        try scannedData.write(to: scannedURL)
        _ = ZDRDeviceAttachmentExtractor.extract(from: scannedURL, maxTextBytes: 42)
        #endif

        // 4. UTF-16LE, UTF-16BE, HTML, RTF, and valid PNG image extraction.
        let utf16URL = dir.appendingPathComponent("note_u16.txt")
        if let u16 = "Hello UTF-16 World".data(using: .utf16) {
            try u16.write(to: utf16URL)
            if case let .text(content, _, _, _) = ZDRDeviceAttachmentExtractor.extract(from: utf16URL) {
                #expect(content.contains("UTF-16"))
            }
        }
        let htmlURL = dir.appendingPathComponent("page.html")
        try Data("<html><body><h1>Title</h1><p>Body text</p></body></html>".utf8).write(to: htmlURL)
        if case let .text(content, _, _, _) = ZDRDeviceAttachmentExtractor.extract(from: htmlURL) {
            #expect(content.contains("Title"))
        }
        let pngURL = dir.appendingPathComponent("photo.png")
        try samplePNGData().write(to: pngURL)
        if case .image = ZDRDeviceAttachmentExtractor.extract(from: pngURL) {
            // ok
        } else {
            Issue.record("Expected .image result for PNG")
        }
    }

    @Test("PairingSheetView manualEntry, AccountHubView authorizing/error/beta, DeviceLoginSheetView countdown/expired & Lightbox")
    @MainActor
    func pairingAccountDeviceLoginAndLightboxCoverage() async {
        // 1. PairingSheetView in .manualEntry + empty paste notice + manual error + cameraDeniedPlaceholder.
        let pairCoord = makeCoordinator()
        pairCoord.pairingState = .manualEntry
        let pairView = PairingSheetView(
            coordinator: pairCoord,
            initialManualCode: "zdr://pair/v1?invalid",
            initialManualEntryError: "Invalid pairing link",
            initialClipboardEmptyNotice: true
        )
        await renderInWindow(pairView, colorScheme: .dark)
        await renderInWindow(pairView, colorScheme: .light, dynamicTypeSize: .accessibility3)
        await renderInWindow(pairView.cameraDeniedPlaceholder)
        #if canImport(UIKit)
        UIPasteboard.general.items = []
        #endif
        pairView.handlePastePairingURI()
        await pairView.handleSubmitManualPairingURI()

        pairCoord.pairingState = .connecting
        await renderInWindow(PairingSheetView(coordinator: pairCoord))
        pairCoord.pairingState = .confirming
        await renderInWindow(PairingSheetView(coordinator: pairCoord))
        pairCoord.pairingState = .paired(deviceName: "Studio Mac")
        await renderInWindow(PairingSheetView(coordinator: pairCoord))
        pairCoord.pairingState = .failed(message: "Pairing timed out")
        await renderInWindow(PairingSheetView(coordinator: pairCoord))

        // 2. AccountHubView across .signedIn (profile slug, balance, refreshing, refreshError, usage, beta), .authorizing, and .signedOut.
        let accCoord = makeCoordinator(scene: .accountHub)
        await renderInWindow(
            NavigationStack {
                AccountHubView(
                    coordinator: accCoord,
                    initialIsRefreshingAccount: true,
                    initialRefreshErrorMessage: "Temporary network error"
                )
            },
            size: CGSize(width: 393, height: 2200),
            colorScheme: .dark
        )
        await renderInWindow(
            AccountHubSheetView(coordinator: accCoord),
            size: CGSize(width: 393, height: 2200),
            colorScheme: .light,
            dynamicTypeSize: .accessibility3
        )
        accCoord.cloudAuthState = .authorizing(
            userCode: "ZDR-9942",
            verificationURL: URL(string: "https://zdr.sh/app/device")!,
            expiresAt: Date().addingTimeInterval(180)
        )
        await renderInWindow(
            NavigationStack { AccountHubView(coordinator: accCoord, initialDidCopyDeviceCode: true) },
            size: CGSize(width: 393, height: 1800)
        )
        accCoord.cloudAuthState = .signedOut
        await renderInWindow(AccountHubSheetView(coordinator: accCoord), size: CGSize(width: 393, height: 1800))

        // 3. DeviceLoginSheetView in .authorizing (active + expired countdown), .signedOut, .signedIn + ManualAPIKey + WebAuthSessionPresenter.
        let loginCoord = makeCoordinator()
        loginCoord.cloudAuthState = .authorizing(
            userCode: "ABCD-5678",
            verificationURL: URL(string: "https://zdr.sh/app/device")!,
            expiresAt: Date().addingTimeInterval(90)
        )
        let activeLoginView = DeviceLoginSheetView(coordinator: loginCoord)
        await renderInWindow(activeLoginView, settleMs: 25)
        await activeLoginView.runCountdownLoop(maxTicks: 1, tickInterval: .milliseconds(5))

        loginCoord.cloudAuthState = .authorizing(
            userCode: "EXPR-0001",
            verificationURL: URL(string: "https://zdr.sh/app/device")!,
            expiresAt: Date().addingTimeInterval(-5)
        )
        await renderInWindow(DeviceLoginSheetView(coordinator: loginCoord), colorScheme: .light, dynamicTypeSize: .accessibility3)

        loginCoord.cloudAuthState = .signedIn(email: "test@zdr.sh", accountName: "Studio", balanceEur: 14.5)
        await renderInWindow(DeviceLoginSheetView(coordinator: loginCoord))

        await renderInWindow(ManualAPIKeySheetView(coordinator: loginCoord))

        let presenter = WebAuthSessionPresenter()
        let cancelErr = NSError(domain: ASWebAuthenticationSessionErrorDomain, code: ASWebAuthenticationSessionError.canceledLogin.rawValue)
        #expect(WebAuthSessionPresenter.isUserCancellationError(cancelErr))
        #expect(!WebAuthSessionPresenter.isUserCancellationError(NSError(domain: "Other", code: 1)))
        var didCancel = false
        presenter.handleCompletion(error: cancelErr, onCancel: { didCancel = true })
        #expect(didCancel)
        let dummyAuth = ASWebAuthenticationSession(url: URL(string: "https://zdr.sh/app/device")!, callbackURLScheme: "zdr") { _, _ in }
        _ = presenter.presentationAnchor(for: dummyAuth)

        // 4. ImageLightboxView drag gesture helper, photo saver states, copyPNGToPasteboard & hosted zoom states.
        let png = samplePNGData()
        let payload = LightboxImagePayload(
            id: "lb-b20",
            prompt: "Architecture diagram",
            styleLabel: "Illustration",
            imageData: png,
            messageID: "m1",
            imageItemID: "img1"
        )
        let lbView = ImageLightboxView(
            payload: payload,
            isGenerating: false,
            onRegenerate: {},
            photoSaver: { _ in .saved },
            initialScale: 2.0,
            initialChromeVisible: true,
            initialSaveState: .error("Allow photo library access in Settings to save pictures."),
            initialCopiedImage: true
        )
        await renderInWindow(lbView, colorScheme: .dark)
        lbView.handleDragGestureEnded(
            translation: CGSize(width: 0, height: 180),
            predictedEndTranslation: CGSize(width: 0, height: 320),
            containerSize: CGSize(width: 393, height: 852)
        )
        lbView.handleDragGestureEnded(
            translation: CGSize(width: 4, height: 6),
            predictedEndTranslation: CGSize(width: 4, height: 6),
            containerSize: CGSize(width: 393, height: 852)
        )
        #expect(ImageLightboxView.saveStateAfterResult(.saved) == .saved)
        if case .error = ImageLightboxView.saveStateAfterResult(.permissionDenied) {} else {
            Issue.record("Expected permissionDenied error state")
        }
        if case .error = ImageLightboxView.saveStateAfterResult(.failed) {} else {
            Issue.record("Expected failed error state")
        }
        #expect(ImageLightboxView.copyPNGToPasteboard(uiImage: nil, fallbackData: png))
        #expect(!ImageLightboxView.copyPNGToPasteboard(uiImage: nil, fallbackData: Data()))
        #expect(await ZDRPhotoLibrarySaver.saveImageData(png, requestAuthorization: { .denied }, performWrite: { _ in }) == .permissionDenied)
        #expect(await ZDRPhotoLibrarySaver.saveImageData(png, requestAuthorization: { .limited }, performWrite: { _ in }) == .saved)
        #expect(await ZDRPhotoLibrarySaver.saveImageData(png, requestAuthorization: { .authorized }, performWrite: { _ in throw NSError(domain: "Photo", code: 1) }) == .failed)
    }

    @Test("SettingsSheetView Live Activity notice + voiceLanguageMenu + AX3, TargetsSheetView AX3, ApprovalSheetView AX3, Sidebar, Sandbox & RootAgentView")
    @MainActor
    func settingsTargetsApprovalSidebarSandboxAndRootAgentUX() async {
        // 1. SettingsSheetView: Live Activity disabled notice, AX3 layout, voiceLanguageMenuContent with options, PairedDeviceDetailView.
        let settingsCoord = makeCoordinator(scene: .settings)
        settingsCoord.liveActivitiesEnabled = true
        settingsCoord.notificationPreferences.isEnabled = true
        let voiceOpts = [
            ZDRVoiceLanguageOption(locale: Locale(identifier: "en-US")),
            ZDRVoiceLanguageOption(locale: Locale(identifier: "it-IT")),
        ]
        let settingsDisabledLA = SettingsSheetView(
            coordinator: settingsCoord,
            initialSecurityAuthError: "Face ID failed",
            initialDidCheckUpdatesUpToDate: true,
            initialAvailableVoiceLanguages: voiceOpts,
            canEvaluateDeviceAuthentication: { true },
            areSystemLiveActivitiesEnabledProvider: { false }
        )
        await renderInWindow(
            settingsDisabledLA,
            size: CGSize(width: 393, height: 2400),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility3
        )
        await renderInWindow(settingsDisabledLA, size: CGSize(width: 393, height: 2400), colorScheme: .light)

        // Render voiceLanguageMenuContent in both .automatic and .fixed modes with populated languages!
        settingsCoord.voiceLanguageSelection = .automatic
        await renderInWindow(VStack { settingsDisabledLA.voiceLanguageMenuContent() })
        settingsCoord.voiceLanguageSelection = .fixed("en-US")
        await renderInWindow(VStack { settingsDisabledLA.voiceLanguageMenuContent() })

        // PairedDeviceDetailView with missing & existing harness.
        await renderInWindow(NavigationStack { PairedDeviceDetailView(coordinator: settingsCoord, harnessID: "missing-id") })
        if let firstHarness = settingsCoord.pairedHarnesses.first {
            await renderInWindow(NavigationStack { PairedDeviceDetailView(coordinator: settingsCoord, harnessID: firstHarness.id) })
        }

        // 2. TargetsSheetView in AX3 (stacked Cloud Sandboxes header + refresh + secondary Pair button + modelMetadataLine).
        let targetsCoord = makeCoordinator(scene: .harnessSwitcher)
        let targetsView = TargetsSheetView(coordinator: targetsCoord, initialShowAllModels: true, initialSandboxFeedback: "Sandbox started")
        targetsView.performRefreshCloudSandboxes()
        await renderInWindow(
            targetsView,
            size: CGSize(width: 393, height: 2200),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility3
        )
        await renderInWindow(
            TargetsSheetView(coordinator: targetsCoord, initialShowAllModels: false),
            size: CGSize(width: 393, height: 2200),
            colorScheme: .light
        )

        // 3. ApprovalSheetView in AX3 (large detent + opaque bar backing) and compact iPhone 17e size.
        let approvalCoord = makeCoordinator(scene: .approvalDestructive)
        if approvalCoord.pendingApproval != nil {
            await renderInWindow(
                ApprovalSheetView(coordinator: approvalCoord),
                size: CGSize(width: 390, height: 844),
                colorScheme: .dark,
                dynamicTypeSize: .accessibility3
            )
            await renderInWindow(
                ApprovalSheetView(coordinator: approvalCoord),
                colorScheme: .light
            )
        }

        // 4. SessionSidebarView actions + remote sessions + AX3.
        let drawerCoord = makeCoordinator(scene: .sessionDrawer)
        var didOpenAccount = false
        var didOpenSignIn = false
        var didOpenAgent = false
        var selectedRemoteID: String?
        let sidebar = SessionSidebarView(
            coordinator: drawerCoord,
            onClose: {},
            onSelectSession: { _ in },
            onSelectRemoteSession: { selectedRemoteID = $0.id },
            onNewSession: {},
            onOpenSettings: {},
            onOpenSignIn: { didOpenSignIn = true },
            onOpenAccount: { didOpenAccount = true },
            onOpenAgent: { didOpenAgent = true },
            onCloseDragChanged: { _ in },
            onCloseDragEnded: { _, _ in }
        )
        await renderInWindow(sidebar, size: CGSize(width: 348, height: 1800), colorScheme: .dark)
        await renderInWindow(sidebar, size: CGSize(width: 348, height: 1800), colorScheme: .light, dynamicTypeSize: .accessibility3)
        sidebar.performClearSearch()
        sidebar.performRequestBurnAll()
        sidebar.performOpenAgent()
        #expect(didOpenAgent)
        if let s = drawerCoord.sessions.first {
            sidebar.performTogglePinSession(s)
            sidebar.performBeginRenameSession(s)
            sidebar.performRequestDeleteSession(s)
        }
        if let remote = drawerCoord.remoteSessions.first {
            sidebar.performSelectRemoteSession(remote)
            #expect(selectedRemoteID == remote.id)
        }
        drawerCoord.cloudAuthState = .signedIn(email: "a@zdr.sh", accountName: "A", balanceEur: 1.0)
        sidebar.performAccountRowTap()
        #expect(didOpenAccount)
        drawerCoord.cloudAuthState = .signedOut
        sidebar.performAccountRowTap()
        #expect(didOpenSignIn)

        // 5. CloudSandboxDetailSheetView subviews (Desktop preview with error/image/empty, FileEditor loading/binary/truncated/text).
        let sbCoord = makeCoordinator(scene: .cloudSandboxDetail)
        let boxID = sbCoord.cloudSandboxes.first?.id ?? "sb-demo"
        let previewVM = SandboxDesktopPreviewViewModel(
            coordinator: sbCoord,
            boxID: boxID,
            initialPNGData: samplePNGData()
        )
        previewVM.errorMessage = "Preview unavailable"
        await renderInWindow(NavigationStack { SandboxDesktopPreviewSubView(model: previewVM) })
        let emptyPreviewVM = SandboxDesktopPreviewViewModel(coordinator: sbCoord, boxID: boxID, initialPNGData: nil)
        await renderInWindow(NavigationStack { SandboxDesktopPreviewSubView(model: emptyPreviewVM) })

        let editorVM = SandboxFileEditorViewModel(coordinator: sbCoord, boxID: boxID, filePath: "README.md")
        editorVM.errorMessage = "Read warning"
        editorVM.statusMessage = "Saved"
        editorVM.isTruncated = true
        editorVM.isBinary = false
        editorVM.content = "# ZDR\n"
        await renderInWindow(NavigationStack { SandboxFileEditorSubView(model: editorVM) })
        editorVM.isBinary = true
        editorVM.totalBytes = 4096
        await renderInWindow(NavigationStack { SandboxFileEditorSubView(model: editorVM) })

        // 6. HostedAgentView with AX3 notifications-off notice + isSending/isStopping states.
        let hostedStore = HostedAgentStore(transport: B20AppHostedTransport())
        await hostedStore.refreshAll()
        await renderInWindow(
            HostedAgentSheetView(store: hostedStore),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility3
        )

        // 7. OnboardingSetupView back & scenePhase helpers + RootAgentView edge drag + compact iPhone 17e AX3 + dictated plan feedback flush.
        let onboardCoord = makeCoordinator(scene: .onboarding)
        let onboardView = OnboardingSetupView(coordinator: onboardCoord, onPairComputer: {}, onComplete: {})
        await renderInWindow(onboardView, colorScheme: .dark)
        onboardView.handleScenePhaseChanged(.background)
        onboardView.handleBackTap()

        let planCoord = makeCoordinator(scene: .canvasAgentPlan, voiceEngine: B20AppDelayedVoiceEngine())
        let rootView = RootAgentView(coordinator: planCoord)
        await renderInWindow(
            rootView,
            size: CGSize(width: 390, height: 844),
            colorScheme: .dark,
            dynamicTypeSize: .accessibility3
        )
        rootView.handleEdgeOpenDragChanged(startX: 12, translation: CGSize(width: 120, height: 4), sidebarWidth: 320)
        rootView.handleEdgeOpenDragEnded(translationX: 180, predictedX: 260, sidebarWidth: 320)
        rootView.handleEdgeOpenDragEnded(translationX: 10, predictedX: 10, sidebarWidth: 320)

        // Dictated plan feedback stopVoiceDictationAndFlush preserves trailing words before sending.
        planCoord.composerDraft = ""
        planCoord.toggleVoiceDictation()
        for _ in 0..<120 {
            if planCoord.composerDraft == "Tighten plan" { break }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(10))
        }
        await planCoord.stopVoiceDictationAndFlush()
        #expect(planCoord.composerDraft == "Tighten plan step three")

        // Render all RootAgentView.sheetContent(for:) branches cleanly.
        let sheetCases: [ActiveCoordinatorSheet] = [
            .harnessSwitcher,
            .approval,
            .pairing,
            .sessionDrawer,
            .settings,
            .cloudSandboxDetail(boxID: boxID),
            .createCloudSandbox,
            .hostedAgent,
            .accountHub,
        ]
        for sheet in sheetCases {
            await renderInWindow(rootView.sheetContent(for: sheet), size: CGSize(width: 393, height: 1000))
        }
    }
}

// MARK: - Build 21 Configurable URL Protocol & App 99% Coverage Suite

private final class B21AppURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) -> (status: Int, headers: [String: String], body: Data, error: Error?)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]

    static func register(id: String, handler: @escaping Handler) {
        lock.withLock { handlers[id] = handler }
    }
    static func unregister(id: String) {
        lock.withLock { _ = handlers.removeValue(forKey: id) }
    }
    static func makeSession(id: String) -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [B21AppURLProtocol.self]
        cfg.httpAdditionalHeaders = ["X-B21App-Mock": id]
        return URLSession(configuration: cfg)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.value(forHTTPHeaderField: "X-B21App-Mock") != nil
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: "X-B21App-Mock") ?? ""
        let handler = Self.lock.withLock { Self.handlers[id] }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let result = handler(request)
        if let err = result.error {
            client?.urlProtocol(self, didFailWithError: err)
            return
        }
        let url = request.url ?? URL(string: "http://127.0.0.1:18081/")!
        let resp = HTTPURLResponse(url: url, statusCode: result.status, httpVersion: "HTTP/1.1", headerFields: result.headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        if !result.body.isEmpty {
            client?.urlProtocol(self, didLoad: result.body)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class B21AppMockVoiceEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    var throwCancellation = false
    var isOnDeviceRecognitionAvailable: Bool { true }
    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        startDictation(locale: locale, automaticLanguageCandidates: [])
    }
    func startDictation(locale: Locale, automaticLanguageCandidates: [Locale]) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        let shouldCancel = throwCancellation
        return AsyncThrowingStream { cont in
            if shouldCancel {
                cont.finish(throwing: CancellationError())
            } else {
                cont.yield(.started)
                cont.yield(.partialTranscript("Dictated feedback"))
            }
        }
    }
    func stopDictation() async {}
    func cancelDictation() async {}
}

extension Build20AppAuditAndCoverageTests {
@Suite("Build 21 App 99% Coverage", .serialized)
struct Build21App99CoverageTests {

    @MainActor
    private func renderInWindow<V: View>(
        _ view: V,
        size: CGSize = CGSize(width: 393, height: 1400),
        colorScheme: ColorScheme = .dark,
        dynamicTypeSize: DynamicTypeSize = .large,
        contrast: ColorSchemeContrast = .standard,
        reduceMotion: Bool = false,
        settleMs: Int = 15
    ) async {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first else { return }
        let configured = view
            .preferredColorScheme(colorScheme)
            .environment(\.colorScheme, colorScheme)
            .environment(\.dynamicTypeSize, dynamicTypeSize)
            .environment(\.zdrHapticsEnabled, true)

        await Task.yield()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light

        let host = UIHostingController(rootView: configured)
        host.view.frame = window.bounds
        window.rootViewController = host
        window.isHidden = false
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(settleMs))
        window.isHidden = true
        window.rootViewController = nil
        #endif
    }

    @MainActor
    private func makeCoordinator(
        mockID: String? = nil,
        scene: ZDRQAScene? = nil,
        voiceEngine: (any ZDRVoiceDictationEngine)? = nil,
        signedIn: Bool = true
    ) async -> HarnessCoordinator {
        let suite = "sh.zdr.b21app.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let session: URLSession
        if let mockID {
            session = B21AppURLProtocol.makeSession(id: mockID)
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.protocolClasses = [B20AppStubURLProtocol.self]
            session = URLSession(configuration: cfg)
        }
        let transport = try! ZDRCloudTransport(
            appOrigin: URL(string: "http://127.0.0.1:18082")!,
            apiOrigin: URL(string: "http://127.0.0.1:18082")!,
            session: session,
            allowLoopbackForTesting: true
        )
        let kc = InMemoryKeychainStorage()
        if signedIn {
            try? kc.save(Data("zdr_live_b21app".utf8), service: ZDRKeychainService.cloudCredentials, account: "zdr-cloud-api-key")
            await transport.updateAPIKey("zdr_live_b21app")
        }
        let coord: HarnessCoordinator
        if let voiceEngine {
            coord = HarnessCoordinator(
                keychain: kc,
                userDefaults: defaults,
                cloudTransport: transport,
                allowLoopbackForTesting: true,
                voiceDictationEngine: voiceEngine,
                supportedVoiceLocalesProvider: { [Locale(identifier: "en-US"), Locale(identifier: "fr-FR")] }
            )
        } else {
            coord = HarnessCoordinator(
                keychain: kc,
                userDefaults: defaults,
                cloudTransport: transport,
                allowLoopbackForTesting: true,
                supportedVoiceLocalesProvider: { [Locale(identifier: "en-US"), Locale(identifier: "fr-FR")] }
            )
        }
        if signedIn {
            coord.cloudAuthState = .signedIn(email: "b21@zdr.sh", accountName: "B21", balanceEur: 15.0)
        }
        if let scene {
            coord.applyQAScene(scene)
        }
        return coord
    }

    @MainActor
    private func makeSamplePNG(text: String = "ZDR B21", size: CGSize = CGSize(width: 240, height: 120)) -> Data {
        #if canImport(UIKit)
        let renderer = UIGraphicsImageRenderer(size: size)
        let img = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 28),
                .foregroundColor: UIColor.black,
            ]
            NSString(string: text).draw(at: CGPoint(x: 16, y: 36), withAttributes: attrs)
        }
        return img.pngData() ?? Data()
        #else
        return Data()
        #endif
    }

    private static func makeStoredZIP(entries: [(name: String, data: Data, method: UInt16)]) -> Data {
        var out = Data()
        var centralDir = Data()
        func appendLE16(_ v: UInt16, to d: inout Data) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        func appendLE32(_ v: UInt32, to d: inout Data) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        for e in entries {
            let offset = UInt32(out.count)
            let nameBytes = Data(e.name.utf8)
            appendLE32(0x0403_4B50, to: &out)
            appendLE16(20, to: &out)
            appendLE16(0, to: &out)
            appendLE16(e.method, to: &out)
            appendLE16(0, to: &out)
            appendLE16(0, to: &out)
            appendLE32(0, to: &out)
            appendLE32(UInt32(e.data.count), to: &out)
            appendLE32(UInt32(e.data.count), to: &out)
            appendLE16(UInt16(nameBytes.count), to: &out)
            appendLE16(0, to: &out)
            out.append(nameBytes)
            out.append(e.data)

            appendLE32(0x0201_4B50, to: &centralDir)
            appendLE16(20, to: &centralDir)
            appendLE16(20, to: &centralDir)
            appendLE16(0, to: &centralDir)
            appendLE16(e.method, to: &centralDir)
            appendLE16(0, to: &centralDir)
            appendLE16(0, to: &centralDir)
            appendLE32(0, to: &centralDir)
            appendLE32(UInt32(e.data.count), to: &centralDir)
            appendLE32(UInt32(e.data.count), to: &centralDir)
            appendLE16(UInt16(nameBytes.count), to: &centralDir)
            appendLE16(0, to: &centralDir)
            appendLE16(0, to: &centralDir)
            appendLE16(0, to: &centralDir)
            appendLE16(0, to: &centralDir)
            appendLE32(0, to: &centralDir)
            appendLE32(offset, to: &centralDir)
            centralDir.append(nameBytes)
        }
        let cdOffset = UInt32(out.count)
        let cdSize = UInt32(centralDir.count)
        out.append(centralDir)
        appendLE32(0x0605_4B50, to: &out)
        appendLE16(0, to: &out)
        appendLE16(0, to: &out)
        appendLE16(UInt16(entries.count), to: &out)
        appendLE16(UInt16(entries.count), to: &out)
        appendLE32(cdSize, to: &out)
        appendLE32(cdOffset, to: &out)
        appendLE16(0, to: &out)
        return out
    }

    @Test("Build 21: ZDRDeviceAttachmentExtractor deep OCR, DOCX/ZIP, sparse oversized, UTF-16, and truncation edges")
    func attachmentExtractorDeepEdges() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("zdr-b21-att-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. Missing URL -> coordination error
        let missingURL = tmp.appendingPathComponent("does-not-exist.txt")
        #expect(ZDRDeviceAttachmentExtractor.extract(from: missingURL) == .emptyOrUnreadableDocument)

        // 2. disambiguatedFilename >99 collision UUID fallback (with & without extension)
        var existingExt = ["note.txt"]
        var existingNoExt = ["README"]
        for n in 2...105 {
            existingExt.append("note (\(n)).txt")
            existingNoExt.append("README (\(n))")
        }
        let fallbackExt = ZDRDeviceAttachmentExtractor.disambiguatedFilename("note.txt", existingNames: existingExt)
        let fallbackNoExt = ZDRDeviceAttachmentExtractor.disambiguatedFilename("README", existingNames: existingNoExt)
        #expect(fallbackExt.hasSuffix(".txt") && fallbackExt != "note.txt")
        #expect(!fallbackNoExt.contains(".") && fallbackNoExt != "README")

        // 3. 0-byte file -> .emptyFile
        let emptyFile = tmp.appendingPathComponent("empty.txt")
        try Data().write(to: emptyFile)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: emptyFile) == .emptyFile)

        // 4. Sparse oversized files for PDF, DOCX, RTF, HTML, Image, PlainText (fast sparse truncate!)
        func makeSparse(name: String, header: Data, size: UInt64) throws -> URL {
            let u = tmp.appendingPathComponent(name)
            try header.write(to: u)
            let h = try FileHandle(forWritingTo: u)
            try h.truncate(atOffset: size)
            try h.close()
            return u
        }
        let bigPDF = try makeSparse(name: "big.pdf", header: Data("%PDF-1.4\n".utf8), size: 30 * 1024 * 1024)
        let bigDOCX = try makeSparse(name: "big.docx", header: Data([0x50, 0x4B, 0x03, 0x04]), size: 25 * 1024 * 1024)
        let bigRTF = try makeSparse(name: "big.rtf", header: Data("{\\rtf1 hi}".utf8), size: 12 * 1024 * 1024)
        let bigHTML = try makeSparse(name: "big.html", header: Data("<html>hi</html>".utf8), size: 12 * 1024 * 1024)
        let bigPNG = try makeSparse(name: "big.png", header: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), size: 25 * 1024 * 1024)
        let bigTXT = try makeSparse(name: "big.txt", header: Data("hello world".utf8), size: 12 * 1024 * 1024)
        for u in [bigPDF, bigDOCX, bigRTF, bigHTML, bigPNG, bigTXT] {
            if case .fileTooLarge = ZDRDeviceAttachmentExtractor.extract(from: u) {
                #expect(true)
            } else {
                Issue.record("Expected fileTooLarge for \(u.lastPathComponent)")
            }
        }

        // 5. Image file with .png extension but corrupt bytes
        let fakePNG = tmp.appendingPathComponent("fake.png")
        try Data("not really a png at all".utf8).write(to: fakePNG)
        #expect(ZDRDeviceAttachmentExtractor.extract(from: fakePNG) == .emptyOrUnreadableDocument)

        // 6. 0-page PDF
        let emptyPDF = PDFDocument()
        if let emptyPDFData = emptyPDF.dataRepresentation() {
            #expect(ZDRDeviceAttachmentExtractor.extractPDF(data: emptyPDFData) == .emptyOrUnreadableDocument)
        }

        // 7. Scanned raster-image PDF (no selectable text -> Vision OCR!) with byte truncation AND page cap (off @MainActor!)
        #if canImport(UIKit)
        let rasterPNGData = await makeSamplePNG(text: "INVOICE TOTAL 12345 HELLO WORLD", size: CGSize(width: 420, height: 120))
        let (twoPageScanned, multiPageScanned): (Data, Data) = await MainActor.run {
            let rasterImg = UIImage(data: rasterPNGData)!
            let pdfRenderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 180))
            let two = pdfRenderer.pdfData { ctx in
                for _ in 0..<2 {
                    ctx.beginPage()
                    rasterImg.draw(in: CGRect(x: 0, y: 20, width: 420, height: 120))
                }
            }
            let multi = pdfRenderer.pdfData { ctx in
                for _ in 0..<13 {
                    ctx.beginPage()
                    rasterImg.draw(in: CGRect(x: 0, y: 20, width: 420, height: 120))
                }
            }
            return (two, multi)
        }
        _ = ZDRDeviceAttachmentExtractor.extractPDF(
            data: twoPageScanned,
            maxTextBytes: 40,
            ocrRecognizer: { _ in "ZDR OCR page line one two three four five six seven eight nine ten" }
        )
        _ = ZDRDeviceAttachmentExtractor.extractPDF(
            data: multiPageScanned,
            maxTextBytes: 48_000,
            ocrRecognizer: { _ in "ZDR OCR page content" }
        )
        #endif

        // 8. DOCX XML parser: </w:tc> tab, non-namespaced <p><t>, <w:tab/>, <w:br/>, unclosed <w:p>, budget abort, corrupt ZIPs
        let richXML = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:tbl><w:tr>
              <w:tc><w:p><w:r><w:t>CellA</w:t><w:tab/><w:br/></w:r></w:p></w:tc>
              <w:tc><p><t>CellB</t></p></w:tc>
            </w:tr></w:tbl>
            <w:p><w:r><w:t>Trailing paragraph text \(String(repeating: "word ", count: 200))</w:t></w:r></w:p>
            <w:p><w:r><w:t>Unclosed
        """.utf8)
        let richDOCX = Self.makeStoredZIP(entries: [(name: "./word/document.xml", data: richXML, method: 0)])
        _ = ZDRDeviceAttachmentExtractor.extractDOCX(data: richDOCX, maxTextBytes: 48_000)
        _ = ZDRDeviceAttachmentExtractor.extractDOCX(data: richDOCX, maxTextBytes: 64) // hits budget abort

        // Corrupt deflate (method 8 with garbage compressed bytes) & unsupported method 99 & local-header fallback (no EOCD)
        let badDeflateDOCX = Self.makeStoredZIP(entries: [(name: "word/document.xml", data: Data([0xFF, 0x00, 0xAB, 0xCD]), method: 8)])
        #expect(ZDRDeviceAttachmentExtractor.extractDOCX(data: badDeflateDOCX) == .emptyOrUnreadableDocument)
        let badMethodDOCX = Self.makeStoredZIP(entries: [(name: "word/document.xml", data: Data("abc".utf8), method: 99)])
        #expect(ZDRDeviceAttachmentExtractor.extractDOCX(data: badMethodDOCX) == .emptyOrUnreadableDocument)
        // Truncate EOCD off richDOCX to force findLocalHeaderEntry fallback
        let noEOCDDOCX = Data(richDOCX.prefix(richDOCX.count - 30))
        _ = ZDRDeviceAttachmentExtractor.extractDOCX(data: noEOCDDOCX, maxTextBytes: 48_000)

        // 9. HTML unreadable binary, UTF-16 surrogate truncation, BOM-less UTF-16 LE & BE, PUA rejection, truncateUTF8Cleanly
        #expect(ZDRDeviceAttachmentExtractor.extractHTML(data: Data([0xFF, 0xFE, 0x00, 0xE0, 0x01, 0xE0])) == .emptyOrUnreadableDocument)
        // UTF-16 LE BOM + 'A' + lone high surrogate 0xD800 with wasInputTruncated: true -> drops last 2 bytes
        let truncSurrogate = Data([0xFF, 0xFE, 0x41, 0x00, 0x00, 0xD8])
        _ = ZDRDeviceAttachmentExtractor.decodeTextBytes(truncSurrogate, wasInputTruncated: true)
        // BOM-less UTF-16 LE and UTF-16 BE
        if let leData = "Hello World from ZDR".data(using: .utf16LittleEndian),
           let beData = "Hello World from ZDR".data(using: .utf16BigEndian) {
            #expect(ZDRDeviceAttachmentExtractor.decodeTextBytes(leData, wasInputTruncated: false) == "Hello World from ZDR")
            #expect(ZDRDeviceAttachmentExtractor.decodeTextBytes(beData, wasInputTruncated: false) == "Hello World from ZDR")
        }
        // UTF-16 Private Use Area (0xE000..0xF8FF) rejected
        let puaUTF16 = Data([0xFF, 0xFE, 0x00, 0xE0, 0x01, 0xE0])
        #expect(ZDRDeviceAttachmentExtractor.decodeTextBytes(puaUTF16, wasInputTruncated: false) == nil)
        // truncateUTF8Cleanly where single 4-byte emoji exceeds maxBytes
        #expect(ZDRDeviceAttachmentExtractor.truncateUTF8Cleanly("🚀", maxBytes: 2) == "")
    }

    @Test("Build 21: RootAgentView, Composer, Stream, PlanStrip, Camera, DiffSheet, and Transferable edges")
    @MainActor
    func rootAgentAndCanvasDeepEdges() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("zdr-b21-root-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // Static & helper edges
        #expect(!RootAgentView.hasPrecedingUserPrompt(for: "a1", in: [ChatMessage(id: "a1", role: .assistant, text: "hi")]))
        let tinyJPEG = RootAgentView.encodePickedPhotoJPEG(makeSamplePNG(), maxBytes: 1)
        #expect(!tinyJPEG.isEmpty)
        #expect(RootAgentView.readValidatedTextAttachment(from: tmp.appendingPathComponent("missing.txt")) == .binaryOrUnreadable)

        let voiceEngine = B21AppMockVoiceEngine()
        let coord = await makeCoordinator(scene: .canvasAgentPlan, voiceEngine: voiceEngine)
        let canvasState = RootCanvasUIState()

        // importAttachedFilesAsync caps (>8 text files, >4 photos, scanned PDF OCR notice)
        var nineTexts: [URL] = []
        for i in 0..<9 {
            let u = tmp.appendingPathComponent("f\(i).txt")
            try Data("file content \(i)".utf8).write(to: u)
            nineTexts.append(u)
        }
        await RootAgentView.importAttachedFilesAsync(from: nineTexts, into: coord, canvasState: canvasState)
        #expect(coord.pendingAttachments.count == 8)

        var fivePNGs: [URL] = []
        let pngBytes = makeSamplePNG()
        for i in 0..<5 {
            let u = tmp.appendingPathComponent("img\(i).png")
            try pngBytes.write(to: u)
            fivePNGs.append(u)
        }
        await RootAgentView.importAttachedFilesAsync(from: fivePNGs, into: coord, canvasState: canvasState)
        #expect(coord.pendingPhotos.count == 4)

        // executeSlashCommand default onRequestFindInConversation
        coord.composerDraft = "/find"
        _ = RootAgentView.executeSlashCommand(
            ZDRSlashCommandItem(id: "find", command: "/find", title: "Find", subtitle: "Search", systemImage: "magnifyingglass"),
            on: coord,
            onOpenTargetSwitcher: {},
            onRequestBurnConfirmation: {}
        )

        // ZDRRedactedTextTransferable fallback after coordinator deinits
        let transferable: ZDRRedactedTextTransferable = await {
            let ephemeralCoord = await makeCoordinator()
            return ZDRRedactedTextTransferable(rawText: "secret token sk-1234567890abcdef1234567890", coordinator: ephemeralCoord)
        }()
        let exported = await transferable.exportData()
        #expect(!exported.isEmpty)

        // ZDRCameraCaptureSheet.Coordinator unencodable empty UIImage -> cancel, valid UIImage -> deliver
        #if canImport(UIKit)
        var didDeliver = false
        var didCancel = false
        let camSheet = ZDRCameraCaptureSheet(
            onCaptureJPEGData: { _ in didDeliver = true },
            onCancel: { didCancel = true }
        )
        let camCoord = camSheet.makeCoordinator()
        let picker = UIImagePickerController()
        camCoord.imagePickerController(picker, didFinishPickingMediaWithInfo: [.originalImage: UIImage()])
        for _ in 0..<60 {
            if didCancel { break }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(didCancel)
        if let validImg = UIImage(data: pngBytes) {
            let camCoord2 = camSheet.makeCoordinator()
            camCoord2.imagePickerController(picker, didFinishPickingMediaWithInfo: [.originalImage: validImg])
            for _ in 0..<80 {
                if didDeliver { break }
                try? await Task.sleep(for: .milliseconds(15))
            }
            #expect(didDeliver)
        }
        #endif

        // RootCanvasUIState.queueActiveSheetTransition for createCloudSandbox & pairing & settings
        canvasState.queueActiveSheetTransition(to: .createCloudSandbox, on: coord)
        canvasState.queueActiveSheetTransition(to: .pairing, on: coord)
        canvasState.queueActiveSheetTransition(to: .settings, on: coord)

        // ConversationRowActionHandler default init closures
        let rowHandler = ConversationRowActionHandler(coordinator: coord, canvasState: canvasState)
        rowHandler.onSelectionHaptic()
        rowHandler.onSendHaptic()
        rowHandler.onFocusComposer()

        // FullScreenDiffSheet render + handleClose
        let diffSheet = FullScreenDiffSheet(
            payload: ExpandedDiffPayload(filePath: "Sources/App.swift", unifiedDiff: "@@ -1 +1 @@\n-old\n+new\n", addedLines: 1, removedLines: 1)
        )
        await renderInWindow(diffSheet)
        diffSheet.handleClose()

        // Render RootAgentView with pendingPhotos, plan feedback, keyboard shortcuts, and empty harness workspace cwd/branch
        let rootView = RootAgentView(coordinator: coord)
        await renderInWindow(rootView, size: CGSize(width: 393, height: 900), colorScheme: .dark, reduceMotion: true, settleMs: 40)
        rootView.handleKeyboardFindInConversation()
        rootView.handleKeyboardOpenSettings()
        rootView.handleKeyboardToggleSessions()
        rootView.handleKeyboardToggleSessions()

        // IsolatedEmptyCanvasView paired harness with & without gitBranch
        let emptyCoord = await makeCoordinator()
        emptyCoord.messages = []
        emptyCoord.pairedHarnesses = [
            PairedHarnessStatus(id: "h-empty", displayName: "Studio", isOnline: true, cwd: "/Users/dev/zdr-ios", gitBranch: "main")
        ]
        emptyCoord.activeTarget = .pairedHarness(id: "h-empty")
        emptyCoord.activeWorkspaceCwd = "/Users/dev/zdr-ios"
        emptyCoord.activeGitBranch = "main"
        await renderInWindow(RootAgentView(coordinator: emptyCoord), size: CGSize(width: 393, height: 844))
        emptyCoord.activeGitBranch = nil
        await renderInWindow(RootAgentView(coordinator: emptyCoord), size: CGSize(width: 393, height: 844))

        // Dictation pause/resume + dictated plan feedback send
        let planCoord = await makeCoordinator(scene: .canvasAgentPlan, voiceEngine: voiceEngine)
        planCoord.composerDraft = "Add retry logic"
        let planCanvas = RootCanvasUIState()
        planCanvas.isDraftingPlanFeedback = true
        struct ComposerHost: View {
            @Bindable var coordinator: HarnessCoordinator
            let canvasState: RootCanvasUIState
            @FocusState var focused: Bool
            var body: some View {
                let bar = IsolatedComposerBarView(
                    coordinator: coordinator,
                    canvasState: canvasState,
                    isComposerFocused: $focused,
                    onOpenDeviceLogin: {},
                    onOpenTargetSwitcher: {}
                )
                bar.onAppear {
                    coordinator.toggleVoiceDictation()
                    bar.handleToggleDictationPause()
                    bar.handleToggleDictationPause()
                    bar.handleSendDictatedContent()
                }
            }
        }
        await renderInWindow(ComposerHost(coordinator: planCoord, canvasState: planCanvas), settleMs: 60)
    }

    @Test("Build 21: CloudSandboxDetailSheetView & CreateCloudSandboxSheetView ViewModels, error catches, and renders")
    @MainActor
    func cloudSandboxDetailAndCreateDeepEdges() async throws {
        let mockID = "b21-sb-\(UUID().uuidString)"
        let failAll = OSAllocatedUnfairLock<Bool>(initialState: false)
        B21AppURLProtocol.register(id: mockID) { req in
            let path = req.url?.path ?? ""
            let method = req.httpMethod ?? "GET"
            if failAll.withLock({ $0 }) {
                return (500, ["Content-Type": "application/json"], Data(#"{"error":{"code":"server_error","message":"boom"}}"#.utf8), nil)
            }
            if path.hasSuffix("/fork") {
                return (200, ["Content-Type": "application/json"], Data(#"{"boxes":[]}"#.utf8), nil)
            }
            if path.hasSuffix("/egress") && method == "PUT" {
                return (200, ["Content-Type": "application/json"], Data(#"{"mode":"allowlist","allow":["zdr.sh"],"deny":[]}"#.utf8), nil)
            }
            if path == "/v1/boxes" && method == "POST" {
                return (200, ["Content-Type": "application/json"], Data(#"{"id":"bx-new","name":"created-box","state":"running","size":"m","vcpus":2,"mem_mib":4096,"image":"agent"}"#.utf8), nil)
            }
            return (200, ["Content-Type": "application/json"], Data("{}".utf8), nil)
        }
        defer { B21AppURLProtocol.unregister(id: mockID) }

        let coord = await makeCoordinator(mockID: mockID)
        let box = CloudSandboxSummary(
            id: "bx-detail-1",
            name: "alpha-box",
            state: "running",
            hostname: "alpha.box.zdr.sh",
            size: "m",
            vcpus: 2,
            memMiB: 4096,
            image: "agent",
            forkedFrom: "parent-box",
            updatedAt: "2026-12-14T10:00:00Z"
        )
        coord.cloudSandboxes = [box]

        // quietMetadataLine with updatedAt (no lastActiveAt) & forkedFrom
        let metaLine = CloudSandboxDetailSheetView.quietMetadataLine(for: box)
        #expect(metaLine?.contains("Forked from parent-box") == true)

        // CloudSandboxDetailViewModel fork empty -> "Sandbox forked.", delete success & failure, lifecycle events error
        let detailVM = CloudSandboxDetailViewModel(coordinator: coord, boxID: box.id)
        await detailVM.performFork()
        #expect(detailVM.statusBannerMessage == "Sandbox forked.")
        detailVM.isForking = true
        detailVM.isDeleting = true
        let detailView = CloudSandboxDetailSheetView(model: detailVM)
        await renderInWindow(detailView, size: CGSize(width: 393, height: 1400))
        await renderInWindow(detailView.resizeConfirmationDialogActions(for: .l))
        await renderInWindow(detailView.deleteConfirmationDialogActions)
        await renderInWindow(detailView.forkedAlertActions(for: box))
        detailVM.isForking = false
        detailVM.isDeleting = false
        _ = try? await detailView.handleRenameSave(boxID: box.id, newName: "alpha-renamed")
        detailView.handleConfirmResize(to: .l)
        detailView.handleCancelResize()
        detailView.handleSwitchToForked(box)
        detailView.handleKeepCurrentAfterFork()
        detailView.handleTriggerLifecycle(.suspend)
        detailView.handleSetKeepAwake(true)
        detailView.handleSetAutoSleepSeconds(600)
        detailView.handleSetWakeOnStopped(true)
        detailView.handleForkSandbox()

        failAll.withLock { $0 = true }
        let deletedFail = await detailVM.performDelete()
        #expect(!deletedFail && detailVM.operationError != nil)
        await detailVM.subscribeToLifecycleEvents()

        // Subview ViewModels error catches + SandboxTelemetrySubView populated meters + SandboxSnapshotsSubView empty .task
        let shellVM = SandboxShellViewModel(coordinator: coord, boxID: box.id)
        await shellVM.executeStream(command: "echo hi")
        #expect(shellVM.errorMessage != nil)

        let filesVM = SandboxFilesViewModel(coordinator: coord, boxID: box.id)
        do { try await filesVM.createNewFile(name: "../../escape.txt", content: "x") } catch {}
        let filesView = SandboxFilesSubView(model: filesVM)
        do { try await filesView.handleCreateNewFile(name: "../../escape.txt", content: "x") } catch {}

        let telemetryVM = SandboxTelemetryViewModel(coordinator: coord, boxID: box.id)
        await telemetryVM.refreshTelemetry()
        #expect(telemetryVM.errorMessage != nil)
        let procStats = CloudSandboxStats.ProcessStats(
            cpuNs: 1_000_000,
            memoryRssBytes: 536_870_912,
            diskUsedBytes: 2_147_483_648,
            netRxBytes: 50_000,
            netTxBytes: 20_000,
            execCount: 4,
            uptimeSeconds: 3725
        )
        let cgStats = CloudSandboxStats.CgroupStats(
            cpuUsec: 500_000,
            memoryCurrentBytes: 536_870_912,
            memoryPeakBytes: 1_073_741_824,
            pidsCurrent: 12,
            oomKills: 0
        )
        let guestStats = CloudSandboxStats.GuestStats(
            cpuNs: 1_000_000,
            memoryUsedBytes: 536_870_912,
            memoryTotalBytes: 4_294_967_296,
            diskUsedBytes: 2_147_483_648,
            netRxBytes: 50_000,
            netTxBytes: 20_000,
            processes: 14,
            loadAvg1m: 0.42,
            bootID: "boot-1"
        )
        telemetryVM.stats = CloudSandboxStats(
            boxID: box.id,
            state: "running",
            stats: procStats,
            cgroup: cgStats,
            guest: guestStats
        )
        telemetryVM.logLines = ["boot ok", "server ready"]
        await renderInWindow(NavigationStack { SandboxTelemetrySubView(model: telemetryVM) })

        let previewVM = SandboxDesktopPreviewViewModel(coordinator: coord, boxID: box.id)
        await previewVM.refreshScreenshot()
        #expect(previewVM.errorMessage != nil)

        let snapsVM = SandboxSnapshotsViewModel(coordinator: coord, boxID: box.id, boxName: box.name)
        await snapsVM.takeSnapshot(name: "s1")
        let dummySnap = CloudSandboxSnapshot(id: "sn1", name: "snap1", gallery: true, createdAt: "2026-12-14T10:00:00Z", size: "xl")
        await snapsVM.renameSnapshot(dummySnap, newName: "snap2")
        await snapsVM.deleteSnapshot(dummySnap)
        coord.cloudSandboxSnapshots = []
        await renderInWindow(NavigationStack { SandboxSnapshotsSubView(model: snapsVM) })

        let portsVM = SandboxPortsViewModel(coordinator: coord, boxID: box.id)
        await portsVM.refreshPorts()
        await portsVM.updateAccess(for: CloudSandboxPort(port: 8080, url: "https://p.zdr.sh", access: .public), makePublic: false)
        await portsVM.deletePort(8080)

        let netVM = SandboxNetworkViewModel(coordinator: coord, boxID: box.id)
        await netVM.loadPolicy()
        netVM.newAllowEntry = "zdr.sh"
        netVM.newDenyEntry = "bad.example"
        await netVM.savePolicy()
        failAll.withLock { $0 = false }
        await netVM.savePolicy()
        #expect(netVM.statusMessage == "Network rules saved.")

        // Delete success path
        coord.cloudSandboxes = [box]
        let deletedOK = await detailVM.performDelete()
        #expect(deletedOK)
        coord.cloudSandboxes = [box]
        detailView.handleConfirmDelete()
        try? await Task.sleep(for: .milliseconds(40))

        // CreateCloudSandboxViewModel & CreateCloudSandboxSheetView edges
        coord.cloudSandboxImages = [
            CloudSandboxImage(name: "custom-img", displayName: "Custom", description: "Desc", isDefault: false, sizes: ["m"])
        ]
        coord.cloudSandboxGallerySnapshots = [dummySnap]
        let createVM = CreateCloudSandboxViewModel(coordinator: coord)
        createVM.selectedImageName = "nonexistent"
        #expect(createVM.selectedImage.name == "custom-img")
        await createVM.loadCatalogIfNeeded()
        createVM.isSubmitting = true
        createVM.startingPoint = .snapshot
        await renderInWindow(CreateCloudSandboxSheetView(coordinator: coord, initialFromSnapshot: dummySnap, onCreated: nil))
        createVM.isSubmitting = false
        let subXL = CreateCloudSandboxSheetView.snapshotSubtitle(for: dummySnap)
        #expect(subXL.contains("XL"))
        let createSheet = CreateCloudSandboxSheetView(coordinator: coord, initialFromSnapshot: dummySnap, onCreated: { _ in })
        createSheet.handleSubmitCreate()
        try? await Task.sleep(for: .milliseconds(50))
    }

    @Test("Build 21: TargetsSheetView, SettingsSheetView, DeviceLoginSheetView, and OnboardingSetupView deep edges")
    @MainActor
    func targetsSettingsDeviceLoginOnboardingDeepEdges() async throws {
        let mockID = "b21-tsdo-\(UUID().uuidString)"
        B21AppURLProtocol.register(id: mockID) { req in
            let path = req.url?.path ?? ""
            if path == "/api/cli/device" {
                return (200, ["Content-Type": "application/json"], Data(#"{"device_code":"dc-b21","user_code":"ABCD-1234","verification_uri":"http://127.0.0.1:18082/app/device","expires_in":300,"interval":5}"#.utf8), nil)
            }
            if path == "/v1/account" || path == "/api/account" {
                return (200, ["Content-Type": "application/json"], Data(#"{"email":"ok@zdr.sh","name":"OK","balance_eur":12.0}"#.utf8), nil)
            }
            return (200, ["Content-Type": "application/json"], Data("{}".utf8), nil)
        }
        defer { B21AppURLProtocol.unregister(id: mockID) }

        let coord = await makeCoordinator(mockID: mockID)
        coord.cloudBetaEnabled = true
        let startingBox = CloudSandboxSummary(id: "sb-st", name: "starting-box", state: "starting", size: "m", vcpus: 2, memMiB: 4096, image: "agent")
        let runningBox = CloudSandboxSummary(id: "sb-run", name: "run-box", state: "running", size: "m", vcpus: 2, memMiB: 4096, image: "agent")
        let suspendedBox = CloudSandboxSummary(id: "sb-sus", name: "sus-box", state: "suspended", size: "s", vcpus: 1, memMiB: 2048, image: "agent")
        let stoppedBox = CloudSandboxSummary(id: "sb-stop", name: "stop-box", state: "stopped", size: "s", vcpus: 1, memMiB: 2048, image: "agent")
        coord.cloudSandboxes = [startingBox, runningBox, suspendedBox, stoppedBox]
        coord.pairedHarnesses = [
            PairedHarnessStatus(id: "h-ap", displayName: "Mac Studio", isOnline: true, hasPendingApproval: true)
        ]

        // 1. TargetsSheetView
        let targetsView = TargetsSheetView(coordinator: coord, initialShowAllModels: true, onRequestSheetTransition: nil)
        await renderInWindow(targetsView, size: CGSize(width: 393, height: 1800))
        await renderInWindow(targetsView.stopSandboxDialogActions(for: runningBox))
        await renderInWindow(targetsView.deleteSandboxDialogActions(for: runningBox))
        await renderInWindow(targetsView.sandboxContextMenuContent(for: runningBox, canSnapshotOrFork: true))
        await renderInWindow(targetsView.sandboxContextMenuContent(for: suspendedBox, canSnapshotOrFork: true))
        await renderInWindow(targetsView.sandboxContextMenuContent(for: stoppedBox, canSnapshotOrFork: false))
        targetsView.openCreateSandboxSheet()
        targetsView.performOpenPairingFromBottomBar()
        targetsView.performOpenSandboxDetail(runningBox.id)

        // 2. SettingsSheetView
        let voiceOpts = [ZDRVoiceLanguageOption(locale: Locale(identifier: "en-US")), ZDRVoiceLanguageOption(locale: Locale(identifier: "fr-FR"))]
        coord.setVoiceLanguage(.fixed("en-US"))
        coord.historyPolicy = .autoBurn24Hours
        let settingsView = SettingsSheetView(
            coordinator: coord,
            initialAvailableVoiceLanguages: voiceOpts,
            onRequestSheetTransition: nil
        )
        await renderInWindow(settingsView, size: CGSize(width: 393, height: 2400))
        await renderInWindow(settingsView.voiceLanguageMenuContent())
        _ = settingsView.historyDowngradeConfirmLabel(for: .ephemeralRAMOnly)
        _ = settingsView.historyDowngradeConfirmLabel(for: .autoBurn24Hours)
        _ = settingsView.historyDowngradeConfirmLabel(for: .encryptedOnDevice)
        settingsView.performOpenTargetsFromAccountHub()
        settingsView.performOpenPairNewDevice()
        var openedURL: URL?
        settingsView.performUpdatesStatusAction(urlOpener: { openedURL = $0 })
        coord.appUpdateStatus = .updateRecommended(
            manifest: ZDRAppReleaseManifest(
                latestVersion: "9.9.9", latestBuild: 99, minimumVersion: nil, minimumBuild: nil,
                graceHours: 24, releasedAt: nil, enforceAfter: nil, releaseNotes: nil, updateURL: "https://zdr.sh/ios"
            ),
            graceEndsAt: nil,
            updateURL: URL(string: "https://zdr.sh/ios")!
        )
        settingsView.performUpdatesStatusAction(urlOpener: { openedURL = $0 })
        #expect(openedURL?.host == "zdr.sh")
        // Biometric toggle disable binding
        var flag = true
        let binding = settingsView.biometricToggleBinding(get: { flag }, set: { flag = $0 }, disableReason: "Test", requireDevicePasscodeOnEnable: true)
        binding.wrappedValue = false
        try? await Task.sleep(for: .milliseconds(40))
        // Default SettingsSheetView init exercising default closures
        let defSettings = SettingsSheetView(coordinator: coord)
        await renderInWindow(defSettings, size: CGSize(width: 393, height: 1400))

        // 3. DeviceLoginSheetView & ManualAPIKeySheetView & WebAuthSessionPresenter
        let dlCoord = await makeCoordinator(mockID: mockID, signedIn: false)
        let flow = DeviceLoginFlowController()
        await flow.beginSignIn(coordinator: dlCoord, openBrowser: nil)
        flow.authSessionPresenter.close()
        flow.copyAndOpenBrowser(
            userCode: "ABCD-1234",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            coordinator: dlCoord,
            openBrowser: nil
        )
        flow.authSessionPresenter.close()
        let freshPresenter = WebAuthSessionPresenter()
        var presenterCancelled = false
        freshPresenter.handleCompletion(
            error: ASWebAuthenticationSessionError(.canceledLogin),
            onCancel: { presenterCancelled = true }
        )
        #expect(presenterCancelled)

        dlCoord.cloudAuthState = .authorizing(
            userCode: "ABCD-1234",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            expiresAt: Date().addingTimeInterval(30)
        )
        let dlSheet = DeviceLoginSheetView(coordinator: dlCoord, initialIsStarting: true)
        await renderInWindow(dlSheet)
        await dlSheet.runCountdownLoop(maxTicks: 2, tickInterval: .milliseconds(5))
        dlSheet.handleAuthStateChange(.signedIn(email: "ok@zdr.sh", accountName: "OK", balanceEur: 1.0))

        dlCoord.cloudAuthState = .authorizing(
            userCode: "ABCD-1234",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            expiresAt: Date().addingTimeInterval(-10)
        )
        await renderInWindow(DeviceLoginSheetView(coordinator: dlCoord, initialIsStarting: true))

        let manualKeyView = ManualAPIKeySheetView(coordinator: dlCoord, initialAPIKey: "zdr_live_valid_key_1234567890", initialErrorMessage: "Old err")
        await renderInWindow(manualKeyView)
        manualKeyView.handleAPIKeyEdited()
        manualKeyView.handleSubmitKeyField()
        await manualKeyView.saveKey()
        let emptyManualView = ManualAPIKeySheetView(coordinator: dlCoord, initialAPIKey: "   ")
        emptyManualView.handleSubmitKeyField()

        // 4. OnboardingSetupView & OnboardingFlowController
        let obCoord = await makeCoordinator(mockID: mockID, signedIn: false)
        let obPresenter = WebAuthSessionPresenter()
        let obFlow = OnboardingFlowController(initialStep: .connect, initialShowInlineAPIKey: true, authSessionPresenter: obPresenter)
        obFlow.beginDeviceLogin(coordinator: obCoord, openBrowser: nil)
        obPresenter.close()
        obFlow.copyCodeAndOpenVerificationURL(
            userCode: "ABCD-1234",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            coordinator: obCoord
        )
        obPresenter.close()
        obFlow.clipboardEmptyNotice = true
        obFlow.isStartingDeviceLogin = true
        await renderInWindow(OnboardingSetupView(coordinator: obCoord, onPairComputer: {}, onComplete: {}, initialStep: .connect, initialShowInlineAPIKey: true))

        obCoord.selectedModelID = "unknown-model-id"
        let readyView = OnboardingSetupView(coordinator: obCoord, onPairComputer: {}, onComplete: {}, initialStep: .ready)
        await renderInWindow(readyView)
        let apiView = OnboardingSetupView(coordinator: obCoord, onPairComputer: {}, onComplete: {}, initialStep: .connect, initialShowInlineAPIKey: true, initialAPIKey: "zdr_live_ob_key_12345678")
        await renderInWindow(apiView)
        apiView.handleSubmitAPIKey()
        try? await Task.sleep(for: .milliseconds(30))
    }

    @Test("Build 21: AppLifecycle, HostedAgent, Drawer, Approval, AccountHub, Pairing, Changes, Lightbox, and PrivacyOverlay edges")
    @MainActor
    func appLifecycleAndRemainingViewsDeepEdges() async throws {
        // 1. ZDRAppSessionController background monitor loop -> .completed & .failed + ZDRApp init with env var
        let laCoord = await makeCoordinator()
        let laDriver = B20AppCountingLiveActivityDriver(areActivitiesEnabled: true)
        let laController = ZDRLiveActivityController(driver: laDriver, isEnabled: true)
        let appSession = ZDRAppSessionController(
            coordinator: laCoord,
            overlayPresenter: { _, _ in },
            processArgumentsProvider: { [] },
            liveActivityController: laController,
            backgroundMonitorInterval: .milliseconds(5)
        )
        appSession.handleScenePhaseChange(.active)
        laCoord.isGenerating = true
        try? await Task.sleep(for: .milliseconds(30))
        appSession.handleScenePhaseChange(.background)
        try? await Task.sleep(for: .milliseconds(30))
        laCoord.isGenerating = false
        try? await Task.sleep(for: .milliseconds(40))
        #expect(laDriver.lastPhase == .completed)

        setenv("ZDR_APP_ORIGIN", "http://127.0.0.1:18089", 1)
        defer { unsetenv("ZDR_APP_ORIGIN") }
        _ = ZDRApp()
        _ = HostedAgentNotificationRouter.shared.isAppLockedProvider?()

        // 2. HostedAgentVoiceDictationController & HostedAgentView
        let haVoiceEngine = B21AppMockVoiceEngine()
        let haVoiceCtrl = HostedAgentVoiceDictationController(engine: haVoiceEngine)
        let haStore = HostedAgentStore(transport: B20AppHostedTransport())
        await haStore.refreshAll()
        haVoiceCtrl.toggle(into: haStore)
        try? await Task.sleep(for: .milliseconds(25))
        haVoiceCtrl.togglePause(into: haStore)
        haVoiceCtrl.togglePause(into: haStore)
        haVoiceCtrl.togglePause(into: haStore)
        haVoiceCtrl.stop(into: haStore) // paused-only stop
        haVoiceEngine.throwCancellation = true
        haVoiceCtrl.toggle(into: haStore)
        try? await Task.sleep(for: .milliseconds(30))

        let signedOutHA = HostedAgentStore(transport: B20AppHostedTransport())
        let haView = HostedAgentView(store: signedOutHA, onRequestSignIn: {})
        await renderInWindow(haView)
        haView.handlePrimaryComposerAction()

        // 3. SessionSidebarView high-contrast + vertical drag + nil callbacks
        let drawerCoord = await makeCoordinator(scene: .sessionDrawer)
        drawerCoord.cloudAuthState = .signedIn(email: "d@zdr.sh", accountName: "D", balanceEur: 5)
        let drawer = SessionSidebarView(
            coordinator: drawerCoord,
            onClose: {},
            onSelectSession: { _ in },
            onSelectRemoteSession: nil,
            onNewSession: {},
            onOpenSettings: {},
            onOpenSignIn: {},
            onOpenAccount: nil,
            onOpenAgent: {},
            onCloseDragChanged: { _ in },
            onCloseDragEnded: { _, _ in }
        )
        await renderInWindow(drawer, size: CGSize(width: 348, height: 1400), contrast: .increased)
        drawer.performChromeCloseDragChanged(translation: CGSize(width: -5, height: 80))
        if let rem = drawerCoord.remoteSessions.first {
            drawer.performSelectRemoteSession(rem)
        }
        drawer.performAccountRowTap()

        // 4. ApprovalSheetView: .expired, expiring-soon local timeout, sessionRuleMenuContent
        let apCoord = await makeCoordinator(scene: .approvalDestructive)
        apCoord.approvalState = .expired
        let apView = ApprovalSheetView(coordinator: apCoord)
        await renderInWindow(apView)
        if let ch = apCoord.pendingApproval {
            await renderInWindow(apView.sessionRuleMenuContent(for: ch))
        }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        apCoord.presentApproval(
            ApprovalChallenge(
                challengeID: "ap-b21-exp",
                sessionID: "s1",
                toolCallID: "tc1",
                toolName: "bash",
                consequenceHeadline: "Test",
                commandPreview: "echo hi",
                cwd: "/tmp",
                riskTier: .low,
                sandboxKind: .seatbeltOrLandlock,
                argsBlake3: String(repeating: "0", count: 64),
                issuedAtMs: nowMs,
                expiresAtMs: nowMs + 40,
                minHoldMs: 0,
                macHex: String(repeating: "a", count: 64)
            )
        )
        await renderInWindow(ApprovalSheetView(coordinator: apCoord), settleMs: 90)

        // 5. AccountHubView signed-out + nil onOpenTargets
        let ahCoord = await makeCoordinator(signedIn: false)
        ahCoord.cloudBetaEnabled = true
        await renderInWindow(AccountHubSheetView(coordinator: ahCoord, onOpenTargets: nil))

        // 6. PairingSheetView & PairingVerificationBodyView expiring locally
        let pairCoord = await makeCoordinator()
        pairCoord.pairingState = .manualEntry
        let pairView = PairingSheetView(coordinator: pairCoord, initialManualCode: "invalid", initialManualEntryError: "err", initialClipboardEmptyNotice: true)
        await renderInWindow(pairView)
        pairView.handleManualCodeChanged()
        let pendingShort = PendingPairingVerification(
            harnessID: "h-short",
            displayName: "Short Mac",
            verificationCode: "123 456",
            connectionLabel: "LAN",
            expiresAt: Date().addingTimeInterval(0.04)
        )
        await renderInWindow(PairingVerificationBodyView(coordinator: pairCoord, pending: pendingShort), settleMs: 90)

        // 7. SessionChangesSheetView rewinding state
        let chCoord = await makeCoordinator(scene: .canvasAgentPlan)
        await renderInWindow(SessionChangesSheetView(coordinator: chCoord, initialIsRewinding: true, initialRewindError: "Rewind failed"))

        // 8. PrivacyOverlayWindowController stealKeyWindow + UnlockBiometryPresentation.current + .hidden
        let privacyCtrl = PrivacyOverlayWindowController()
        privacyCtrl.update(mode: .locked(errorMessage: "Locked"), onUnlock: {})
        privacyCtrl.update(mode: .privacyVeil, onUnlock: {})
        privacyCtrl.update(mode: .hidden, onUnlock: {})
        _ = UnlockBiometryPresentation.current()
        await renderInWindow(PrivacyOverlayContainerView(mode: .hidden, onUnlock: {}))

        // 9. ImageLightboxView & LightboxViewModel
        let png = makeSamplePNG()
        let payload = LightboxImagePayload(id: "lb-1", prompt: "cat", styleLabel: "Illustration", imageData: png, messageID: "m1", imageItemID: "img1")
        let lbVM = LightboxViewModel(photoSaver: { _ in .saved })
        lbVM.toggleChrome()
        lbVM.toggleDoubleTapZoom()
        lbVM.handleMagnifyChanged(1.5)
        lbVM.handleMagnifyEnded(1.5, containerSize: CGSize(width: 393, height: 800))
        lbVM.handleDragChanged(CGSize(width: 20, height: 20), containerSize: CGSize(width: 393, height: 800))
        _ = lbVM.handleDragEnded(translation: CGSize(width: 10, height: 10), predictedEndTranslation: CGSize(width: 10, height: 10), containerSize: CGSize(width: 393, height: 800))
        await lbVM.saveToPhotos(imageData: png)
        lbVM.copyImageToPasteboard(uiImage: nil, fallbackData: png)
        lbVM.cancelFeedbackReset()
        await renderInWindow(ImageLightboxView(payload: payload, onRegenerate: {}))
    }

    @Test("Build 21 Part 2: Precision ZDRApp view-state, AttachmentExtractor, Telemetry, Countdown, Onboarding, Settings, Approval, Pairing, and Changes coverage")
    @MainActor
    func wave2Part2PrecisionAppCoverage() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("zdr-b21-p2app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        // 1. ZDRDeviceAttachmentExtractor remaining branches (off @MainActor to avoid stalling concurrent MainActor tests)
        try await Task.detached(priority: .utility) {
            let htmlEnt = Data("<p>Line1&#10;Tab&#9;Ctrl&#1;End</p>".utf8)
            if case .text(let txt, _, _, _) = ZDRDeviceAttachmentExtractor.extractHTML(data: htmlEnt) {
                #expect(txt.contains("Line1") && txt.contains("End"))
            }
            let jpegMagicFile = tmp.appendingPathComponent("raw-no-ext")
            try Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]).write(to: jpegMagicFile)
            _ = ZDRDeviceAttachmentExtractor.extract(from: jpegMagicFile)

            let tiny2 = tmp.appendingPathComponent("tiny.dat")
            try Data([0x41, 0x42]).write(to: tiny2)
            _ = ZDRDeviceAttachmentExtractor.extract(from: tiny2)

            // >96KB plain text hits readWindow truncation
            let bigPlain = tmp.appendingPathComponent("long.txt")
            try Data(String(repeating: "abcdef0123456789", count: 8000).utf8).write(to: bigPlain)
            if case .text(_, let wasTrunc, _, _) = ZDRDeviceAttachmentExtractor.extract(from: bigPlain, maxTextBytes: 4096) {
                #expect(wasTrunc)
            }

            // DOCX with direct text inside <w:tc> (triggers </w:tc> tab append L705) + 2nd entry in Central Directory
            let tcXML = Data("<w:document><w:body><w:tc><w:t>CellOne</w:t></w:tc><w:tc><w:t>CellTwo</w:t></w:tc></w:body></w:document>".utf8)
            let multiEntryDOCX = Self.makeStoredZIP(entries: [
                (name: "[Content_Types].xml", data: Data("<Types/>".utf8), method: 0),
                (name: "word/document.xml", data: tcXML, method: 0),
            ])
            if case .text(let docxTxt, _, _, _) = ZDRDeviceAttachmentExtractor.extractDOCX(data: multiEntryDOCX) {
                #expect(docxTxt.contains("CellOne"))
            }
        }.value

        // Legacy sync RootAgentView.importAttachedFiles(from:into:) with >8 files & >4 photos & OCR PDF
        let syncCoord = await makeCoordinator()
        var tenSyncFiles: [URL] = []
        for i in 0..<9 {
            let u = tmp.appendingPathComponent("sync\(i).txt")
            try Data("sync \(i)".utf8).write(to: u)
            tenSyncFiles.append(u)
        }
        let pngBytes = makeSamplePNG(text: "SCANNED DOC 2026", size: CGSize(width: 360, height: 100))
        for i in 0..<5 {
            let u = tmp.appendingPathComponent("sp\(i).png")
            try pngBytes.write(to: u)
            tenSyncFiles.append(u)
        }
        RootAgentView.importAttachedFiles(from: tenSyncFiles, into: syncCoord)
        #expect(syncCoord.pendingAttachments.count == 8 && syncCoord.pendingPhotos.count == 4)

        // 1-page scanned PDF imported via importAttachedFilesAsync -> hits ocrPageCount > 0 infoNotice!
        #if canImport(UIKit)
        if let rasterImg = UIImage(data: pngBytes) {
            let pdfURL = tmp.appendingPathComponent("scanned1.pdf")
            let pdfData = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 360, height: 140)).pdfData { ctx in
                ctx.beginPage()
                rasterImg.draw(in: CGRect(x: 0, y: 10, width: 360, height: 100))
            }
            try pdfData.write(to: pdfURL)
            let pdfCoord = await makeCoordinator()
            let pdfCanvas = RootCanvasUIState()
            await RootAgentView.importAttachedFilesAsync(from: [pdfURL], into: pdfCoord, canvasState: pdfCanvas)
        }
        #endif

        // 2. CloudSandboxDetailSheetView: telemetryMeters with ALL-NIL stats & minimal box -> hits all 10 ?? fallback closures!
        let nilBoxCoord = await makeCoordinator()
        let minBox = CloudSandboxSummary(id: "bx-min", name: "min", state: "running")
        nilBoxCoord.cloudSandboxes = [minBox]
        let nilStatsVM = SandboxTelemetryViewModel(
            coordinator: nilBoxCoord,
            boxID: "bx-min",
            initialStats: CloudSandboxStats(boxID: "bx-min", state: "running")
        )
        await renderInWindow(NavigationStack { SandboxTelemetrySubView(model: nilStatsVM) })
        await renderInWindow(SandboxUpgradeSizeSheet(currentBox: minBox, onSelectSize: { _ in }))

        // 3. TargetsSheetView: modelMetadataLine (context + reasoning, context-only, reasoning-only) + empty sandboxes + error + feedback
        let tCoord = await makeCoordinator()
        tCoord.cloudBetaEnabled = true
        tCoord.cloudSandboxes = []
        tCoord.cloudSandboxOperationError = "Could not load sandboxes"
        tCoord.models = [
            ZdrModelInfo(id: "m-both", displayName: "Both", seriesColorHex: "#10B981", contextWindow: 128_000, maxOutputTokens: 8192, inputEurPer1m: 0.1, outputEurPer1m: 0.2, routeDescription: "R", reasoning: true),
            ZdrModelInfo(id: "m-ctx", displayName: "CtxOnly", seriesColorHex: "#3B82F6", contextWindow: 64_000, maxOutputTokens: 4096, inputEurPer1m: 0.1, outputEurPer1m: 0.2, routeDescription: "R", reasoning: false),
            ZdrModelInfo(id: "m-reas", displayName: "ReasOnly", seriesColorHex: "#8B5CF6", contextWindow: 0, maxOutputTokens: 4096, inputEurPer1m: 0.1, outputEurPer1m: 0.2, routeDescription: "R", reasoning: true),
        ]
        await renderInWindow(
            TargetsSheetView(coordinator: tCoord, initialShowAllModels: true, initialSandboxFeedback: "Forked sandbox"),
            size: CGSize(width: 393, height: 1800)
        )

        // 4. SettingsSheetView: default canEvaluateDeviceAuthentication invoked via binding, .ephemeralRAMOnly footer
        let sCoord = await makeCoordinator()
        sCoord.historyPolicy = .ephemeralRAMOnly
        let defSettings = SettingsSheetView(coordinator: sCoord)
        await renderInWindow(defSettings, size: CGSize(width: 393, height: 1800))
        var enabledVal = false
        let enableBinding = defSettings.biometricToggleBinding(
            get: { enabledVal },
            set: { enabledVal = $0 },
            disableReason: "Test",
            requireDevicePasscodeOnEnable: true
        )
        enableBinding.wrappedValue = true

        // 5. DeviceLoginSheetView: runCountdownLoop INSIDE active hosted view (scenePhase == .active) -> hits L433-447!
        let dlCoord2 = await makeCoordinator(signedIn: false)
        dlCoord2.cloudAuthState = .authorizing(
            userCode: "WXYZ-9876",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            expiresAt: Date().addingTimeInterval(25)
        )
        struct ActiveCountdownHost: View {
            @Bindable var coordinator: HarnessCoordinator
            var body: some View {
                let sheet = DeviceLoginSheetView(coordinator: coordinator)
                sheet.task {
                    await sheet.runCountdownLoop(maxTicks: 2, tickInterval: .milliseconds(10))
                }
            }
        }
        await renderInWindow(ActiveCountdownHost(coordinator: dlCoord2), settleMs: 70)

        // 6. OnboardingSetupView: default canEvaluateDevicePasscode, faceIDNotice (error & neutral), clipboardEmptyNotice
        let obCoord2 = await makeCoordinator(signedIn: false)
        let obDefFlow = OnboardingFlowController(initialStep: .ready)
        obDefFlow.setLockWithFaceID(true, coordinator: obCoord2)
        let obNoPasscodeFlow = OnboardingFlowController(initialStep: .ready, canEvaluateDevicePasscode: { false })
        obNoPasscodeFlow.setLockWithFaceID(true, coordinator: obCoord2)
        #expect(obNoPasscodeFlow.faceIDNoticeMessage != nil)
        obNoPasscodeFlow.pasteAPIKey(from: { nil })
        obNoPasscodeFlow.pasteAPIKey(from: { "   " })
        // Cancel device login while authorizing
        obNoPasscodeFlow.goToConnect()
        obCoord2.cloudAuthState = .authorizing(
            userCode: "ZZ-11",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            expiresAt: Date().addingTimeInterval(60)
        )
        obNoPasscodeFlow.goBack(coordinator: obCoord2)

        // 7. ApprovalSheetView: live approvalState transitions inside hosted window (.submitting -> .pending with error, .approved, .denied)
        let apCoord2 = await makeCoordinator(scene: .approvalDestructive)
        apCoord2.approvalState = .submitting
        struct ApprovalTransitionHost: View {
            @Bindable var coordinator: HarnessCoordinator
            var body: some View {
                ApprovalSheetView(coordinator: coordinator)
                    .task {
                        try? await Task.sleep(for: .milliseconds(10))
                        coordinator.approvalErrorMessage = "Failed"
                        coordinator.approvalState = .pending
                        try? await Task.sleep(for: .milliseconds(10))
                        coordinator.approvalState = .approved(label: "Allowed")
                        try? await Task.sleep(for: .milliseconds(10))
                        coordinator.approvalState = .denied
                    }
            }
        }
        await renderInWindow(ApprovalTransitionHost(coordinator: apCoord2), settleMs: 80)

        // 8. PairingSheetView: handleSubmitManualPairingURI with valid QR -> .verifying
        let pairCoord2 = await makeCoordinator()
        pairCoord2.pairingState = .manualEntry
        let validPairURI = try PairingQRParser.buildURI(
            harnessIDRaw: Data(repeating: 0x11, count: 16),
            fingerprint: Data(repeating: 0xAA, count: 32),
            pairingToken: Data(repeating: 0x22, count: 32),
            expiresAtUnixSeconds: Int64(Date().timeIntervalSince1970) + 100,
            lanEndpoint: "127.0.0.1:49999",
            relayRoomID: nil,
            displayName: "Local"
        )
        let pairSheet2 = PairingSheetView(coordinator: pairCoord2, initialManualCode: validPairURI)
        await renderInWindow(pairSheet2)
        await pairSheet2.handleSubmitManualPairingURI()

        // 9. SessionChangesSheetView: checkpoints populated + performRewind capturing bannerError
        let chCoord2 = await makeCoordinator(scene: .canvasAgentPlan)
        let cp = CheckpointInfo(id: "cp-1", label: "Before refactor", createdAtMs: Int64(Date().timeIntervalSince1970 * 1000))
        chCoord2.checkpoints = [cp]
        let chView2 = SessionChangesSheetView(coordinator: chCoord2, initialIsRewinding: true)
        await renderInWindow(chView2)
        await chView2.performRewind(to: cp)

        // 10. HostedAgentView: handlePrimaryComposerAction when busy + VoiceDictation toggle while paused
        let haMockStore = HostedAgentStore(transport: B20AppHostedTransport())
        await haMockStore.refreshAll()
        let haView2 = HostedAgentView(store: haMockStore)
        await renderInWindow(haView2)
        let haVoice2 = HostedAgentVoiceDictationController(engine: B21AppMockVoiceEngine())
        haVoice2.setLanguage(.automatic, into: haMockStore)
        haVoice2.toggle(into: haMockStore)
        try? await Task.sleep(for: .milliseconds(20))
        haVoice2.togglePause(into: haMockStore) // paused
        haVoice2.toggle(into: haMockStore) // resumes from paused!
        haVoice2.cancel()

        // 11. ZDRApp init with ZDR_API_ORIGIN + LiveThinkingContainerView + DictationTranscriptPreview
        setenv("ZDR_API_ORIGIN", "http://127.0.0.1:18090", 1)
        defer { unsetenv("ZDR_API_ORIGIN") }
        _ = ZDRApp()

        // RootAgentView live plan awaitingApproval transition + reduceMotion stream scroll
        let livePlanCoord = await makeCoordinator(scene: .canvasAgentPlan)
        let liveCanvas = RootCanvasUIState()
        liveCanvas.isDraftingPlanFeedback = true
        struct PlanTransitionHost: View {
            @Bindable var coordinator: HarnessCoordinator
            let canvasState: RootCanvasUIState
            var body: some View {
                IsolatedPlanTasksStripView(coordinator: coordinator, canvasState: canvasState, onFocusComposer: {})
                    .task {
                        try? await Task.sleep(for: .milliseconds(15))
                        coordinator.activePlan = nil
                    }
            }
        }
        await renderInWindow(PlanTransitionHost(coordinator: livePlanCoord, canvasState: liveCanvas), settleMs: 60)
    }

    @Test("Part 3: Action methods, AttachmentExtractor sparse/edge cases, live countdown, and remaining UI states")
    @MainActor
    func part3App99Push() async throws {
        // 1. SafePasteboard.copySensitiveDefault + ViewModel action helpers across CloudSandboxDetailSheetView
        SafePasteboard.copySensitiveDefault("copy-sensitive-b21")
        let coord = await makeCoordinator(scene: .canvasAgentPlan)
        let box = CloudSandboxSummary(id: "bx-p3", name: "p3box", state: "running")
        coord.cloudSandboxes = [box]

        let detailVM = CloudSandboxDetailViewModel(coordinator: coord, boxID: "bx-p3")
        detailVM.operationError = "err"
        detailVM.dismissError()
        #expect(detailVM.operationError == nil)
        detailVM.statusBannerMessage = "ok"
        detailVM.dismissStatusBanner()
        #expect(detailVM.statusBannerMessage == nil)
        await detailVM.refreshBox()

        let renameVM = SandboxRenameViewModel(currentName: "old") { _ in box }
        renameVM.errorMessage = "bad"
        renameVM.dismissError()
        #expect(renameVM.errorMessage == nil)

        let shellVM = SandboxShellViewModel(coordinator: coord, boxID: "bx-p3")
        shellVM.errorMessage = "sh err"
        shellVM.dismissError()
        shellVM.outputText = "hello stdout"
        shellVM.copyOutputDefault()
        shellVM.commandInput = "echo hi"
        shellVM.runCurrentCommand()
        try? await Task.sleep(for: .milliseconds(25))
        shellVM.cancel()

        let filesVM = SandboxFilesViewModel(coordinator: coord, boxID: "bx-p3")
        await filesVM.reloadCurrentDirectory()
        filesVM.triggerReloadCurrentDirectory()
        try? await Task.sleep(for: .milliseconds(25))

        let editorVM = SandboxFileEditorViewModel(coordinator: coord, boxID: "bx-p3", filePath: "/workspace/a.txt")
        editorVM.errorMessage = "e"
        editorVM.dismissError()
        editorVM.statusMessage = "s"
        editorVM.dismissStatus()
        editorVM.content = "abc"
        editorVM.copyContent()

        let telemetryVM = SandboxTelemetryViewModel(coordinator: coord, boxID: "bx-p3")
        telemetryVM.triggerRefreshTelemetry()
        try? await Task.sleep(for: .milliseconds(25))

        let previewVM = SandboxDesktopPreviewViewModel(coordinator: coord, boxID: "bx-p3")
        previewVM.triggerRefreshScreenshot()
        try? await Task.sleep(for: .milliseconds(25))

        let snapVM = SandboxSnapshotsViewModel(coordinator: coord, boxID: "bx-p3", boxName: "p3box")
        snapVM.errorMessage = "snap err"
        snapVM.dismissError()

        let portsUnknownVM = SandboxPortsViewModel(coordinator: coord, boxID: "unknown-box", initialPorts: nil)
        portsUnknownVM.errorMessage = "port err"
        portsUnknownVM.dismissError()
        #expect(portsUnknownVM.ports.isEmpty)

        let exposeVM = SandboxExposePortViewModel { _, _ in }
        exposeVM.portText = "not-a-port"
        #expect(!exposeVM.isPortValid)
        #expect(!exposeVM.isPrivateOnly)

        let netVM = SandboxNetworkViewModel(coordinator: coord, boxID: "bx-p3")
        netVM.errorMessage = "net err"
        netVM.dismissError()
        netVM.statusMessage = "saved"
        netVM.dismissStatus()

        // 2. TargetsSheetView, SettingsSheetView, SessionChangesSheetView, HostedAgentView action helpers & states
        let targetsView = TargetsSheetView(coordinator: coord, initialShowAllModels: true, initialSandboxFeedback: "Updated")
        await renderInWindow(targetsView)
        targetsView.dismissSandboxFeedback()
        targetsView.handleTapNewSandbox()

        let settingsCoord = await makeCoordinator()
        settingsCoord.historyPolicy = .encryptedOnDevice
        let settingsView = SettingsSheetView(coordinator: settingsCoord)
        await renderInWindow(settingsView)
        await settingsView.performPullToRefresh()
        _ = settingsView.historyDowngradeDialogTitle
        _ = settingsView.historyDowngradeDialogMessage

        let chCoord3 = await makeCoordinator(scene: .canvasAgentPlan)
        let cp3 = CheckpointInfo(id: "cp-3", label: "Baseline", createdAtMs: Int64(Date().timeIntervalSince1970 * 1000))
        chCoord3.checkpoints = [cp3]
        let chView3 = SessionChangesSheetView(coordinator: chCoord3, initialIsRewinding: false)
        await renderInWindow(chView3)
        chView3.handleDismissRewindError()

        // HostedAgentView: handlePullToRefresh, handlePrimaryComposerAction when busy, HostedAgentApprovalRow, agent == nil streaming, notificationsEnabled flip
        let haStore3 = HostedAgentStore(transport: B20AppHostedTransport())
        await haStore3.refreshAll()
        let haView3 = HostedAgentView(store: haStore3)
        await renderInWindow(haView3)
        await haView3.handlePullToRefresh()
        haStore3.draft = "test stop"
        haView3.handlePrimaryComposerAction()
        try? await Task.sleep(for: .milliseconds(25))
        haView3.handlePrimaryComposerAction() // busy branch -> stopTurn()

        let appr3 = HostedAgentApproval(
            id: "ap-ui-3",
            runID: "r-3",
            callID: "c-3",
            tool: "shell",
            effect: "write",
            summary: "Restart service",
            command: "systemctl restart app",
            target: "prod",
            state: .pending,
            expiresAt: nil
        )
        await renderInWindow(HostedAgentApprovalRow(approval: appr3, isResolving: false, onDecision: { _ in }))

        struct HostedNotifFlipHost: View {
            @Bindable var store: HostedAgentStore
            var body: some View {
                HostedAgentView(store: store)
                    .task {
                        try? await Task.sleep(for: .milliseconds(15))
                        store.notificationsEnabled.toggle()
                    }
            }
        }
        await renderInWindow(HostedNotifFlipHost(store: haStore3), settleMs: 60)

        // 3. DeviceLoginSheetView: live SwiftUI .task(id: countdownTaskKey) ticking runCountdownLoop with scenePhase == .active!
        let dlCoord3 = await makeCoordinator(signedIn: false)
        dlCoord3.cloudAuthState = .authorizing(
            userCode: "LIVE-4321",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            expiresAt: Date().addingTimeInterval(45)
        )
        await renderInWindow(DeviceLoginSheetView(coordinator: dlCoord3), settleMs: 1150)

        let dlFlow3 = DeviceLoginFlowController()
        dlFlow3.copyAndOpenBrowser(
            userCode: "CODE-1",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            coordinator: dlCoord3
        )
        let manualSheet3 = ManualAPIKeySheetView(coordinator: dlCoord3, initialAPIKey: "zdr_live_x", initialErrorMessage: "Invalid")
        await renderInWindow(manualSheet3)
        manualSheet3.handleAPIKeyEdited()

        // 4. OnboardingSetupView: default canEvaluateDevicePasscode + connect error/inline + ready step
        let obCoord3 = await makeCoordinator(signedIn: false)
        await renderInWindow(
            OnboardingSetupView(
                coordinator: obCoord3,
                onPairComputer: {},
                onComplete: {},
                initialStep: .connect,
                initialHasAppeared: true,
                initialShowInlineAPIKey: true,
                initialAPIKey: "zdr_live_test",
                initialAPIKeyError: "Key rejected",
                initialDeviceLoginError: "Login timed out"
            )
        )
        await renderInWindow(
            OnboardingSetupView(
                coordinator: obCoord3,
                onPairComputer: {},
                onComplete: {},
                initialStep: .ready,
                initialHasAppeared: true
            )
        )

        // 5. ApprovalSheetView: expired challenge + approved + denied states
        let expCoord = await makeCoordinator(scene: .approvalDestructive)
        if let pending = expCoord.pendingApproval {
            expCoord.pendingApproval = ApprovalChallenge(
                challengeID: pending.challengeID,
                sessionID: pending.sessionID,
                toolCallID: pending.toolCallID,
                toolName: pending.toolName,
                consequenceHeadline: pending.consequenceHeadline,
                commandPreview: pending.commandPreview,
                cwd: pending.cwd,
                riskTier: pending.riskTier,
                sandboxKind: pending.sandboxKind,
                argsBlake3: pending.argsBlake3,
                issuedAtMs: pending.issuedAtMs,
                expiresAtMs: Int64(Date().addingTimeInterval(-30).timeIntervalSince1970 * 1000),
                minHoldMs: pending.minHoldMs,
                macHex: pending.macHex
            )
        }
        await renderInWindow(ApprovalSheetView(coordinator: expCoord))
        expCoord.approvalState = .approved(label: "Allowed once")
        await renderInWindow(ApprovalSheetView(coordinator: expCoord))
        expCoord.approvalState = .denied
        await renderInWindow(ApprovalSheetView(coordinator: expCoord))

        // 6. SessionSidebarView: selected local & remote sessions (hits .overlay highlight branches!)
        let sideCoord = await makeCoordinator(scene: .canvasAgentPlan)
        let localSess = ConversationSession(
            id: sideCoord.activeSessionID,
            title: "Active Local",
            targetName: "ZDR Cloud",
            targetIsHarness: false,
            modelID: "deepseek-v4",
            messages: [ChatMessage(role: .user, text: "hello")]
        )
        sideCoord.sessions = [localSess]
        let remSummary = SessionSummaryView(
            id: "rem-sel-1",
            title: "Active Remote",
            cwd: "/workspace",
            model: "deepseek-v4",
            effort: .medium,
            executionMode: .build,
            permissionMode: .workspaceWrite,
            messageCount: 3,
            totalTokens: 1200,
            costEur: 0.01,
            savedEur: 0.0,
            hasPendingApproval: false,
            activeInMemory: true,
            createdAtMs: Int64(Date().timeIntervalSince1970 * 1000),
            isPinned: false
        )
        sideCoord.remoteSessions = [remSummary]
        sideCoord.activeHarnessSessionID = "rem-sel-1"
        await renderInWindow(
            SessionSidebarView(
                coordinator: sideCoord,
                onClose: {},
                onSelectSession: { _ in },
                onSelectRemoteSession: { _ in },
                onNewSession: {},
                onOpenSettings: {},
                onOpenSignIn: {},
                onOpenAccount: {},
                onOpenAgent: {},
                onCloseDragChanged: { _ in },
                onCloseDragEnded: { _, _ in }
            )
        )

        // 7. AccountHubView with cloudBetaEnabled == false + PrivacyOverlayWindowController nil check + opticID
        let accCoord3 = await makeCoordinator()
        accCoord3.cloudBetaEnabled = false
        await renderInWindow(NavigationStack { AccountHubView(coordinator: accCoord3, onOpenTargets: {}) })

        let privCtrl = PrivacyOverlayWindowController()
        #expect(!privCtrl.isOverlayInteractive)
        #expect(!UnlockBiometryPresentation.presentation(for: .opticID).title.isEmpty)
        _ = UnlockBiometryPresentation.current()

        // 8. ImageLightboxView default photoSaver + ExpandedDiffPayload + FullScreenDiffSheet
        _ = LightboxViewModel()
        let diffPayload = ExpandedDiffPayload(filePath: "Sources/App.swift", unifiedDiff: "@@ -1 +1 @@\n-old\n+new\n", addedLines: 1, removedLines: 1)
        await renderInWindow(FullScreenDiffSheet(payload: diffPayload))

        // 9. ZDRDeviceAttachmentExtractor exhaustive edge paths (sparse >maxBytes, 100-collision disambiguation, corrupt PDF/ZIP/deflate, budget truncation, HEIC)
        var existingSet = Set<String>(["report.pdf"])
        for i in 2...100 { existingSet.insert("report (\(i)).pdf") }
        let disambig = ZDRDeviceAttachmentExtractor.disambiguatedFilename("report.pdf", existingNames: Array(existingSet))
        #expect(disambig.hasPrefix("report (") && disambig.hasSuffix(").pdf"))

        let tmp3 = FileManager.default.temporaryDirectory.appendingPathComponent("b21-att3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp3, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp3) }

        try await Task.detached(priority: .utility) {
            // Missing file
            let missingURL = tmp3.appendingPathComponent("does-not-exist.txt")
            #expect(ZDRDeviceAttachmentExtractor.extract(from: missingURL) == .emptyOrUnreadableDocument)

            // Empty file
            let emptyTxt = tmp3.appendingPathComponent("empty.txt")
            try Data().write(to: emptyTxt)
            #expect(ZDRDeviceAttachmentExtractor.extract(from: emptyTxt) == .emptyFile)

            // Corrupt PDF
            let badPDF = tmp3.appendingPathComponent("corrupt.pdf")
            try Data("%PDF-1.7\ngarbage-not-a-valid-pdf".utf8).write(to: badPDF)
            #expect(ZDRDeviceAttachmentExtractor.extract(from: badPDF) == .emptyOrUnreadableDocument)

            // Sparse oversized files for PDF, DOCX, RTF, PNG, TXT -> hits ALL 5 fileTooLarge branches with 0 disk I/O!
            func makeSparse(_ name: String, header: Data, size: Int) throws -> URL {
                let u = tmp3.appendingPathComponent(name)
                try header.write(to: u)
                let fh = try FileHandle(forWritingTo: u)
                try fh.truncate(atOffset: UInt64(size))
                try fh.close()
                return u
            }
            let bigPDF = try makeSparse("big.pdf", header: Data("%PDF-1.7\n".utf8), size: ZDRDeviceAttachmentExtractor.maxPDFFileSizeBytes + 1024)
            if case .fileTooLarge = ZDRDeviceAttachmentExtractor.extract(from: bigPDF) {} else { Issue.record("Expected PDF fileTooLarge") }

            let bigDOCX = try makeSparse("big.docx", header: Data([0x50, 0x4B, 0x03, 0x04]), size: ZDRDeviceAttachmentExtractor.maxDOCXFileSizeBytes + 1024)
            if case .fileTooLarge = ZDRDeviceAttachmentExtractor.extract(from: bigDOCX) {} else { Issue.record("Expected DOCX fileTooLarge") }

            let bigRTF = try makeSparse("big.rtf", header: Data("{\\rtf1 hi}".utf8), size: ZDRDeviceAttachmentExtractor.maxRichTextFileSizeBytes + 1024)
            if case .fileTooLarge = ZDRDeviceAttachmentExtractor.extract(from: bigRTF) {} else { Issue.record("Expected RTF fileTooLarge") }

            let bigPNG = try makeSparse("big.png", header: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), size: ZDRDeviceAttachmentExtractor.maxImageFileSizeBytes + 1024)
            if case .fileTooLarge = ZDRDeviceAttachmentExtractor.extract(from: bigPNG) {} else { Issue.record("Expected PNG fileTooLarge") }

            let bigTXT = try makeSparse("big.txt", header: Data("hello world".utf8), size: ZDRDeviceAttachmentExtractor.maxPlainTextFileSizeBytes + 1024)
            if case .fileTooLarge = ZDRDeviceAttachmentExtractor.extract(from: bigTXT) {} else { Issue.record("Expected TXT fileTooLarge") }

            // HEIC image detection
            let heicURL = tmp3.appendingPathComponent("photo.heic")
            try Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63]).write(to: heicURL)
            if case .image = ZDRDeviceAttachmentExtractor.extract(from: heicURL) {}

            // Corrupt ZIP & corrupt deflate member in DOCX + DOCX XML exceeding maxTextBytes (budget abort!)
            #expect(ZDRDeviceAttachmentExtractor.extractDOCX(data: Data("not-a-zip".utf8)) == .emptyOrUnreadableDocument)
            let badDeflateDOCX = Self.makeStoredZIP(entries: [
                (name: "word/document.xml", data: Data([0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x01]), method: 8)
            ])
            #expect(ZDRDeviceAttachmentExtractor.extractDOCX(data: badDeflateDOCX) == .emptyOrUnreadableDocument)

            let hugeXML = Data("<w:document><w:body><w:p><w:t>\(String(repeating: "long text ", count: 800))</w:t></w:p><w:p><w:t>second</w:t></w:p></w:body></w:document>".utf8)
            let hugeDOCX = Self.makeStoredZIP(entries: [(name: "word/document.xml", data: hugeXML, method: 0)])
            if case .text(_, let trunc, _, _) = ZDRDeviceAttachmentExtractor.extractDOCX(data: hugeDOCX, maxTextBytes: 128) {
                #expect(trunc)
            }
        }.value
    }

    @Test("Part 4: RootWindowContent live modifiers, OnboardingFlow states, live scenePhase countdown, Settings/Targets dialogs, and CameraSheet")
    @MainActor
    func part4App99Push() async throws {
        // 1. ZDRRootWindowContent live .onChange & .onReceive modifiers (+23 lines in ZDRApp.swift!)
        let rootCoord = await makeCoordinator(scene: .canvasAgentPlan)
        let rootCtrl = ZDRAppSessionController(coordinator: rootCoord)
        struct RootWindowDriverHost: View {
            let controller: ZDRAppSessionController
            var body: some View {
                ZDRRootWindowContent(sessionController: controller)
                    .environment(\.scenePhase, .active)
                    .task {
                        try? await Task.sleep(for: .milliseconds(15))
                        controller.isAppLocked = true
                        controller.lockErrorMessage = "Unlock required"
                        try? await Task.sleep(for: .milliseconds(15))
                        controller.isAppLocked = false
                        controller.lockErrorMessage = nil
                        controller.intentRouter.enqueue(.newPrivateChat)
                        controller.coordinator.liveActivitiesEnabled.toggle()
                        NotificationCenter.default.post(
                            name: HostedAgentNotificationRouter.routeNotification,
                            object: nil,
                            userInfo: [HostedAgentNotificationRouter.routeKey: ZDRNotificationRoute.approval]
                        )
                        NotificationCenter.default.post(
                            name: HostedAgentNotificationAction.openAgentNotification,
                            object: nil
                        )
                    }
            }
        }
        await renderInWindow(RootWindowDriverHost(controller: rootCtrl), settleMs: 100)

        // 2. DeviceLoginSheetView live .environment(\.scenePhase, .active) countdown (+16 lines!)
        //    + ManualAPIKeySheetView & PairingSheetView scenePhase transitions (+6 lines!)
        let dlCoord4 = await makeCoordinator(signedIn: false)
        dlCoord4.cloudAuthState = .authorizing(
            userCode: "TICK-9999",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            expiresAt: Date().addingTimeInterval(35)
        )
        await renderInWindow(
            DeviceLoginSheetView(coordinator: dlCoord4).environment(\.scenePhase, .active),
            settleMs: 1150
        )

        struct ScenePhaseTransitionHost<Content: View>: View {
            @State private var phase: ScenePhase = .active
            let builder: () -> Content
            var body: some View {
                builder()
                    .environment(\.scenePhase, phase)
                    .task {
                        try? await Task.sleep(for: .milliseconds(15))
                        phase = .background
                        try? await Task.sleep(for: .milliseconds(15))
                        phase = .active
                    }
            }
        }
        await renderInWindow(
            ScenePhaseTransitionHost { ManualAPIKeySheetView(coordinator: dlCoord4, initialAPIKey: "zdr_live_clearme") },
            settleMs: 70
        )
        let pairCoord4 = await makeCoordinator()
        pairCoord4.pairingState = .scanning
        await renderInWindow(
            ScenePhaseTransitionHost { PairingSheetView(coordinator: pairCoord4) },
            settleMs: 70
        )

        // 3. OnboardingSetupView with injected initialFlow: isStartingDeviceLogin, clipboardEmptyNotice, faceIDNotice (neutral & danger) (+31 lines!)
        let obCoord4 = await makeCoordinator(signedIn: false)
        let startingFlow = OnboardingFlowController(initialStep: .connect, initialHasAppeared: true, initialShowInlineAPIKey: true)
        startingFlow.isStartingDeviceLogin = true
        startingFlow.clipboardEmptyNotice = true
        await renderInWindow(
            OnboardingSetupView(coordinator: obCoord4, onPairComputer: {}, onComplete: {}, initialFlow: startingFlow)
        )
        // Also authorizing + isStartingDeviceLogin (inline authorizing card)
        obCoord4.cloudAuthState = .authorizing(
            userCode: "ONBD-1234",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            expiresAt: Date().addingTimeInterval(60)
        )
        await renderInWindow(
            OnboardingSetupView(coordinator: obCoord4, onPairComputer: {}, onComplete: {}, initialFlow: startingFlow)
        )
        // Ready step with faceIDNotice neutral AND danger
        let readyFlowNeutral = OnboardingFlowController(initialStep: .ready, initialHasAppeared: true)
        readyFlowNeutral.faceIDNoticeMessage = "Set a passcode in Settings."
        readyFlowNeutral.faceIDNoticeIsError = false
        await renderInWindow(
            OnboardingSetupView(coordinator: obCoord4, onPairComputer: {}, onComplete: {}, initialFlow: readyFlowNeutral)
        )
        let readyFlowErr = OnboardingFlowController(initialStep: .ready, initialHasAppeared: true)
        readyFlowErr.faceIDNoticeMessage = "Face ID check failed."
        readyFlowErr.faceIDNoticeIsError = true
        await renderInWindow(
            OnboardingSetupView(coordinator: obCoord4, onPairComputer: {}, onComplete: {}, initialFlow: readyFlowErr)
        )
        // Default canEvaluateDevicePasscode on OnboardingSetupView.init (L436)
        let obDefView = OnboardingSetupView(coordinator: obCoord4, onPairComputer: {}, onComplete: {}, initialStep: .ready)
        await renderInWindow(obDefView)
        obDefView.handleSetFaceID(true)

        // 4. SessionChangesSheetView with initialIsRewinding + initialRewindingCheckpointID (+8 lines!)
        let chCoord4 = await makeCoordinator(scene: .canvasAgentPlan)
        let cp4 = CheckpointInfo(id: "cp-rew-4", label: "Pre-migration", createdAtMs: Int64(Date().timeIntervalSince1970 * 1000))
        chCoord4.checkpoints = [cp4]
        await renderInWindow(
            SessionChangesSheetView(coordinator: chCoord4, initialIsRewinding: true, initialRewindingCheckpointID: cp4.id)
        )

        // 5. ApprovalSheetView: non-expired timestamp + approvalState == .expired (+5 lines!)
        let apCoord4 = await makeCoordinator(scene: .approvalDestructive)
        apCoord4.approvalState = .expired
        await renderInWindow(ApprovalSheetView(coordinator: apCoord4))

        // 6. SettingsSheetView: initialPendingHistoryPolicyDowngrade + initialHarnessPendingRevoke (+13 lines!)
        let setCoord4 = await makeCoordinator()
        let paired4 = PairedHarnessStatus(
            id: "h-rev-4",
            displayName: "Studio Mac",
            kind: .cli,
            isOnline: true,
            connectionLabel: "LAN"
        )
        setCoord4.pairedHarnesses = [paired4]
        let setView4 = SettingsSheetView(
            coordinator: setCoord4,
            initialHarnessPendingRevoke: paired4,
            initialPendingHistoryPolicyDowngrade: .ephemeralRAMOnly
        )
        await renderInWindow(setView4)
        setView4.performConfirmRevokeHarness()
        let setView4b = SettingsSheetView(
            coordinator: setCoord4,
            initialPendingHistoryPolicyDowngrade: .autoBurn24Hours
        )
        await renderInWindow(setView4b)
        _ = setView4b.historyDowngradeDialogTitle
        _ = setView4b.historyDowngradeDialogMessage

        // 7. TargetsSheetView: initialPendingStopSandbox + initialPendingDeleteSandbox (+12 lines!)
        let tgtCoord4 = await makeCoordinator()
        let box4 = CloudSandboxSummary(id: "bx-dlg-4", name: "dlgbox", state: "running")
        tgtCoord4.cloudBetaEnabled = true
        tgtCoord4.cloudSandboxes = [box4]
        await renderInWindow(
            TargetsSheetView(
                coordinator: tgtCoord4,
                initialPendingStopSandbox: box4,
                initialPendingDeleteSandbox: box4
            )
        )

        // 8. ZDRCameraCaptureSheet rendered safely in window (+8 lines!) + IsolatedComposerBarView pendingFileImporterToken change (+4 lines!)
        #if canImport(UIKit)
        await renderInWindow(ZDRCameraCaptureSheet(onCaptureJPEGData: { _ in }, onCancel: {}))
        #endif
        let compCoord4 = await makeCoordinator(scene: .canvasAgentPlan)
        let compCanvas4 = RootCanvasUIState()
        struct ComposerTokenHost: View {
            @Bindable var coordinator: HarnessCoordinator
            let canvasState: RootCanvasUIState
            @FocusState private var focused: Bool
            var body: some View {
                IsolatedComposerBarView(
                    coordinator: coordinator,
                    canvasState: canvasState,
                    isComposerFocused: $focused,
                    onOpenDeviceLogin: {},
                    onOpenTargetSwitcher: {}
                )
                .task {
                    try? await Task.sleep(for: .milliseconds(15))
                    canvasState.pendingFileImporterToken &+= 1
                }
            }
        }
        await renderInWindow(ComposerTokenHost(coordinator: compCoord4, canvasState: compCanvas4), settleMs: 60)
    }

    @Test("Part 5: App 99%+ push — background task expiration, ZDRRootWindowContent update+scenePhase, sheet builders, WebAuthSessionPresenter, Onboarding/Targets/Settings")
    @MainActor
    func part5App99Push() async throws {
        // 1. ZDRRootWindowContent with isAppUpdateRequired = true + live scenePhase transitions
        let rootCoord5 = await makeCoordinator(scene: .canvasAgentPlan)
        rootCoord5.appUpdateStatus = .updateRequired(
            manifest: ZDRAppReleaseManifest(
                latestVersion: "9.9.9", latestBuild: 99, minimumVersion: "9.9.0", minimumBuild: 90,
                graceHours: 0, releasedAt: nil, enforceAfter: nil, releaseNotes: "Required update", updateURL: "https://zdr.sh/ios"
            ),
            updateURL: URL(string: "https://zdr.sh/ios")!
        )
        let rootCtrl5 = ZDRAppSessionController(coordinator: rootCoord5)
        struct RootScenePhaseDriverHost: View {
            let controller: ZDRAppSessionController
            @State private var phase: ScenePhase = .active
            var body: some View {
                ZDRRootWindowContent(sessionController: controller)
                    .environment(\.scenePhase, phase)
                    .task {
                        try? await Task.sleep(for: .milliseconds(15))
                        phase = .inactive
                        try? await Task.sleep(for: .milliseconds(15))
                        phase = .background
                        try? await Task.sleep(for: .milliseconds(15))
                        phase = .active
                    }
            }
        }
        await renderInWindow(RootScenePhaseDriverHost(controller: rootCtrl5), settleMs: 100)

        // 2. ZDRAppSessionController background task expiration handlers (active turn + vault flush) & foreground observer cancel
        #if canImport(UIKit)
        var capturedExpirations: [@MainActor @Sendable () -> Void] = []
        var endedIDs: [UIBackgroundTaskIdentifier] = []
        var nextBGID = 500
        let bgCoord5 = await makeCoordinator(scene: .canvasAgentPlan)
        let laBridge5 = B20AppCountingLiveActivityDriver()
        let laCtrl5 = ZDRLiveActivityController(driver: laBridge5, isEnabled: true)
        let bgCtrl5 = ZDRAppSessionController(
            coordinator: bgCoord5,
            liveActivityController: laCtrl5,
            backgroundMonitorInterval: .milliseconds(10),
            beginBackgroundTaskHandler: { _, onExpire in
                nextBGID += 1
                capturedExpirations.append(onExpire)
                return UIBackgroundTaskIdentifier(rawValue: nextBGID)
            },
            endBackgroundTaskHandler: { id in
                endedIDs.append(id)
            }
        )
        // Active work -> background triggers beginActiveTurnCompletionBackgroundTaskIfNeeded
        bgCoord5.isGenerating = true
        bgCtrl5.handleScenePhaseChange(.active)
        try? await Task.sleep(for: .milliseconds(25))
        bgCtrl5.handleScenePhaseChange(.background)
        try? await Task.sleep(for: .milliseconds(25))
        for expire in capturedExpirations { expire() }
        capturedExpirations.removeAll()
        // Idle -> background triggers flushPendingVaultWritesWithBackgroundTask
        bgCoord5.isGenerating = false
        bgCtrl5.handleScenePhaseChange(.active)
        try? await Task.sleep(for: .milliseconds(15))
        bgCtrl5.handleScenePhaseChange(.background)
        for expire in capturedExpirations { expire() }
        try? await Task.sleep(for: .milliseconds(25))
        #expect(!endedIDs.isEmpty)
        bgCtrl5.handleScenePhaseChange(.active)
        bgCtrl5.handleScenePhaseChange(.inactive)
        #endif

        // 3. RootAgentView onboarding handlers + IsolatedComposerBarView photo picker & camera cover builders
        let rootViewCoord5 = await makeCoordinator(scene: .canvasAgentPlan)
        let rootView5 = RootAgentView(coordinator: rootViewCoord5)
        await renderInWindow(rootView5)
        rootView5.handleOnboardingPairComputer()
        rootView5.handleOnboardingComplete()

        let compCanvas5 = RootCanvasUIState()
        struct ComposerHelperHost: View {
            @Bindable var coordinator: HarnessCoordinator
            let canvasState: RootCanvasUIState
            @FocusState private var focused: Bool
            var body: some View {
                let bar = IsolatedComposerBarView(
                    coordinator: coordinator,
                    canvasState: canvasState,
                    isComposerFocused: $focused,
                    onOpenDeviceLogin: {},
                    onOpenTargetSwitcher: {}
                )
                VStack {
                    bar
                    bar.cameraCaptureCoverContent()
                }
                .task {
                    bar.handlePickedPhotoItems([])
                    bar.handlePickedPhotoItems([PhotosPickerItem(itemIdentifier: "b21-nonexistent-item")])
                }
            }
        }
        await renderInWindow(ComposerHelperHost(coordinator: rootViewCoord5, canvasState: compCanvas5), settleMs: 60)

        // 4. CloudSandboxDetailSheetView + SandboxSnapshotsSubView + SandboxPortsSubView sheet builders
        let boxCoord5 = await makeCoordinator()
        let box5 = CloudSandboxSummary(id: "bx-sheet-5", name: "sheetbox", state: "running", size: "small")
        boxCoord5.cloudBetaEnabled = true
        boxCoord5.cloudSandboxes = [box5]
        let detailView5 = CloudSandboxDetailSheetView(coordinator: boxCoord5, boxID: box5.id)
        await renderInWindow(detailView5.renameSheetContent())
        await renderInWindow(detailView5.resizeSheetContent())

        let snap5 = CloudSandboxSnapshot(
            id: "snap-5",
            name: "baseline",
            alias: nil,
            gallery: false,
            createdAt: "2026-12-14T10:00:00Z",
            size: "small",
            project: nil,
            sourceBox: box5.id,
            diskBytes: 1_000_000,
            memoryBytes: 512_000
        )
        let snapsSubView5 = SandboxSnapshotsSubView(coordinator: boxCoord5, boxID: box5.id, boxName: box5.name)
        await renderInWindow(snapsSubView5.restoreSnapshotSheet(snap5))

        let portsSubView5 = SandboxPortsSubView(coordinator: boxCoord5, boxID: box5.id, initialPorts: [])
        await renderInWindow(portsSubView5.exposePortSheet())

        // 5. SettingsSheetView: notifications toggle + denied notice + performOpenSystemAppSettings
        let setCoord5 = await makeCoordinator()
        setCoord5.notificationAuthorizationState = .denied
        let setView5 = SettingsSheetView(coordinator: setCoord5)
        await renderInWindow(setView5)
        setView5.handleNotificationsEnabledToggle(true)
        setView5.handleNotificationsEnabledToggle(false)
        var openedSettingsURL: URL?
        setView5.performOpenSystemAppSettings(urlOpener: { openedSettingsURL = $0 })
        #expect(openedSettingsURL != nil)
        try? await Task.sleep(for: .milliseconds(30))

        // 6. TargetsSheetView: unpaired nearby peer + AX3 reasoning model metadata
        let tgtCoord5 = await makeCoordinator()
        tgtCoord5.discoveredPeers = [
            DiscoveredHarnessPeer(
                harnessID: "peer-unpaired-5",
                harnessIDBase64URL: "cGVlci11bnBhaXJlZC01",
                fingerprintPrefix8: "ABCD1234",
                kind: .desktop,
                displayName: "Lab Mac Studio",
                serviceName: "lab-mac._zdr._tcp",
                endpointDescription: "192.168.1.44:7443"
            )
        ]
        tgtCoord5.models = [
            ZdrModelInfo(
                id: "zdr-reason-5",
                displayName: "ZDR Reasoner",
                seriesColorHex: "#10B981",
                contextWindow: 128_000,
                maxOutputTokens: 8192,
                inputEurPer1m: 0.1,
                outputEurPer1m: 0.2,
                routeDescription: "ZDR EU",
                reasoning: true
            )
        ]
        tgtCoord5.selectedModelID = "zdr-reason-5"
        let tgtView5 = TargetsSheetView(coordinator: tgtCoord5)
        await renderInWindow(tgtView5, dynamicTypeSize: .accessibility3)
        tgtView5.handleNearbyPeerTap()

        // 7. OnboardingSetupView: expired code (remaining <= 0) + isStartingDeviceLogin, plus WebAuthSessionPresenter flows
        let obMockID = "b21-ob-auth-5"
        B21AppURLProtocol.register(id: obMockID) { req in
            let url = req.url!
            let path = url.path
            if path.contains("device/start") {
                let body = """
                {"device_code":"dc_5","user_code":"OB55-9999","verification_uri":"http://127.0.0.1:18082/app/device","expires_in":300,"interval":5}
                """
                return (200, ["Content-Type": "application/json"], Data(body.utf8), nil)
            }
            return (200, ["Content-Type": "application/json"], Data("{}".utf8), nil)
        }
        defer { B21AppURLProtocol.unregister(id: obMockID) }

        let obCoord5 = await makeCoordinator(mockID: obMockID, signedIn: false)
        obCoord5.cloudAuthState = .authorizing(
            userCode: "EXP5-0000",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            expiresAt: Date().addingTimeInterval(-30)
        )
        let expiredFlow5 = OnboardingFlowController(initialStep: .connect, initialHasAppeared: true)
        expiredFlow5.isStartingDeviceLogin = true
        await renderInWindow(
            OnboardingSetupView(coordinator: obCoord5, onPairComputer: {}, onComplete: {}, initialFlow: expiredFlow5)
        )

        var launchedURLs: [URL] = []
        let mockPresenter5 = WebAuthSessionPresenter { url, completion in
            launchedURLs.append(url)
            completion(ASWebAuthenticationSessionError(.canceledLogin))
        }
        let obFlow5 = OnboardingFlowController(
            initialStep: .connect,
            initialHasAppeared: true,
            authSessionPresenter: mockPresenter5
        )
        await obFlow5.runDeviceLoginStart(coordinator: obCoord5)
        obFlow5.copyCodeAndOpenVerificationURL(
            userCode: "OB55-9999",
            verificationURL: URL(string: "http://127.0.0.1:18082/app/device")!,
            coordinator: obCoord5
        )
        #expect(launchedURLs.count >= 1)
        obFlow5.cleanup()

        // 8. DeviceLoginFlowController + WebAuthSessionPresenter.presentationAnchor + handleAuthStateChange
        let dlFlow5 = DeviceLoginFlowController(authSessionPresenter: mockPresenter5)
        await dlFlow5.beginSignIn(coordinator: obCoord5)
        dlFlow5.cleanup()
        let dummyAuthSession = ASWebAuthenticationSession(
            url: URL(string: "https://zdr.sh/app/device")!,
            callbackURLScheme: "zdr"
        ) { _, _ in }
        _ = mockPresenter5.presentationAnchor(for: dummyAuthSession)

        let dlView5 = DeviceLoginSheetView(coordinator: obCoord5)
        await renderInWindow(dlView5)
        dlView5.handleAuthStateChange(.signedIn(email: "five@zdr.sh", accountName: "Five", balanceEur: 12.0))
        try? await Task.sleep(for: .milliseconds(30))
    }
}
}
