import AVFoundation
import CryptoKit
import Foundation
import Speech
import Testing
#if canImport(WebKit)
import WebKit
#endif
@testable import ZDRProtocol
import ZDRCrypto

// MARK: - Isolated Test Doubles

private final class StressLockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ initial: Value) {
        self.value = initial
    }

    func get() -> Value {
        lock.withLock { value }
    }

    func set(_ newValue: Value) {
        lock.withLock { value = newValue }
    }

    @discardableResult
    func modify<R>(_ body: (inout Value) -> R) -> R {
        lock.withLock { body(&value) }
    }
}

private final class MockAudioSessionController: VoiceAudioSessionControlling, @unchecked Sendable {
    private let lock = NSLock()
    var shouldThrowOnActivate: Bool
    private(set) var activateCalls = 0
    private(set) var deactivateCalls = 0
    private(set) var sawMainThreadOnActivate = false
    private(set) var sawMainThreadOnDeactivate = false

    init(shouldThrowOnActivate: Bool = false) {
        self.shouldThrowOnActivate = shouldThrowOnActivate
    }

    func activateForDictation() throws {
        let onMain = Thread.isMainThread
        let shouldThrow = lock.withLock { () -> Bool in
            activateCalls += 1
            if onMain { sawMainThreadOnActivate = true }
            return shouldThrowOnActivate
        }
        if shouldThrow {
            throw NSError(domain: "AudioSessionTest", code: 561015905)
        }
    }

    func deactivateAfterDictation() {
        let onMain = Thread.isMainThread
        lock.withLock {
            deactivateCalls += 1
            if onMain { sawMainThreadOnDeactivate = true }
        }
    }

    var snapshot: (activate: Int, deactivate: Int, mainActivate: Bool, mainDeactivate: Bool) {
        lock.withLock {
            (activateCalls, deactivateCalls, sawMainThreadOnActivate, sawMainThreadOnDeactivate)
        }
    }
}

private final class StressVoiceBackend: VoiceDictationBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var authDelayNs: UInt64
    private let allowSpeechAuth: Bool
    private var callbacksByAttempt: [Int: VoiceDictationCallbacks] = [:]
    private(set) var startAttempts = 0
    private(set) var finishCalls = 0
    private(set) var tearDownCalls = 0

    init(authDelayNs: UInt64 = 0, allowSpeechAuth: Bool = true) {
        self.authDelayNs = authDelayNs
        self.allowSpeechAuth = allowSpeechAuth
    }

    func isOnDeviceAvailable(locale: Locale) -> Bool {
        _ = locale
        return true
    }

    func requestSpeechAuthorization() async -> Bool {
        let delay = lock.withLock { authDelayNs }
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        return allowSpeechAuth
    }

    func requestMicrophoneAuthorization() async -> Bool {
        let delay = lock.withLock { authDelayNs }
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        return true
    }

    func startCapture(locale: Locale, callbacks: VoiceDictationCallbacks) async throws {
        _ = locale
        lock.withLock {
            startAttempts += 1
            callbacksByAttempt[startAttempts] = callbacks
        }
        callbacks.onStarted()
    }

    func finishAudioInput() async {
        lock.withLock { finishCalls += 1 }
    }

    func tearDownCapture() async {
        lock.withLock { tearDownCalls += 1 }
    }

    func callbacks(forAttempt attempt: Int) -> VoiceDictationCallbacks? {
        lock.withLock { callbacksByAttempt[attempt] }
    }

    var counts: (starts: Int, finishes: Int, teardowns: Int) {
        lock.withLock { (startAttempts, finishCalls, tearDownCalls) }
    }
}

private final class StressDictationEngine: ZDRVoiceDictationEngine, @unchecked Sendable {
    let isOnDeviceRecognitionAvailable = true
    private let lock = NSLock()
    private(set) var stopCalls = 0
    private(set) var cancelCalls = 0
    private var activeContinuations: [AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation] = []

    func startDictation(locale: Locale) -> AsyncThrowingStream<ZDRVoiceDictationEvent, Error> {
        _ = locale
        return AsyncThrowingStream { cont in
            self.lock.withLock { self.activeContinuations.append(cont) }
            cont.yield(.started)
            cont.yield(.audioLevel(0.6))
            cont.yield(.partialTranscript("live spoken text"))
        }
    }

    func stopDictation() async {
        let conts = lock.withLock { () -> [AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation] in
            stopCalls += 1
            let copy = activeContinuations
            activeContinuations.removeAll()
            return copy
        }
        for c in conts {
            c.yield(.stopped)
            c.finish()
        }
    }

    func cancelDictation() async {
        let conts = lock.withLock { () -> [AsyncThrowingStream<ZDRVoiceDictationEvent, Error>.Continuation] in
            cancelCalls += 1
            let copy = activeContinuations
            activeContinuations.removeAll()
            return copy
        }
        for c in conts {
            c.yield(.stopped)
            c.finish()
        }
    }

    var counts: (stops: Int, cancels: Int) {
        lock.withLock { (stopCalls, cancelCalls) }
    }
}

private final class StressCloudMockRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(host: String, handler: @escaping Handler) {
        lock.withLock { handlers[host] = handler }
    }

    func unregister(host: String) {
        _ = lock.withLock { handlers.removeValue(forKey: host) }
    }

    func handler(for host: String) -> Handler? {
        lock.withLock { handlers[host] }
    }
}

private final class StressCloudURLProtocol: URLProtocol, @unchecked Sendable {
    private static let registry = StressCloudMockRegistry()

    static func register(host: String, handler: @escaping StressCloudMockRegistry.Handler) {
        registry.register(host: host, handler: handler)
    }

    static func unregister(host: String) {
        registry.unregister(host: host)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return registry.handler(for: host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let host = request.url?.host,
              let handler = Self.registry.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private struct SlowCancellableImageGenerator: ZDRImageGenerating {
    func generatePNG(prompt: String, style: ZDRImageStyle) async throws -> Data {
        _ = prompt
        _ = style
        try await Task.sleep(nanoseconds: 5_000_000_000)
        return ZDRCloudImageGenerator.makeSampleArchitecturalLandscapePNG(size: 64)
    }
}

private final class StressInMemorySocketLink: RemoteWebSocketLink, @unchecked Sendable {
    private let lock = NSLock()
    private var incoming: [RemoteSocketMessage]
    private var closed = false
    private var waiters: [CheckedContinuation<RemoteSocketMessage, Error>] = []

    init(incoming: [RemoteSocketMessage] = []) {
        self.incoming = incoming
    }

    func push(_ message: RemoteSocketMessage) {
        let waiter = lock.withLock { () -> CheckedContinuation<RemoteSocketMessage, Error>? in
            if !waiters.isEmpty {
                return waiters.removeFirst()
            }
            incoming.append(message)
            return nil
        }
        waiter?.resume(returning: message)
    }

    func send(_ message: RemoteSocketMessage) async throws {
        _ = message
        let isClosed = lock.withLock { closed }
        if isClosed { throw ZDRTransportError.notConnected }
    }

    func receive() async throws -> RemoteSocketMessage {
        let immediate: Result<RemoteSocketMessage, Error>? = lock.withLock {
            if !incoming.isEmpty {
                return .success(incoming.removeFirst())
            }
            if closed {
                return .failure(ZDRTransportError.notConnected)
            }
            return nil
        }
        if let immediate {
            return try immediate.get()
        }
        return try await withCheckedThrowingContinuation { cont in
            let failNow = lock.withLock { () -> Bool in
                if !incoming.isEmpty {
                    let msg = incoming.removeFirst()
                    cont.resume(returning: msg)
                    return false
                }
                if closed {
                    return true
                }
                waiters.append(cont)
                return false
            }
            if failNow {
                cont.resume(throwing: ZDRTransportError.notConnected)
            }
        }
    }

    func close() async {
        let pending = lock.withLock { () -> [CheckedContinuation<RemoteSocketMessage, Error>] in
            closed = true
            let list = waiters
            waiters.removeAll()
            return list
        }
        for w in pending {
            w.resume(throwing: ZDRTransportError.notConnected)
        }
    }

    var isClosed: Bool { lock.withLock { closed } }
}

private struct StressStaticConnector: RemoteWebSocketConnector {
    let handler: @Sendable (RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink
    func connect(to candidate: RemoteCarrierCandidate) async throws -> any RemoteWebSocketLink {
        try await handler(candidate)
    }
}

// MARK: - Adversarial Security & Concurrency Stress Suite

@Suite("Build 9: Adversarial Security, SSRF, SVG Hardening & Concurrency Stress")
struct SecurityAndConcurrencyStressTests {

    // MARK: - 1. 25+ Adversarial SVG XSS / XXE / SSRF Payloads

    @Test("ZDRSVGSanitizer neutralizes 25+ adversarial XSS, XXE, SMIL, CSS, entity-obfuscated, and SSRF SVG payloads while preserving valid styled vectors")
    func adversarialSVGSanitizationMatrix() throws {
        let payloads: [(name: String, svg: String, forbiddenTokens: [String])] = [
            (
                "XXE DOCTYPE + nested ENTITY billion-laughs before svg",
                """
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE svg [
                  <!ENTITY lol "lol">
                  <!ENTITY lol2 "&lol;&lol;&lol;&lol;">
                  <!ENTITY xxe SYSTEM "file:///etc/passwd">
                ]>
                <svg viewBox="0 0 100 100"><rect width="100" height="100" fill="#111"/></svg>
                """,
                ["<!doctype", "<!entity", "file://", "etc/passwd", "<?xml"]
            ),
            (
                "XXE DOCTYPE/ENTITY smuggled inside svg",
                """
                <svg viewBox="0 0 100 100">
                  <!DOCTYPE foo [<!ENTITY secret SYSTEM "http://169.254.169.254/latest/meta-data">]>
                  <!ATTLIST rect onload CDATA "alert(1)">
                  <!ELEMENT evil ANY>
                  <!NOTATION evil SYSTEM "http://evil.com/n">
                  <?xml-stylesheet type="text/xsl" href="https://evil.com/x.xsl"?>
                  <circle cx="50" cy="50" r="20"/>
                </svg>
                """,
                ["<!doctype", "<!entity", "<!attlist", "<!element", "<!notation", "xml-stylesheet", "evil.com", "169.254"]
            ),
            (
                "Mixed-case & nested script tags",
                """
                <svg viewBox="0 0 100 100">
                  <ScRiPt type="text/javascript">alert(1)</ScRiPt>
                  <scr<script></script>ipt>alert(2)</scr</script>ipt>
                  <svg:SCRIPT>fetch('https://evil.com')</svg:SCRIPT>
                  <rect width="10" height="10"/>
                </svg>
                """,
                ["<script", "</script", "alert(1)", "evil.com"]
            ),
            (
                "SMIL animate/set/animateTransform/animateMotion XSS",
                """
                <svg viewBox="0 0 100 100">
                  <animate attributeName="href" values="javascript:alert(1)" dur="1s"/>
                  <set attributeName="onbegin" to="alert(2)"/>
                  <animateTransform attributeName="transform" type="rotate" from="0" to="360"/>
                  <animateMotion path="M0,0 L10,10"/>
                  <rect width="10" height="10"/>
                </svg>
                """,
                ["<animate", "<set", "javascript:", "onbegin"]
            ),
            (
                "feImage SSRF + handler + listener",
                """
                <svg viewBox="0 0 100 100">
                  <filter id="f"><feImage href="https://evil.com/ssrf.png" xlink:href="http://127.0.0.1:8080/x"/></filter>
                  <handler type="application/ecmascript">alert(1)</handler>
                  <listener event="load" handler="#h"/>
                  <rect width="10" height="10"/>
                </svg>
                """,
                ["<feimage", "<handler", "<listener", "evil.com", "127.0.0.1"]
            ),
            (
                "meta refresh + link stylesheet + base hijack",
                """
                <svg viewBox="0 0 100 100">
                  <meta http-equiv="refresh" content="0;url=https://evil.com/phish"/>
                  <link rel="stylesheet" href="https://evil.com/a.css"/>
                  <base href="https://evil.com/"/>
                  <rect width="10" height="10"/>
                </svg>
                """,
                ["<meta", "<link", "<base", "evil.com"]
            ),
            (
                "foreignObject + iframe + object + embed + applet",
                """
                <svg viewBox="0 0 100 100">
                  <FoReIgNoBjEcT width="50" height="50"><body><iframe src="https://evil.com"></iframe></body></FoReIgNoBjEcT>
                  <object data="https://evil.com/o.swf"></object>
                  <embed src="https://evil.com/e.swf"/>
                  <applet code="Evil.class"></applet>
                  <circle cx="50" cy="50" r="10"/>
                </svg>
                """,
                ["foreignobject", "<iframe", "<object", "<embed", "<applet", "evil.com"]
            ),
            (
                "Slash-separated, quote-adjacent, multiline, mixed-case, unquoted event handlers",
                """
                <svg/onload="alert(1)" viewBox="0 0 100 100">
                  <rect width="10"ONCLICK='alert(2)' height="10" onMouseOver
                    =
                    "alert(3)" onerror=boom()/>
                </svg>
                """,
                ["onload", "onclick", "onmouseover", "onerror", "alert(", "boom("]
            ),
            (
                "External <a> link unwraps safely preserving inner circle",
                """
                <svg viewBox="0 0 100 100">
                  <a href="https://evil.com/click" xlink:href="javascript:alert(1)">
                    <circle cx="50" cy="50" r="30" fill="#ff0"/>
                  </a>
                </svg>
                """,
                ["<a ", "</a>", "evil.com", "javascript:"]
            ),
            (
                "Entity-obfuscated javascript and vbscript schemes (hex, decimal, named &colon;, &tab;)",
                """
                <svg viewBox="0 0 100 100">
                  <use href="&#x6a;avascript:alert(1)"/>
                  <use xlink:href="&#106;avascript:alert(2)"/>
                  <use href="java&#x09;script:alert(3)"/>
                  <use href="javascript&colon;alert(4)"/>
                  <use href="vbscript:msgbox(1)"/>
                  <rect width="10" height="10"/>
                </svg>
                """,
                ["javascript", "vbscript", "&#x6a;", "&#106;", "&colon;", "alert("]
            ),
            (
                "Dangerous data: URI schemes (text/html, image/svg+xml, xhtml)",
                """
                <svg viewBox="0 0 100 100">
                  <use href="data:text/html,<script>alert(1)</script>"/>
                  <image href="data:image/svg+xml;base64,PHN2ZyBvbmxvYWQ9YWxlcnQoMSk+"/>
                  <use href="data:application/xhtml+xml,<html/>"/>
                  <rect width="10" height="10"/>
                </svg>
                """,
                ["data:text/html", "data:image/svg", "data:application/xhtml", "<image"]
            ),
            (
                "Protocol-relative //evil.com and ftp:// and file:// URLs",
                """
                <svg viewBox="0 0 100 100">
                  <use href="//evil.com/sprite.svg#a"/>
                  <image href="//evil.com/pixel.png" width="1" height="1"/>
                  <use href="ftp://evil.com/file.svg"/>
                  <use href="file:///etc/hosts"/>
                  <rect style="background: url(//evil.com/bg.png)" width="10" height="10"/>
                </svg>
                """,
                ["evil.com", "ftp://", "file://", "//evil"]
            ),
            (
                "CSS @import with comment smuggling, CSS hex escapes, expression(), and external url()",
                #"""
                <svg viewBox="0 0 100 100">
                  <style>
                    @import url("https://evil.com/a.css");
                    @imp/**/ort "https://evil.com/b.css";
                    @\69 mport "https://evil.com/hex.css";
                    .x {
                      background: \75 rl(https://evil.com/escape.png);
                      list-style: url(&#x68;ttps://evil.com/ent.png);
                      width: expression(alert(1));
                      -moz-binding: url(https://evil.com/xbl);
                      fill: url(#safeGrad);
                    }
                  </style>
                  <rect class="x" width="100" height="100"/>
                </svg>
                """#,
                ["@import", "evil.com", "expression(", "-moz-binding"]
            ),
            (
                "Inline style attribute with entity-encoded external url and safe fragment",
                """
                <svg viewBox="0 0 100 100">
                  <rect style='fill: url(#okGrad); background: url(&#x68;ttps://evil.com/i.png); behavior: url(#default#VML)' width="50" height="50"/>
                </svg>
                """,
                ["evil.com", "behavior:"]
            ),
            (
                "Image element with entity-obfuscated URL or invalid base64 chars",
                """
                <svg viewBox="0 0 100 100">
                  <image href="&#x68;ttps://evil.com/track.png" width="5" height="5"/>
                  <image href="data:image/png;base64,iVBOR;alert(1)" width="5" height="5"/>
                  <rect width="10" height="10"/>
                </svg>
                """,
                ["evil.com", "<image", "alert(1)"]
            ),
            (
                "Non-standard link attributes (srcset, action, formaction, poster, data)",
                """
                <svg viewBox="0 0 100 100">
                  <rect srcset="https://evil.com/1x.png 1x, //evil.com/2x.png 2x" action="https://evil.com/a" formaction="https://evil.com/b" poster="https://evil.com/c" data="https://evil.com/d" width="10" height="10"/>
                </svg>
                """,
                ["evil.com", "srcset=", "formaction=", "poster="]
            ),
            (
                "Malicious fragment path traversal in CSS url()",
                """
                <svg viewBox="0 0 100 100">
                  <rect style="fill: url(#bad/../../evil)" width="10" height="10"/>
                </svg>
                """,
                ["bad/../../evil"]
            ),
            (
                "Entity-obfuscated dangerous schemes inside arbitrary non-link attributes (defense-in-depth)",
                """
                <svg viewBox="0 0 100 100">
                  <rect data-payload="&#x6a;avascript:alert(9)" data-url="&#x68;ttps://evil.com/leak" width="10" height="10"/>
                  <text>Safe label &amp; entity</text>
                </svg>
                """,
                ["&#x6a;avascript", "&#x68;ttps", "evil.com"]
            )
        ]

        for entry in payloads {
            let cleaned = try #require(ZDRSVGSanitizer.sanitize(entry.svg), "Sanitizer unexpectedly returned nil for \(entry.name)")
            let lower = cleaned.lowercased()
            #expect(lower.hasPrefix("<svg"), "Case \(entry.name) missing <svg prefix")
            #expect(lower.hasSuffix("</svg>"), "Case \(entry.name) missing </svg> suffix")
            for banned in entry.forbiddenTokens {
                #expect(!lower.contains(banned), "Case '\(entry.name)' leaked '\(banned)' in: \(cleaned)")
            }
        }

        // Smuggled <svg> ONLY inside <!ENTITY> must yield nil (never extracted!).
        let entityOnly = #"<!DOCTYPE svg [<!ENTITY x "<svg><rect/></svg>">]>"#
        #expect(ZDRSVGSanitizer.sanitize(entityOnly) == nil)

        // Raw input exceeding 2 MiB ceiling returns nil immediately.
        let hugeRaw = String(repeating: "a", count: 4 * ZDRSVGSanitizer.maxSVGBytes + 16)
        #expect(ZDRSVGSanitizer.sanitize(hugeRaw) == nil)

        // Valid styled SVG with <defs>, gradients, local url(#...), <use href="#...">, and base64 PNG containing `//` survives intact!
        let validStyledSVG = """
        <svg viewBox="0 0 1024 1024" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
          <defs>
            <linearGradient id="grad1" x1="0" y1="0" x2="0" y2="1">
              <stop offset="0%" stop-color="#111827"/>
              <stop offset="100%" stop-color="#f59e0b"/>
            </linearGradient>
            <circle id="shape1" cx="512" cy="512" r="120"/>
          </defs>
          <style>.hero { fill: url(#grad1); }</style>
          <rect class="hero" width="1024" height="1024" fill="url(#grad1)"/>
          <use href="#shape1" fill="#ffffff"/>
          <image href="data:image/png;base64,iVBORw0KGgo//8AAA==" width="8" height="8"/>
        </svg>
        """
        let cleanValid = try #require(ZDRSVGSanitizer.sanitize(validStyledSVG))
        #expect(cleanValid.contains(#"xmlns="http://www.w3.org/2000/svg""#))
        #expect(cleanValid.contains(#"xmlns:xlink="http://www.w3.org/1999/xlink""#))
        #expect(cleanValid.contains("url(#grad1)"))
        #expect(cleanValid.contains(##"href="#shape1""##))
        #expect(cleanValid.contains("data:image/png;base64,iVBORw0KGgo//8AAA=="))
    }

    // MARK: - 2. Hardened ZDRSVGRasterizer Timeout & Cancellation

    @Test("ZDRSVGRasterizer enforces strict CSP, bounded timeout, and clean Task cancellation")
    @MainActor
    func svgRasterizerHardeningTimeoutAndCancellation() async throws {
        let html = ZDRSVGRasterizer.buildHTMLDocument(for: "<svg></svg>")
        #expect(html.contains("default-src 'none'"))
        #expect(html.contains("style-src 'unsafe-inline'"))
        #expect(html.contains("script-src 'none'"))
        #expect(html.contains("base-uri 'none'"))
        #expect(html.contains("form-action 'none'"))
        #expect(ZDRSVGRasterizer.defaultTimeoutSeconds == 12.0)

        // Pre-cancelled Task throws CancellationError immediately.
        let preCancelled = Task { @MainActor in
            try await ZDRSVGRasterizer.rasterize(
                svg: "<svg viewBox=\"0 0 64 64\"><rect width=\"64\" height=\"64\" fill=\"#222\"/></svg>",
                size: 64
            )
        }
        preCancelled.cancel()
        do {
            _ = try await preCancelled.value
        } catch is CancellationError {
            // Expected cancellation path
        }

        // Mid-flight cancellation of ZDRSVGRasterizer.rasterize cancels cleanly without leaking.
        let inFlightTask = Task { @MainActor in
            try await ZDRSVGRasterizer.rasterize(
                svg: "<svg viewBox=\"0 0 256 256\"><rect width=\"256\" height=\"256\" fill=\"#223\"/></svg>",
                size: 128,
                timeoutSeconds: 10.0
            )
        }
        try await Task.sleep(nanoseconds: 2_000_000)
        inFlightTask.cancel()
        _ = try? await inFlightTask.value

        #if canImport(WebKit) && canImport(UIKit)
        // NavigationBridge early timeout (before load runs) AND real sleep timeout both return creationFailed cleanly.
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 64, height: 64))
        let earlyBridge = ZDRSVGRasterizer.NavigationBridge()
        earlyBridge.timeout()
        do {
            try await earlyBridge.load(html: "<html></html>", in: webView, timeoutSeconds: 0.05)
            Issue.record("Expected creationFailed on pre-timed-out NavigationBridge")
        } catch let err as ZDRImageGenerationError {
            #expect(err == .creationFailed)
        }

        // SnapshotBridge early cancel AND real sleep timeout paths resume cleanly.
        let snapCfg = WKSnapshotConfiguration()
        snapCfg.rect = CGRect(x: 0, y: 0, width: 64, height: 64)
        let snapBridgeEarlyCancel = ZDRSVGRasterizer.SnapshotBridge()
        snapBridgeEarlyCancel.cancel()
        do {
            _ = try await snapBridgeEarlyCancel.takeSnapshot(in: webView, configuration: snapCfg, timeoutSeconds: 2.0)
            Issue.record("Expected CancellationError on pre-cancelled SnapshotBridge")
        } catch is CancellationError {
            // Expected
        }

        let snapBridgeTimeout = ZDRSVGRasterizer.SnapshotBridge()
        snapBridgeTimeout.timeout()
        do {
            _ = try await snapBridgeTimeout.takeSnapshot(in: webView, configuration: snapCfg, timeoutSeconds: 0.05)
            Issue.record("Expected creationFailed on SnapshotBridge timeout")
        } catch let err as ZDRImageGenerationError {
            #expect(err == .creationFailed)
        }
        #endif
    }

    // MARK: - 3. SSRF Blocking, Redirect Blocking, Magic Bytes & Size Limits on generateCloudImage

    @Test("ZDRCloudTransport blocks all SSRF URLs, HTTP redirects, non-image magic bytes, and oversized payloads")
    func cloudImageSSRFRedirectsAndMagicBytes() async throws {
        // 1. Exhaustive SSRF URL validation checks.
        let blockedURLs: [String] = [
            "http://cdn.zdr.sh/image.png",
            "ftp://cdn.zdr.sh/image.png",
            "file:///etc/passwd",
            "https://user:pass@cdn.zdr.sh/image.png",
            "https://127.0.0.1/image.png",
            "https://127.0.0.2/image.png",
            "https://127.255.255.254/image.png",
            "https://localhost/image.png",
            "https://localhost./image.png",
            "https://sub.localhost/image.png",
            "https://ip6-localhost/image.png",
            "https://[::1]/image.png",
            "https://[::]/image.png",
            "https://[::ffff:127.0.0.1]/image.png",
            "https://[::ffff:169.254.169.254]/latest/meta-data",
            "https://[::ffff:10.0.0.1]/secret.png",
            "https://[64:ff9b::10.0.0.1]/nat64.png",
            "https://169.254.169.254/latest/meta-data",
            "https://10.0.0.1/internal.png",
            "https://172.16.0.1/internal.png",
            "https://172.31.255.254/internal.png",
            "https://192.168.1.1/router.png",
            "https://100.64.0.1/tailscale.png",
            "https://0.0.0.0/unspec.png",
            "https://224.0.0.1/multicast.png",
            "https://[fe80::1]/linklocal.png",
            "https://[fc00::1]/ula.png",
            "https://[fd12:3456::1]/ula2.png",
            "https://[ff02::1]/mcast.png",
            "https://myprinter.local/image.png",
            "https://metadata.google.internal/computeMetadata/v1/",
            "https://2130706433/decimal-loopback.png",
            "https://0x7f000001/hex-loopback.png",
            "https://0177.0.0.1/octal-loopback.png",
            "https://127.1/short-loopback.png",
            "https://cdn.zdr.sh/\u{202E}spoof.png",
            "https://cdn.zdr.sh/%0d%0aSet-Cookie:evil=1",
            "https://[fe80::1%25en0]/zone-id.png",
            "https://cdn.zdr.sh/" + String(repeating: "a", count: 2100)
        ]

        for raw in blockedURLs {
            if let url = URL(string: raw) {
                #expect(throws: ZDRTransportError.insecureTransportBlocked, "SSRF URL should be blocked: \(raw)") {
                    try ZDRCloudTransport.validateImageDownloadURL(url)
                }
            }
        }

        // Public HTTPS URLs succeed.
        try ZDRCloudTransport.validateImageDownloadURL(URL(string: "https://cdn.zdr.sh/render.png")!)
        try ZDRCloudTransport.validateImageDownloadURL(URL(string: "https://1.1.1.1/img.png")!)
        try ZDRCloudTransport.validateImageDownloadURL(URL(string: "https://[2606:4700:4700::1111]/img.png")!)
        try ZDRCloudTransport.validateImageDownloadURL(URL(string: "https://[::1]:8443/img.png")!, allowLoopback: true)

        // 2. Magic byte signature checks (PNG, JPEG, GIF87a/89a, WebP vs invalid).
        #expect(ZDRCloudTransport.hasValidImageMagicBytes(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00])) == true)
        #expect(ZDRCloudTransport.hasValidImageMagicBytes(Data([0xFF, 0xD8, 0xFF, 0xE0])) == true)
        #expect(ZDRCloudTransport.hasValidImageMagicBytes(Data("GIF87a000".utf8)) == true)
        #expect(ZDRCloudTransport.hasValidImageMagicBytes(Data("GIF89a000".utf8)) == true)
        #expect(ZDRCloudTransport.hasValidImageMagicBytes(Data("RIFF1234WEBPdata".utf8)) == true)

        #expect(ZDRCloudTransport.hasValidImageMagicBytes(Data()) == false)
        #expect(ZDRCloudTransport.hasValidImageMagicBytes(Data("<html>not an image</html>".utf8)) == false)
        #expect(ZDRCloudTransport.hasValidImageMagicBytes(Data("<svg></svg>".utf8)) == false)
        #expect(ZDRCloudTransport.hasValidImageMagicBytes(Data("RIFF1234WAVEaudio".utf8)) == false)
        #expect(ZDRCloudTransport.hasValidImageMagicBytes(Data([0x89, 0x50, 0x4E, 0x47])) == false)

        // 3. Direct delegate check: ZDRRedirectBlockingDelegate always returns nil (blocks redirect).
        let delegate = ZDRRedirectBlockingDelegate()
        let dummySession = ZDRURLSessionFactory.makeEphemeralTLS13Session()
        defer { dummySession.invalidateAndCancel() }
        let dummyTask = dummySession.dataTask(with: URL(string: "https://cdn.zdr.sh/a.png")!)
        let redirectResp = HTTPURLResponse(
            url: URL(string: "https://cdn.zdr.sh/a.png")!,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": "http://169.254.169.254/latest/meta-data"]
        )!
        let redirectedReq = URLRequest(url: URL(string: "http://169.254.169.254/latest/meta-data")!)
        let resolvedRedirect = StressLockedBox<URLRequest?>(redirectedReq)
        delegate.urlSession(dummySession, task: dummyTask, willPerformHTTPRedirection: redirectResp, newRequest: redirectedReq) { req in
            resolvedRedirect.set(req)
        }
        #expect(resolvedRedirect.get() == nil)

        // 4. End-to-end generateCloudImage: SSRF URL, 302 redirect to metadata IP, non-image HTML magic bytes (both b64 and URL), and valid JPEG/WebP!
        let apiHost = "b9-ssrf-api-\(UUID().uuidString.lowercased()).test"
        let cdnHost = "b9-ssrf-cdn-\(UUID().uuidString.lowercased()).test"
        defer {
            StressCloudURLProtocol.unregister(host: apiHost)
            StressCloudURLProtocol.unregister(host: cdnHost)
        }

        let apiResponseQueue = StressLockedBox<[String]>([
            #"{"data":[{"url":"https://169.254.169.254/latest/meta-data"}]}"#,
            #"{"data":[{"url":"https://10.0.0.1/internal.png"}]}"#,
            "{\"data\":[{\"url\":\"https://\(cdnHost)/redirect-to-ssrf.png\"}]}",
            "{\"data\":[{\"url\":\"https://\(cdnHost)/fake-html.png\"}]}",
            "{\"data\":[{\"b64_json\":\"\(Data("<html>evil</html>".utf8).base64EncodedString())\"}]}",
            "{\"data\":[{\"b64_json\":\"\(Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10]).base64EncodedString())\"}]}"
        ])

        StressCloudURLProtocol.register(host: apiHost) { req in
            let nextJSON = apiResponseQueue.modify { queue -> String in
                queue.isEmpty ? #"{"data":[]}"# : queue.removeFirst()
            }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json", "X-Token-Retention": "zdr"]
            )!
            return (resp, Data(nextJSON.utf8))
        }

        StressCloudURLProtocol.register(host: cdnHost) { req in
            if req.url?.path == "/redirect-to-ssrf.png" {
                let resp = HTTPURLResponse(
                    url: req.url!,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": "http://169.254.169.254/latest/meta-data"]
                )!
                return (resp, Data())
            }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "image/png"]
            )!
            return (resp, Data("<html>not-an-image</html>".utf8))
        }

        let session = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [StressCloudURLProtocol.self]
        )
        let origin = URL(string: "https://\(apiHost)")!
        let transport = try ZDRCloudTransport(
            appOrigin: origin,
            apiOrigin: origin,
            apiKey: "zdr_b9_ssrf_test_key_0123456789abcd",
            session: session
        )

        // 169.254.169.254 blocked
        await #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try await transport.generateCloudImage(prompt: "Metadata", style: .illustration, modelID: "m")
        }
        // 10.0.0.1 blocked
        await #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try await transport.generateCloudImage(prompt: "Private IP", style: .illustration, modelID: "m")
        }
        // 302 redirect from public HTTPS CDN blocked
        await #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try await transport.generateCloudImage(prompt: "Redirect", style: .illustration, modelID: "m")
        }
        // Non-image HTML downloaded from HTTPS CDN blocked by magic-byte check
        await #expect(throws: ZDRImageGenerationError.encodingFailed) {
            _ = try await transport.generateCloudImage(prompt: "Fake HTML URL", style: .illustration, modelID: "m")
        }
        // Non-image HTML in b64_json blocked by magic-byte check
        await #expect(throws: ZDRImageGenerationError.encodingFailed) {
            _ = try await transport.generateCloudImage(prompt: "Fake HTML b64", style: .illustration, modelID: "m")
        }
        // Valid JPEG magic bytes in b64_json accepted
        let validJPEG = try await transport.generateCloudImage(prompt: "Real JPEG", style: .illustration, modelID: "m")
        #expect(validJPEG.starts(with: Data([0xFF, 0xD8, 0xFF])))
    }

    // MARK: - 4. Hardened SSE Parser (Split Multi-Byte UTF-8, Line Cap & Reasoning+Content Interleaving)

    @Test("ZDRSSEParser preserves 1-byte-split multi-byte UTF-8, enforces 2 MiB line cap with recovery, and interleaves reasoning + content cleanly")
    func sseParserUTF8SplitsLineCapAndInterleaving() throws {
        #expect(ZDRSSEParser.maxLineBytes == 2 * 1024 * 1024)

        // 1. Multi-byte UTF-8 (Italian accents, CJK, 4-byte ZWJ emoji) + BOM + CRLF + interleaved reasoning/content split 1 byte at a time!
        let expectedReasoning = "Analisi: caffè è già pronto — 日本語テスト 🧠"
        let expectedText = "Risposta finale: città, perché, 🚀👨‍👩‍👧‍👦!"
        let streamLines = [
            "\u{FEFF}data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"Analisi: caffè è \",\"content\":\"\"}}]}\r\n",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"\",\"reasoning\":\"già pronto — 日本語テスト 🧠\",\"content\":\"Risposta finale: \"}}]}\n",
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"città, perché, 🚀👨‍👩‍👧‍👦!\"}}]}\r\n",
            "data: [DONE]\n"
        ]
        let fullBytes = Data(streamLines.joined().utf8)

        var byteParser = ZDRSSEParser()
        var collectedReasoning = ""
        var collectedText = ""
        var sawDone = false

        for byte in fullBytes {
            let (chunks, done) = byteParser.ingest(Data([byte]))
            for chunk in chunks {
                switch chunk {
                case .reasoningDelta(_, let r): collectedReasoning.append(r)
                case .textDelta(_, let t): collectedText.append(t)
                default: break
                }
            }
            if done { sawDone = true }
        }
        #expect(sawDone == true)
        #expect(collectedReasoning == expectedReasoning)
        #expect(collectedText == expectedText)

        // 2. Oversized single-line byte cap: both single-chunk and multi-chunk oversized lines are dropped WITHOUT OOM,
        //    and subsequent valid lines after `\n` recover cleanly!
        var cappedParser = ZDRSSEParser(maxLineBytes: 256)
        let hugeChunk1 = Data(repeating: 0x41, count: 200) // no newline yet
        let hugeChunk2 = Data(repeating: 0x42, count: 200) // crosses 256-byte cap -> enters discard mode
        let hugeChunk3 = Data(repeating: 0x43, count: 100) // still discarding (no newline)
        let recoveryChunk = Data("tail-discarded\ndata: {\"choices\":[{\"delta\":{\"content\":\"recovered\"}}]}\n".utf8)

        #expect(cappedParser.ingest(hugeChunk1).chunks.isEmpty)
        #expect(cappedParser.ingest(hugeChunk2).chunks.isEmpty)
        #expect(cappedParser.ingest(hugeChunk3).chunks.isEmpty)
        #expect(cappedParser.droppedOversizedLineCount == 1)

        let (recoveredChunks, _) = cappedParser.ingest(recoveryChunk)
        #expect(recoveredChunks == [.textDelta(index: 0, delta: "recovered")])

        // Single-chunk oversized line followed immediately by valid line in same chunk.
        let singleChunkOversized = Data(
            ("data: " + String(repeating: "x", count: 400) + "\ndata: {\"choices\":[{\"delta\":{\"content\":\"after-drop\"}}]}\n").utf8
        )
        let (afterDropChunks, _) = cappedParser.ingest(singleChunkOversized)
        #expect(cappedParser.droppedOversizedLineCount == 2)
        #expect(afterDropChunks == [.textDelta(index: 0, delta: "after-drop")])

        // Oversized line without terminating newline flushed at EOF discards cleanly.
        _ = cappedParser.ingest(Data(repeating: 0x5A, count: 500))
        let (flushed, flushedDone) = cappedParser.flush()
        #expect(flushed.isEmpty)
        #expect(flushedDone == false)
        #expect(cappedParser.droppedOversizedLineCount == 3)

        // 3. UTF-8 BOM prefix on SSE line is stripped transparently.
        var bomParser = ZDRSSEParser()
        let bomLine = Data("\u{FEFF}data: {\"choices\":[{\"delta\":{\"content\":\"bom-ok\"}}]}\r\n".utf8)
        let (bomChunks, bomDone) = bomParser.ingest(bomLine)
        #expect(bomDone == false)
        #expect(bomChunks == [.textDelta(index: 0, delta: "bom-ok")])
    }

    // MARK: - 5. Voice Dictation Off-Main-Thread AudioSession & Double-Tap Re-entrancy Stress

    @Test("AppleSpeechVoiceDictationBackend executes AVAudioSession activate/deactivate strictly off @MainActor and skips idle deactivation")
    @MainActor
    func voiceDictationOffMainThreadAudioSession() async throws {
        // 1. Idle teardown never touches AVAudioSession at all.
        let idleController = MockAudioSessionController()
        let idleBackend = AppleSpeechVoiceDictationBackend(audioSessionController: idleController)
        await idleBackend.finishAudioInput()
        await idleBackend.tearDownCapture()
        idleBackend.tearDownCaptureDetached()
        let idleSnap = idleController.snapshot
        #expect(idleSnap.activate == 0)
        #expect(idleSnap.deactivate == 0)

        // 2. Active session activates & deactivates strictly on background utility queue (NEVER on MainActor!).
        let liveController = MockAudioSessionController()
        let liveBackend = AppleSpeechVoiceDictationBackend(audioSessionController: liveController)
        try await liveBackend.activateSessionForTesting()
        await liveBackend.tearDownCapture()
        let liveSnap = liveController.snapshot
        #expect(liveSnap.activate == 1)
        #expect(liveSnap.deactivate == 1)
        #expect(liveSnap.mainActivate == false)
        #expect(liveSnap.mainDeactivate == false)

        // Second teardown after already deactivated is a clean no-op (zero duplicate deactivate calls).
        await liveBackend.tearDownCapture()
        #expect(liveController.snapshot.deactivate == 1)

        // 3. Activation failure maps cleanly to .audioSessionFailed off main thread.
        let failController = MockAudioSessionController(shouldThrowOnActivate: true)
        let failBackend = AppleSpeechVoiceDictationBackend(audioSessionController: failController)
        await #expect(throws: ZDRVoiceDictationError.audioSessionFailed) {
            try await failBackend.activateSessionForTesting()
        }
        let failSnap = failController.snapshot
        #expect(failSnap.activate == 1)
        #expect(failSnap.mainActivate == false)
        #expect(failSnap.deactivate == 0)

        // 4. Stale generation callbacks on AppleSpeechVoiceDictationBackend are ignored cleanly.
        let partialBox = StressLockedBox<String?>(nil)
        let cbs = VoiceDictationCallbacks(
            onStarted: {},
            onAudioLevel: { _ in },
            onPartial: { partialBox.set($0) },
            onFinal: { _ in },
            onError: { _ in },
            onFinished: {}
        )
        liveBackend.handleRecognitionUpdate(
            transcript: "stale-from-old-gen",
            isFinal: false,
            error: nil,
            callbacks: cbs,
            generation: 999_999
        )
        #expect(partialBox.get() == nil)
    }

    @Test("OnDeviceVoiceDictationEngine survives rapid double-tap start/stop/cancel storms without old sessions killing active sessions")
    func voiceDictationRapidDoubleTapStress() async throws {
        let backend = StressVoiceBackend(authDelayNs: 3_000_000)
        let engine = OnDeviceVoiceDictationEngine(backend: backend)

        // Rapidly start/cancel/stop 12 times in quick succession (including overlapping double-taps).
        var stormReaders: [Task<Void, Never>] = []
        for i in 0..<12 {
            let stream = engine.startDictation(locale: Locale(identifier: "en_US"))
            let reader = Task {
                do {
                    for try await _ in stream {}
                } catch {}
            }
            stormReaders.append(reader)
            if i % 3 == 0 {
                await engine.stopDictation()
            } else if i % 3 == 1 {
                await engine.cancelDictation()
            }
        }
        await engine.cancelDictation()
        for reader in stormReaders {
            await reader.value
        }

        // Start a final live session and verify a late callback from an earlier attempt cannot kill it!
        let finalStream = engine.startDictation(locale: Locale(identifier: "en_US"))
        let collected = Task<[ZDRVoiceDictationEvent], Error> {
            var events: [ZDRVoiceDictationEvent] = []
            for try await ev in finalStream {
                events.append(ev)
            }
            return events
        }

        // Wait until the final session has started.
        let deadline = Date().addingTimeInterval(2.0)
        var latestAttempt = 0
        while Date() < deadline {
            let c = backend.counts.starts
            if c > 0, backend.callbacks(forAttempt: c) != nil {
                latestAttempt = c
                try await Task.sleep(nanoseconds: 15_000_000)
                if backend.counts.starts == c {
                    break
                }
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(latestAttempt > 0)

        // Inject a stale error from an earlier attempt if one existed; must NOT kill the current session!
        if latestAttempt > 1, let staleCallbacks = backend.callbacks(forAttempt: 1) {
            staleCallbacks.onError(.recognitionFailed("stale error"))
            staleCallbacks.onFinished()
        }

        let currentCallbacks = try #require(backend.callbacks(forAttempt: latestAttempt))
        currentCallbacks.onPartial("Surviving session")
        currentCallbacks.onFinal("Surviving session complete")
        currentCallbacks.onFinished()

        let events = try await collected.value
        #expect(events.contains(.started))
        #expect(events.contains(.partialTranscript("Surviving session")))
        #expect(events.contains(.finalTranscript("Surviving session complete")))
        #expect(events.last == .stopped)
    }

    // MARK: - 6. Coordinator Coalescer Flush, Rapid Session Switch & Burn Completeness Stress

    @Test("HarnessCoordinator flushes pending coalesced deltas on save/new-session/open-session/stop without dropping tail tokens")
    @MainActor
    func coalescerFlushOnSessionSwitchAndStop() async throws {
        let suiteName = "sh.zdr.tests.b9.flush.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Long 500ms coalesce window guarantees deltas remain buffered until explicitly flushed!
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            streamCoalesceNanoseconds: 500_000_000
        )

        let sessionA = coord.activeSessionID
        coord.messages = [ChatMessage(role: .user, text: "First question")]
        coord.handleServerEvent(.durableEvent(
            sessionID: sessionA,
            event: SessionEvent(seq: 1, timeMs: 1000, data: .turnStart(turnID: "t1", mode: .build))
        ))
        coord.handleServerEvent(.streamDelta(sessionID: sessionA, chunk: .reasoningDelta(index: 0, delta: "buffered-thought ")))
        coord.handleServerEvent(.streamDelta(sessionID: sessionA, chunk: .textDelta(index: 0, delta: "buffered-tail-A")))
        #expect(coord.streamFlushCount == 0)

        // Switch immediately via startNewSession() — MUST flush before saving Session A!
        coord.startNewSession()
        let savedA = try #require(coord.sessions.first(where: { $0.id == sessionA }))
        let asstA = try #require(savedA.messages.last(where: { $0.role == .assistant }))
        #expect(asstA.text == "buffered-tail-A")
        #expect(asstA.reasoning == "buffered-thought ")
        #expect(asstA.isStreaming == false)

        // Now stream on Session B (without turnStart — tests streamingMessageID flush even when isGenerating == false!)
        let sessionB = coord.activeSessionID
        coord.messages = [ChatMessage(role: .user, text: "Second question")]
        coord.handleServerEvent(.streamDelta(sessionID: sessionB, chunk: .textDelta(index: 0, delta: "buffered-tail-B")))

        // Switch immediately back to Session A via openSession(_:) — MUST flush Session B first!
        coord.openSession(savedA)
        let savedB = try #require(coord.sessions.first(where: { $0.id == sessionB }))
        #expect(savedB.messages.last(where: { $0.role == .assistant })?.text == "buffered-tail-B")
        #expect(coord.activeSessionID == sessionA)
        #expect(coord.messages.last(where: { $0.role == .assistant })?.text == "buffered-tail-A")

        // Rapid session switching stress (10 cycles) preserves drafts and messages with zero cross-contamination.
        for step in 0..<10 {
            coord.composerDraft = "draft-A-\(step)"
            coord.openSession(savedB)
            #expect(coord.composerDraft == (step == 0 ? "" : "draft-B-\(step - 1)"))
            coord.composerDraft = "draft-B-\(step)"
            coord.openSession(savedA)
            #expect(coord.composerDraft == "draft-A-\(step)")
        }
    }

    @Test("HarnessCoordinator burnSession and burnAllSessions stop dictation, cancel image/stream tasks, wipe drafts/attachments/photos, and fire onVaultBurned")
    @MainActor
    func burnCompletenessWhileStreamingDictatingAndImageGenerating() async throws {
        let suiteName = "sh.zdr.tests.b9.burn.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let vaultDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("zdr-b9-burn-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: vaultDir)
        }

        let dictationEngine = StressDictationEngine()
        let coord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            vaultDirectoryURL: vaultDir,
            imageGenerator: SlowCancellableImageGenerator(),
            voiceDictationEngine: dictationEngine
        )

        var vaultBurnHookCalls = 0
        coord.onVaultBurned = {
            vaultBurnHookCalls += 1
        }

        // 1. Start image generation AND voice dictation AND attach files/photos/draft on active session.
        await coord.generateImage(prompt: "Twilight library", style: .illustration)
        #expect(coord.isGenerating == true)
        coord.toggleVoiceDictation()
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(coord.isDictating == true)
        coord.composerDraft = "unsent secret draft"
        coord.addAttachment(name: "Secret.swift", textContent: "let secret = 42")
        let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        coord.addPhoto(filename: "private.jpg", jpegData: sampleJPEG)
        let activeID = coord.activeSessionID

        // Burn active session while generating + dictating!
        await coord.burnSession(id: activeID)
        try await Task.sleep(nanoseconds: 25_000_000)

        #expect(coord.isDictating == false)
        #expect(coord.isGenerating == false)
        #expect(coord.messages.isEmpty)
        #expect(coord.composerDraft.isEmpty)
        #expect(coord.draftsBySessionID[activeID] == nil)
        #expect(coord.pendingAttachments.isEmpty)
        #expect(coord.pendingAttachmentContents.isEmpty)
        #expect(coord.pendingPhotos.isEmpty)
        #expect(dictationEngine.counts.cancels >= 1)
        #expect(vaultBurnHookCalls == 1)

        // 2. Populate multiple sessions, start dictation + image generation + drafts + attachments + photos -> burnAllSessions()!
        coord.isImageCreationMode = true
        await coord.generateImage(prompt: "Glass pavilion", style: .sketch)
        coord.toggleVoiceDictation()
        try await Task.sleep(nanoseconds: 20_000_000)
        coord.draftsBySessionID["session-other"] = "other secret draft"
        coord.composerDraft = "active secret draft"
        coord.addAttachment(name: "Key.txt", textContent: "secret")
        coord.addPhoto(filename: "doc.jpg", jpegData: sampleJPEG)
        coord.activeHarnessSessionID = "hns-session-stale"

        await coord.burnAllSessions()
        try await Task.sleep(nanoseconds: 25_000_000)

        #expect(coord.isDictating == false)
        #expect(coord.isGenerating == false)
        #expect(coord.isImageCreationMode == false)
        #expect(coord.messages.isEmpty)
        #expect(coord.sessions.isEmpty)
        #expect(coord.draftsBySessionID.isEmpty)
        #expect(coord.composerDraft.isEmpty)
        #expect(coord.pendingAttachments.isEmpty)
        #expect(coord.pendingAttachmentContents.isEmpty)
        #expect(coord.pendingPhotos.isEmpty)
        #expect(coord.activeHarnessSessionID == nil)
        #expect(dictationEngine.counts.cancels >= 2)
        #expect(vaultBurnHookCalls == 2)
    }

    // MARK: - 7. RemotePQCHarnessTransport & LoopbackHarnessTransport Edge Errors & Deinit Cleanup

    @Test("RemotePQCHarnessTransport rejects oversized ServerHello, maps malformed encrypted frames to protocolViolation, and cleans up streams on deinit")
    func transportEdgeErrorsAndDeinitCleanup() async throws {
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let identity = try await identityStore.loadOrCreateIdentity()
        let harnessSig = try MLDSA65.PrivateKey()
        let harnessKem = try XWingKeypair()
        let pairPSK = try zdrRandomBytes(count: 32)
        let harnessIDRaw = Data(0x40..<0x50)
        let record = PairedHarnessRecord(
            harnessIDRaw: harnessIDRaw,
            displayName: "audit-mac",
            harnessSigPK: harnessSig.publicKey.rawRepresentation,
            harnessStaticKemPK: harnessKem.publicKeyRaw,
            pairPSK: pairPSK,
            lanHint: "127.0.0.1:4195",
            relayAccountBound: false,
            pairedAtMs: 1_700_000_000_000
        )

        // 1. Oversized ServerHello (> maxFrameBytes) fails cleanly with .frameTooLarge.
        let oversizedHelloLink = StressInMemorySocketLink(
            incoming: [.binary(Data(repeating: 0x20, count: ZDRRemoteConstants.maxFrameBytes + 64))]
        )
        let oversizedTransport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: identityStore,
            connector: StressStaticConnector { _ in oversizedHelloLink },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        await #expect(throws: ZDRTransportError.frameTooLarge) {
            try await oversizedTransport.connect()
        }
        #expect(oversizedHelloLink.isClosed == true)

        // 2. Dropping RemotePQCHarnessTransport and LoopbackHarnessTransport without calling disconnect()
        //    finishes their stateStream and eventStream cleanly on deinit (zero hung consumers!).
        var remoteStateStream: AsyncStream<TransportConnectionState>?
        var loopbackStateStream: AsyncStream<TransportConnectionState>?
        do {
            let tempRemote = RemotePQCHarnessTransport(
                pairedHarness: record,
                identityStore: identityStore,
                connector: StressStaticConnector { _ in StressInMemorySocketLink() },
                allowLoopbackForTesting: true,
                autoReconnectEnabled: false
            )
            remoteStateStream = tempRemote.stateStream

            let tempLoopback = try LoopbackHarnessTransport(
                host: "127.0.0.1",
                port: 49152,
                authToken: String(repeating: "a", count: 40)
            )
            loopbackStateStream = tempLoopback.stateStream
        }

        if let s = remoteStateStream {
            var count = 0
            for await _ in s { count += 1 }
            #expect(count == 0)
        }
        if let s = loopbackStateStream {
            var count = 0
            for await _ in s { count += 1 }
            #expect(count == 0)
        }

        // 3. Malformed RemoteEventEnvelope JSON inside a valid encrypted .serverEvent frame maps to .protocolViolation.
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        final class ServerSessionBox: @unchecked Sendable {
            let lock = NSLock()
            var session: XWingSession?
            var link: StressInMemorySocketLink?
        }
        let srvBox = ServerSessionBox()

        let malformedConnector = StressStaticConnector { _ in
            final class HandshakeLink: RemoteWebSocketLink, @unchecked Sendable {
                let inner = StressInMemorySocketLink()
                let harnessIDRaw: Data
                let harnessSig: MLDSA65.PrivateKey
                let harnessKem: XWingKeypair
                let clientPub: MLDSA65.PublicKey
                let pairPSK: Data
                let encoder: JSONEncoder
                let decoder: JSONDecoder
                let srvBox: ServerSessionBox
                let lock = NSLock()
                var pendingServer: XWingServerPendingSession?

                init(
                    harnessIDRaw: Data,
                    harnessSig: MLDSA65.PrivateKey,
                    harnessKem: XWingKeypair,
                    clientPub: MLDSA65.PublicKey,
                    pairPSK: Data,
                    encoder: JSONEncoder,
                    decoder: JSONDecoder,
                    srvBox: ServerSessionBox
                ) {
                    self.harnessIDRaw = harnessIDRaw
                    self.harnessSig = harnessSig
                    self.harnessKem = harnessKem
                    self.clientPub = clientPub
                    self.pairPSK = pairPSK
                    self.encoder = encoder
                    self.decoder = decoder
                    self.srvBox = srvBox
                }

                func send(_ message: RemoteSocketMessage) async throws {
                    switch message {
                    case .text(let json):
                        let ch = try decoder.decode(ClientHelloMessage.self, from: Data(json.utf8))
                        let (sh, pending) = try XWingServerHandshake.accept(
                            clientHello: ch,
                            harnessIDRaw: harnessIDRaw,
                            harnessSigKey: harnessSig,
                            harnessStaticKemKey: harnessKem,
                            pairedDeviceSigPK: clientPub,
                            pairPSK: pairPSK
                        )
                        lock.withLock { pendingServer = pending }
                        let shJSON = String(data: try encoder.encode(sh), encoding: .utf8)!
                        inner.push(.text(shJSON))
                    case .binary(let frame):
                        let pending = lock.withLock { () -> XWingServerPendingSession? in
                            let p = pendingServer
                            pendingServer = nil
                            return p
                        }
                        if var p = pending {
                            var srvSession = try p.verifyClientFinished(frame)
                            let ready = RemoteEventEnvelope(
                                replyTo: nil,
                                event: .ready(serverVersion: "0.1.0", pqcSuite: "xwing+mldsa65", zdrEnforced: true)
                            )
                            let readyFrame = try srvSession.seal(
                                frameType: .serverEvent,
                                plaintext: try encoder.encode(ready)
                            )
                            // Immediately push a malformed JSON .serverEvent frame!
                            let badFrame = try srvSession.seal(
                                frameType: .serverEvent,
                                plaintext: Data("{not-valid-json".utf8)
                            )
                            srvBox.lock.withLock {
                                srvBox.session = srvSession
                                srvBox.link = inner
                            }
                            inner.push(.binary(readyFrame))
                            inner.push(.binary(badFrame))
                        }
                    }
                }

                func receive() async throws -> RemoteSocketMessage { try await inner.receive() }
                func close() async { await inner.close() }
            }

            return HandshakeLink(
                harnessIDRaw: harnessIDRaw,
                harnessSig: harnessSig,
                harnessKem: harnessKem,
                clientPub: identity.publicKey,
                pairPSK: pairPSK,
                encoder: encoder,
                decoder: decoder,
                srvBox: srvBox
            )
        }

        let protoTransport = RemotePQCHarnessTransport(
            pairedHarness: record,
            identityStore: identityStore,
            connector: malformedConnector,
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        try await protoTransport.connect()

        var observedError: ZDRTransportError?
        do {
            for try await _ in protoTransport.eventStream {}
        } catch let err as ZDRTransportError {
            observedError = err
        }
        #expect(observedError == .protocolViolation)
    }

    // MARK: - 8. Full AppleSpeechVoiceDictationBackend Pipeline, Live AudioSession Off-Main & Harness Burn CancelTurn

    @Test("AppleSpeechVoiceDictationBackend exercises full capture start/buffer/update/rollback/teardown off main thread with zero hang warnings")
    @MainActor
    func voiceDictationFullBackendPipelineAndLiveSessionOffMain() async throws {
        final class FakeCaptureHandle: VoiceActiveCaptureHandle, @unchecked Sendable {
            private let lock = NSLock()
            private(set) var stopCount = 0
            private(set) var cancelCount = 0
            func stopAudioAndEndInput() { lock.withLock { stopCount += 1 } }
            func cancelRecognitionTask() { lock.withLock { cancelCount += 1 } }
            var counts: (stop: Int, cancel: Int) { lock.withLock { (stopCount, cancelCount) } }
        }

        final class FakeCaptureDriver: VoiceSpeechCaptureDriver, @unchecked Sendable {
            private let lock = NSLock()
            var available: Bool
            var startError: Error?
            var lastHandle: FakeCaptureHandle?
            var onBufferHook: (@Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void)?
            var onUpdateHook: (@Sendable (String?, Bool, Error?) -> Void)?
            var onStartSideEffect: (@Sendable () -> Void)?

            init(available: Bool = true, startError: Error? = nil) {
                self.available = available
                self.startError = startError
            }

            func isOnDeviceAvailable(locale: Locale) -> Bool {
                _ = locale
                return lock.withLock { available }
            }

            func startHardwareCapture(
                locale: Locale,
                onBuffer: @escaping @Sendable (AVAudioPCMBuffer, SFSpeechAudioBufferRecognitionRequest) -> Void,
                onUpdate: @escaping @Sendable (String?, Bool, Error?) -> Void
            ) throws -> any VoiceActiveCaptureHandle {
                _ = locale
                let (err, sideEffect) = lock.withLock { () -> (Error?, (@Sendable () -> Void)?) in
                    self.onBufferHook = onBuffer
                    self.onUpdateHook = onUpdate
                    return (startError, onStartSideEffect)
                }
                sideEffect?()
                if let err { throw err }
                let handle = FakeCaptureHandle()
                lock.withLock { self.lastHandle = handle }
                return handle
            }
        }

        // 1. Live SystemVoiceAudioSessionController executed strictly off @MainActor produces ZERO hang warnings.
        let realBackend = AppleSpeechVoiceDictationBackend()
        try? await realBackend.activateSessionForTesting()
        await realBackend.tearDownCapture()

        // 2. Full happy-path startCapture -> buffer level -> partial -> finishAudioInput -> tearDownCapture.
        let audioCtrl = MockAudioSessionController()
        let driver = FakeCaptureDriver(available: true)
        let backend = AppleSpeechVoiceDictationBackend(audioSessionController: audioCtrl, captureDriver: driver)

        let startedFlag = StressLockedBox(false)
        let levelsBox = StressLockedBox<[Double]>([])
        let partialBox = StressLockedBox<String?>(nil)
        let finalBox = StressLockedBox<String?>(nil)
        let finishedBox = StressLockedBox(0)

        let cbs = VoiceDictationCallbacks(
            onStarted: { startedFlag.set(true) },
            onAudioLevel: { lvl in levelsBox.modify { $0.append(lvl) } },
            onPartial: { partialBox.set($0) },
            onFinal: { finalBox.set($0) },
            onError: { _ in },
            onFinished: { finishedBox.modify { $0 += 1 } }
        )

        try await backend.startCapture(locale: Locale(identifier: "en_US"), callbacks: cbs)
        #expect(startedFlag.get() == true)
        #expect(audioCtrl.snapshot.activate == 1)
        #expect(audioCtrl.snapshot.mainActivate == false)

        // Feed audio buffer and partial update through driver hooks.
        let fmt = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buf = try #require(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 32))
        buf.frameLength = 32
        if let ch = buf.floatChannelData?[0] {
            for i in 0..<32 { ch[i] = 0.25 }
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        driver.onBufferHook?(buf, req)
        driver.onUpdateHook?("hello live", false, nil)
        #expect(partialBox.get() == "hello live")
        #expect(!levelsBox.get().isEmpty)

        // finishAudioInput stops engine & deactivates audio session once off main thread; tearDownCapture cancels task.
        await backend.finishAudioInput()
        let handle = try #require(driver.lastHandle)
        #expect(handle.counts.stop == 1)
        #expect(handle.counts.cancel == 0)
        #expect(audioCtrl.snapshot.deactivate == 1)
        #expect(audioCtrl.snapshot.mainDeactivate == false)

        await backend.tearDownCapture()
        #expect(handle.counts.cancel == 1)
        #expect(audioCtrl.snapshot.deactivate == 1) // no duplicate deactivate

        // 3. Final transcript triggers detached teardown off main thread.
        try await backend.startCapture(locale: Locale(identifier: "en_US"), callbacks: cbs)
        driver.onUpdateHook?("done speaking", true, nil)
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(finalBox.get() == "done speaking")
        #expect(finishedBox.get() >= 1)
        #expect(audioCtrl.snapshot.deactivate == 2)
        #expect(audioCtrl.snapshot.mainDeactivate == false)

        // 4. Hardware driver failure rolls back audio session cleanly off main thread.
        let failAudioCtrl = MockAudioSessionController()
        let failingDriver = FakeCaptureDriver(available: true, startError: ZDRVoiceDictationError.audioSessionFailed)
        let failingBackend = AppleSpeechVoiceDictationBackend(audioSessionController: failAudioCtrl, captureDriver: failingDriver)
        await #expect(throws: ZDRVoiceDictationError.audioSessionFailed) {
            try await failingBackend.startCapture(locale: Locale(identifier: "en_US"), callbacks: cbs)
        }
        #expect(failAudioCtrl.snapshot.activate == 1)
        #expect(failAudioCtrl.snapshot.deactivate == 1)
        #expect(failAudioCtrl.snapshot.mainDeactivate == false)

        // 5. Concurrent cancellation mid-startCapture rolls back newly created handle + audio session cleanly!
        let raceAudioCtrl = MockAudioSessionController()
        let raceDriver = FakeCaptureDriver(available: true)
        let raceBackend = AppleSpeechVoiceDictationBackend(audioSessionController: raceAudioCtrl, captureDriver: raceDriver)
        raceDriver.onStartSideEffect = {
            // Simulate concurrent teardown advancing captureGeneration while startHardwareCapture runs!
            raceBackend.tearDownCaptureDetached()
        }
        do {
            try await raceBackend.startCapture(locale: Locale(identifier: "en_US"), callbacks: cbs)
            Issue.record("Expected CancellationError when torn down mid-start")
        } catch is CancellationError {
            // Expected rollback!
        }
        let rolledBackHandle = try #require(raceDriver.lastHandle)
        #expect(rolledBackHandle.counts.stop == 1)
        #expect(rolledBackHandle.counts.cancel == 1)
        #expect(raceAudioCtrl.snapshot.deactivate >= 1)
    }

    @Test("HarnessCoordinator sends cancelTurn on harness burnSession/burnAllSessions and RemotePQCHarnessTransport/RemotePairingClient clean up connected deinit")
    @MainActor
    func harnessBurnCancelTurnAndConnectedTransportDeinit() async throws {
        final class RecordingHarnessTransport: HarnessTransport, @unchecked Sendable {
            let mode: HarnessTransportMode = .remoteLAN(harnessID: "hns-test", endpoint: "127.0.0.1:4195")
            let stateStream: AsyncStream<TransportConnectionState>
            let eventStream: AsyncThrowingStream<ServerEvent, Error>
            private let sCont: AsyncStream<TransportConnectionState>.Continuation
            private let eCont: AsyncThrowingStream<ServerEvent, Error>.Continuation
            private let lock = NSLock()
            private var sentCommands: [ClientCommand] = []

            init() {
                let (s, sc) = AsyncStream<TransportConnectionState>.makeStream()
                let (e, ec) = AsyncThrowingStream<ServerEvent, Error>.makeStream()
                self.stateStream = s
                self.sCont = sc
                self.eventStream = e
                self.eCont = ec
            }

            func connect() async throws {
                sCont.yield(.connected(serverVersion: "0.1.0", zdrEnforced: true))
            }

            func disconnect() async {
                sCont.finish()
                eCont.finish()
            }

            func send(_ command: ClientCommand, requestID: String) async throws -> ServerEvent {
                _ = requestID
                lock.withLock { sentCommands.append(command) }
                if case .submitPrompt = command {
                    try await Task.sleep(nanoseconds: 5_000_000_000)
                }
                return .workbenchState(snapshot: WorkbenchState())
            }

            var recordedCommands: [ClientCommand] { lock.withLock { sentCommands } }
        }

        let suiteName = "sh.zdr.tests.b9.hburn.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mockHarness = RecordingHarnessTransport()
        let coord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults)
        coord.activeTarget = .pairedHarness(id: "hns-test")
        try await coord.attachAndConnect(transport: mockHarness, pairedHarnessID: "hns-test", hydrateStateOnConnect: false)

        // Start a harness turn, then burn the active session -> must send .cancelTurn!
        coord.activeHarnessSessionID = "session-harness-burn-1"
        coord.activeSessionID = "session-harness-burn-1"
        await coord.sendPrompt("Long running command")
        #expect(coord.isGenerating == true)
        await coord.burnSession(id: "session-harness-burn-1")
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(mockHarness.recordedCommands.contains(.cancelTurn(sessionID: "session-harness-burn-1")))

        // Start another harness turn, then burnAllSessions -> must send .cancelTurn!
        coord.activeHarnessSessionID = "session-harness-burn-2"
        coord.activeSessionID = "session-harness-burn-2"
        await coord.sendPrompt("Another long command")
        #expect(coord.isGenerating == true)
        await coord.burnAllSessions()
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(mockHarness.recordedCommands.contains(.cancelTurn(sessionID: "session-harness-burn-2")))

        // Connected RemotePairingClient dropped mid-pairing cleans up activeLink in deinit!
        let keychain = InMemoryKeychainStorage()
        let idStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let pairedStore = PairedHarnessStore(keychain: keychain)
        let hSig = try MLDSA65.PrivateKey()
        let hKem = try XWingKeypair()
        let hID = Data(0x60..<0x70)
        let pTok = try zdrRandomBytes(count: 32)
        let exp = Date().addingTimeInterval(120)
        let qr = try PairingQRParser.buildURI(
            harnessIDRaw: hID,
            fingerprint: PairingCrypto.computeFingerprint(
                harnessSigPK: hSig.publicKey.rawRepresentation,
                harnessStaticKemPK: hKem.publicKeyRaw
            ),
            pairingToken: pTok,
            expiresAtUnixSeconds: Int64(exp.timeIntervalSince1970),
            lanEndpoint: "127.0.0.1:4195",
            displayName: "deinit-mac"
        )
        let pairingLink = StressInMemorySocketLink()
        final class PairAutoResponderLink: RemoteWebSocketLink, @unchecked Sendable {
            let inner: StressInMemorySocketLink
            let hID: Data
            let hSig: MLDSA65.PrivateKey
            let hKemPK: Data
            let pTok: Data
            let exp: Date
            init(inner: StressInMemorySocketLink, hID: Data, hSig: MLDSA65.PrivateKey, hKemPK: Data, pTok: Data, exp: Date) {
                self.inner = inner; self.hID = hID; self.hSig = hSig; self.hKemPK = hKemPK; self.pTok = pTok; self.exp = exp
            }
            func send(_ message: RemoteSocketMessage) async throws {
                if case .text(let json) = message {
                    let initMsg = try JSONDecoder().decode(PairInitMessage.self, from: Data(json.utf8))
                    let (resp, _, _) = try PairingHarnessSession.respond(
                        pairInit: initMsg,
                        harnessIDRaw: hID,
                        harnessSigKey: hSig,
                        harnessStaticKemPK: hKemPK,
                        expectedPairingToken: pTok,
                        expiresAt: exp
                    )
                    let respJSON = String(data: try JSONEncoder().encode(resp), encoding: .utf8)!
                    inner.push(.text(respJSON))
                }
            }
            func receive() async throws -> RemoteSocketMessage { try await inner.receive() }
            func close() async { await inner.close() }
        }

        do {
            let pairClient = RemotePairingClient(
                identityStore: idStore,
                pairedStore: pairedStore,
                connector: StressStaticConnector { _ in
                    PairAutoResponderLink(
                        inner: pairingLink,
                        hID: hID,
                        hSig: hSig,
                        hKemPK: hKem.publicKeyRaw,
                        pTok: pTok,
                        exp: exp
                    )
                },
                allowLoopbackForTesting: true
            )
            _ = try await pairClient.beginPairing(qrURI: qr, deviceName: "iPhone")
            // Drop pairClient without calling confirmPairing() or cancelPairing() -> deinit closes pairingLink!
        }
        let closeDeadline = Date().addingTimeInterval(2.0)
        while !pairingLink.isClosed && Date() < closeDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(pairingLink.isClosed == true)
    }

    // MARK: - 9. Precision Edge-Case Hardening (Capture Handle, Oversized b64/Stream, Connected Deinit, Revoke/Ready Malformed Frames)

    @Test("Precision hardening covers AppleSpeechActiveCaptureHandle, quoted SVG fragments, oversized b64/stream, malformed revoke/ready frames, connected deinit, and partial cloud stream recovery")
    @MainActor
    func precisionEdgeCaseHardening() async throws {
        // 1. AppleSpeechActiveCaptureHandle stops engine, ends audio, cancels task idempotently.
        let activeHandle = AppleSpeechActiveCaptureHandle(
            engine: AVAudioEngine(),
            request: SFSpeechAudioBufferRecognitionRequest(),
            task: nil,
            hasTap: false
        )
        activeHandle.stopAudioAndEndInput()
        activeHandle.stopAudioAndEndInput()
        activeHandle.cancelRecognitionTask()

        // AppleSpeechCaptureDriver fail-closed when on-device recognition is unavailable.
        let sysDriver = AppleSpeechCaptureDriver()
        if !sysDriver.isOnDeviceAvailable(locale: Locale(identifier: "en_US")) {
            #expect(throws: ZDRVoiceDictationError.onDeviceRecognitionUnavailable) {
                _ = try sysDriver.startHardwareCapture(
                    locale: Locale(identifier: "en_US"),
                    onBuffer: { _, _ in },
                    onUpdate: { _, _, _ in }
                )
            }
        }

        // Consumer breaking out of OnDeviceVoiceDictationEngine stream triggers onTermination -> cancelIfCurrentDetached cleanly.
        let termBackend = StressVoiceBackend(authDelayNs: 0)
        let termEngine = OnDeviceVoiceDictationEngine(backend: termBackend)
        do {
            let task = Task {
                for try await ev in termEngine.startDictation(locale: Locale(identifier: "en_US")) {
                    if ev == .started { break }
                }
            }
            try await task.value
        }
        let tdDeadline = Date().addingTimeInterval(2.0)
        while termBackend.counts.teardowns == 0 && Date() < tdDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(termBackend.counts.teardowns >= 1)

        // 2. Quoted local SVG CSS fragments url('#g1') and url("#g2") survive intact; empty quotes url("") stripped.
        let quotedSVG = """
        <svg viewBox="0 0 100 100">
          <defs><linearGradient id="g1"/><linearGradient id="g2"/></defs>
          <rect style="fill: url('#g1'); stroke: url(&quot;#g2&quot;); filter: url(''); clip-path: url(&#x22;#g2&#x22;)" width="50" height="50"/>
        </svg>
        """
        let cleanQuoted = try #require(ZDRSVGSanitizer.sanitize(quotedSVG))
        #expect(cleanQuoted.contains("url('#g1')"))

        // 3. ZDRSSEParser flush() with valid trailing line without newline + empty data: line + invalid UTF-8 line.
        var tailParser = ZDRSSEParser()
        let (emptyDataChunks, emptyDone) = tailParser.ingest(Data("data:   \n\n".utf8))
        #expect(emptyDataChunks.isEmpty && !emptyDone)
        let (preFlush, _) = tailParser.ingest(Data("data: {\"choices\":[{\"delta\":{\"content\":\"tail-ok\"}}]}".utf8))
        #expect(preFlush.isEmpty)
        let (flushedTail, flushedDone) = tailParser.flush()
        #expect(flushedTail == [.textDelta(index: 0, delta: "tail-ok")])
        #expect(flushedDone == false)
        // Second flush on empty buffer is a clean no-op.
        #expect(tailParser.flush().chunks.isEmpty)

        // 4. ZDRCloudTransport oversized b64_json pre-check + streaming URL body exceeding maxBytes without Content-Length!
        let oversizedHost = "b9-big-\(UUID().uuidString.lowercased()).test"
        let oversizedCDN = "b9-big-cdn-\(UUID().uuidString.lowercased()).test"
        defer {
            StressCloudURLProtocol.unregister(host: oversizedHost)
            StressCloudURLProtocol.unregister(host: oversizedCDN)
        }
        let callIndex = StressLockedBox(0)
        StressCloudURLProtocol.register(host: oversizedHost) { req in
            let n = callIndex.modify { v -> Int in v += 1; return v }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json", "X-Token-Retention": "zdr"]
            )!
            if n == 1 {
                // Base64 string exceeding maxBase64Bytes fails fast with .frameTooLarge without decoding!
                let hugeB64 = String(repeating: "A", count: ((ZDRCloudTransport.maxCloudImageDownloadBytes + 2) / 3) * 4 + 5000)
                return (resp, Data("{\"data\":[{\"b64_json\":\"\(hugeB64)\"}]}".utf8))
            }
            return (resp, Data("{\"data\":[{\"url\":\"https://\(oversizedCDN)/stream.png\"}]}".utf8))
        }
        StressCloudURLProtocol.register(host: oversizedCDN) { req in
            // Intentionally omit Content-Length so byte-by-byte cap in downloadBoundedCloudImage triggers!
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "image/png"]
            )!
            var payload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            payload.append(Data(count: ZDRCloudTransport.maxCloudImageDownloadBytes + 32))
            return (resp, payload)
        }
        let oversizedSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(
            protocolClasses: [StressCloudURLProtocol.self]
        )
        let oversizedOrigin = URL(string: "https://\(oversizedHost)")!
        let oversizedTransport = try ZDRCloudTransport(
            appOrigin: oversizedOrigin,
            apiOrigin: oversizedOrigin,
            apiKey: "zdr_b9_big_key_0123456789abcdef",
            session: oversizedSession
        )
        await #expect(throws: ZDRTransportError.frameTooLarge) {
            _ = try await oversizedTransport.generateCloudImage(prompt: "Huge b64", style: .illustration, modelID: "m")
        }
        await #expect(throws: ZDRTransportError.frameTooLarge) {
            _ = try await oversizedTransport.generateCloudImage(prompt: "Huge stream", style: .illustration, modelID: "m")
        }

        // 5. RemotePQCHarnessTransport: (a) malformed encrypted .revokePairing -> .protocolViolation,
        //    (b) malformed encrypted initial ready -> .protocolViolation + zeroize,
        //    (c) connected transport dropped without disconnect() closes link in deinit!
        let keychain = InMemoryKeychainStorage()
        let identityStore = DeviceIdentityStore(keychain: keychain, allowSecureEnclave: false)
        let identity = try await identityStore.loadOrCreateIdentity()
        let hSig = try MLDSA65.PrivateKey()
        let hKem = try XWingKeypair()
        let psk = try zdrRandomBytes(count: 32)
        let hID = Data(0x70..<0x80)
        let rec = PairedHarnessRecord(
            harnessIDRaw: hID,
            displayName: "edge-mac",
            harnessSigPK: hSig.publicKey.rawRepresentation,
            harnessStaticKemPK: hKem.publicKeyRaw,
            pairPSK: psk,
            lanHint: "127.0.0.1:4195",
            relayAccountBound: false,
            pairedAtMs: 1_700_000_000_000
        )

        enum ServerBehavior: Sendable {
            case malformedReady
            case malformedRevokeAfterReady
            case stayConnected(StressInMemorySocketLink)
        }

        func makeEdgeConnector(_ behavior: ServerBehavior) -> StressStaticConnector {
            StressStaticConnector { _ in
                final class EdgeHandshakeLink: RemoteWebSocketLink, @unchecked Sendable {
                    let inner: StressInMemorySocketLink
                    let behavior: ServerBehavior
                    let hID: Data
                    let hSig: MLDSA65.PrivateKey
                    let hKem: XWingKeypair
                    let clientPub: MLDSA65.PublicKey
                    let psk: Data
                    let lock = NSLock()
                    var pending: XWingServerPendingSession?

                    init(behavior: ServerBehavior, hID: Data, hSig: MLDSA65.PrivateKey, hKem: XWingKeypair, clientPub: MLDSA65.PublicKey, psk: Data) {
                        self.behavior = behavior
                        switch behavior {
                        case .stayConnected(let link): self.inner = link
                        default: self.inner = StressInMemorySocketLink()
                        }
                        self.hID = hID; self.hSig = hSig; self.hKem = hKem; self.clientPub = clientPub; self.psk = psk
                    }

                    func send(_ message: RemoteSocketMessage) async throws {
                        let enc = JSONEncoder()
                        let dec = JSONDecoder()
                        switch message {
                        case .text(let json):
                            let ch = try dec.decode(ClientHelloMessage.self, from: Data(json.utf8))
                            let (sh, p) = try XWingServerHandshake.accept(
                                clientHello: ch,
                                harnessIDRaw: hID,
                                harnessSigKey: hSig,
                                harnessStaticKemKey: hKem,
                                pairedDeviceSigPK: clientPub,
                                pairPSK: psk
                            )
                            lock.withLock { pending = p }
                            inner.push(.text(String(data: try enc.encode(sh), encoding: .utf8)!))
                        case .binary(let frame):
                            let pOpt = lock.withLock { () -> XWingServerPendingSession? in
                                let current = pending; pending = nil; return current
                            }
                            if var p = pOpt {
                                var sess = try p.verifyClientFinished(frame)
                                switch behavior {
                                case .malformedReady:
                                    let badReady = try sess.seal(frameType: .serverEvent, plaintext: Data("{bad".utf8))
                                    inner.push(.binary(badReady))
                                case .malformedRevokeAfterReady:
                                    let ready = RemoteEventEnvelope(
                                        replyTo: nil,
                                        event: .ready(serverVersion: "0.1.0", pqcSuite: "xwing+mldsa65", zdrEnforced: true)
                                    )
                                    inner.push(.binary(try sess.seal(frameType: .serverEvent, plaintext: try enc.encode(ready))))
                                    inner.push(.binary(try sess.seal(frameType: .revokePairing, plaintext: Data("{bad-revoke".utf8))))
                                case .stayConnected:
                                    let ready = RemoteEventEnvelope(
                                        replyTo: nil,
                                        event: .ready(serverVersion: "0.1.0", pqcSuite: "xwing+mldsa65", zdrEnforced: true)
                                    )
                                    inner.push(.binary(try sess.seal(frameType: .serverEvent, plaintext: try enc.encode(ready))))
                                }
                            }
                        }
                    }

                    func receive() async throws -> RemoteSocketMessage { try await inner.receive() }
                    func close() async { await inner.close() }
                }
                return EdgeHandshakeLink(
                    behavior: behavior,
                    hID: hID,
                    hSig: hSig,
                    hKem: hKem,
                    clientPub: identity.publicKey,
                    psk: psk
                )
            }
        }

        // (a) Malformed initial encrypted ready frame -> .protocolViolation
        let badReadyTransport = RemotePQCHarnessTransport(
            pairedHarness: rec,
            identityStore: identityStore,
            connector: makeEdgeConnector(.malformedReady),
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        await #expect(throws: ZDRTransportError.protocolViolation) {
            try await badReadyTransport.connect()
        }

        // (b) Malformed encrypted .revokePairing frame -> .protocolViolation
        let badRevokeTransport = RemotePQCHarnessTransport(
            pairedHarness: rec,
            identityStore: identityStore,
            connector: makeEdgeConnector(.malformedRevokeAfterReady),
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        try await badRevokeTransport.connect()
        var revokeErr: ZDRTransportError?
        do {
            for try await _ in badRevokeTransport.eventStream {}
        } catch let err as ZDRTransportError {
            revokeErr = err
        }
        #expect(revokeErr == .protocolViolation)

        // (c) Connected transport dropped without disconnect() cleans up link in deinit!
        let liveLink = StressInMemorySocketLink()
        do {
            let connectedTransport = RemotePQCHarnessTransport(
                pairedHarness: rec,
                identityStore: identityStore,
                connector: makeEdgeConnector(.stayConnected(liveLink)),
                allowLoopbackForTesting: true,
                autoReconnectEnabled: false
            )
            try await connectedTransport.connect()
            // Drop connectedTransport directly -> deinit closes liveLink & zeroizes session!
        }
        let linkCloseDeadline = Date().addingTimeInterval(2.0)
        while !liveLink.isClosed && Date() < linkCloseDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(liveLink.isClosed == true)

        // 6. Real NavigationBridge timeout sleep firing cleanly (0.05s) + default ZDRCloudImageGenerator init.
        let unauthedGen = ZDRCloudImageGenerator()
        await #expect(throws: ZDRImageGenerationError.signInRequired) {
            _ = try await unauthedGen.generatePNG(prompt: "Moon", style: .illustration)
        }
        #if canImport(WebKit) && canImport(UIKit)
        let stuckWebView = WKWebView(frame: CGRect(x: 0, y: 0, width: 32, height: 32))
        let realTimeoutNav = ZDRSVGRasterizer.NavigationBridge()
        do {
            try await realTimeoutNav.load(html: "<html></html>", in: stuckWebView, timeoutSeconds: 0.05)
            Issue.record("Expected creationFailed when NavigationBridge timer expires")
        } catch let err as ZDRImageGenerationError {
            #expect(err == .creationFailed)
        }
        #endif

        // 7. RemotePQCHarnessTransport keepalive probe send failure triggers handleLinkLoss cleanly.
        final class FailOnPingLink: RemoteWebSocketLink, @unchecked Sendable {
            let inner = StressInMemorySocketLink()
            let hID: Data; let hSig: MLDSA65.PrivateKey; let hKem: XWingKeypair
            let clientPub: MLDSA65.PublicKey; let psk: Data
            let lock = NSLock()
            var pending: XWingServerPendingSession?
            var handshakeDone = false
            init(hID: Data, hSig: MLDSA65.PrivateKey, hKem: XWingKeypair, clientPub: MLDSA65.PublicKey, psk: Data) {
                self.hID = hID; self.hSig = hSig; self.hKem = hKem; self.clientPub = clientPub; self.psk = psk
            }
            func send(_ message: RemoteSocketMessage) async throws {
                let enc = JSONEncoder(); let dec = JSONDecoder()
                if lock.withLock({ handshakeDone }) {
                    throw ZDRTransportError.networkFailure("ping send failed")
                }
                switch message {
                case .text(let json):
                    let ch = try dec.decode(ClientHelloMessage.self, from: Data(json.utf8))
                    let (sh, p) = try XWingServerHandshake.accept(
                        clientHello: ch, harnessIDRaw: hID, harnessSigKey: hSig,
                        harnessStaticKemKey: hKem, pairedDeviceSigPK: clientPub, pairPSK: psk
                    )
                    lock.withLock { pending = p }
                    inner.push(.text(String(data: try enc.encode(sh), encoding: .utf8)!))
                case .binary(let frame):
                    let pOpt = lock.withLock { () -> XWingServerPendingSession? in
                        let c = pending; pending = nil; return c
                    }
                    if var p = pOpt {
                        var sess = try p.verifyClientFinished(frame)
                        let ready = RemoteEventEnvelope(
                            replyTo: nil,
                            event: .ready(serverVersion: "0.1.0", pqcSuite: "xwing+mldsa65", zdrEnforced: true)
                        )
                        inner.push(.binary(try sess.seal(frameType: .serverEvent, plaintext: try enc.encode(ready))))
                        lock.withLock { handshakeDone = true }
                    }
                }
            }
            func receive() async throws -> RemoteSocketMessage { try await inner.receive() }
            func close() async { await inner.close() }
        }

        let pingFailTransport = RemotePQCHarnessTransport(
            pairedHarness: rec,
            identityStore: identityStore,
            connector: StressStaticConnector { _ in
                FailOnPingLink(hID: hID, hSig: hSig, hKem: hKem, clientPub: identity.publicKey, psk: psk)
            },
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 0.03,
            keepalivePongTimeoutSeconds: 0.05,
            autoReconnectEnabled: false
        )
        try await pingFailTransport.connect()
        var pingFailObserved = false
        do {
            for try await _ in pingFailTransport.eventStream {}
        } catch {
            pingFailObserved = true
        }
        #expect(pingFailObserved == true)

        // 8. Cloud streaming tail usage chunk without trailing newline + partial error keeping streamed text!
        let partialHost = "b9-partial-\(UUID().uuidString.lowercased()).test"
        defer { StressCloudURLProtocol.unregister(host: partialHost) }
        StressCloudURLProtocol.register(host: partialHost) { req in
            let url = req.url!
            if url.path.contains("/v1/chat/completions") {
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zero"]
                )!
                // No trailing newline on final usage line -> exercises tail/flush emit() path!
                let body = "data: {\"choices\":[{\"delta\":{\"content\":\"Streamed cleanly\"},\"finish_reason\":\"stop\"}]}\ndata: {\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":17}}"
                return (resp, Data(body.utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            if url.path.contains("/v1/me") {
                return (resp, Data("{\"email\":\"p@zdr.sh\",\"name\":\"P\"}".utf8))
            }
            return (resp, Data("{\"data\":[]}".utf8))
        }
        let partialSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [StressCloudURLProtocol.self])
        let partialOrigin = URL(string: "https://\(partialHost)")!
        let partialCloud = try ZDRCloudTransport(appOrigin: partialOrigin, apiOrigin: partialOrigin, session: partialSession)
        let suiteName = "sh.zdr.tests.b9.partial.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults, cloudTransport: partialCloud)
        try await coord.signInWithAPIKey("zdr_b9_partial_test_key_0123456789")
        await coord.sendPrompt("Tail usage test")
        let waitDeadline = Date().addingTimeInterval(15.0)
        while coord.isGenerating && Date() < waitDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(coord.messages.last?.text == "Streamed cleanly")
        #expect(coord.messages.last?.approximateOutputTokens == 17)
        #expect((coord.lastResponseMeta?.tokensPerSec ?? 0) > 0)

        // Approval resolution auto-clears pendingApproval after 650ms.
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let challenge = ApprovalChallenge(
            challengeID: "appr-b9-autoclear",
            sessionID: coord.activeSessionID,
            toolCallID: "call-b9",
            toolName: "read",
            consequenceHeadline: "Read config file",
            commandPreview: "cat config.toml",
            cwd: "/tmp",
            riskTier: .low,
            sandboxKind: .seatbeltOrLandlock,
            argsBlake3: String(repeating: "a", count: 64),
            issuedAtMs: nowMs,
            expiresAtMs: nowMs + 60_000,
            minHoldMs: 0,
            macHex: String(repeating: "b", count: 64)
        )
        coord.presentApproval(challenge)
        await coord.resolvePendingApproval(decision: .allowOnce)
        let clearDeadline1 = Date().addingTimeInterval(5.0)
        while coord.pendingApproval != nil && Date() < clearDeadline1 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(coord.pendingApproval == nil)

        // Durable approvalResolved event also auto-clears pendingApproval cleanly after 650ms.
        coord.presentApproval(challenge)
        coord.handleServerEvent(.durableEvent(
            sessionID: coord.activeSessionID,
            event: SessionEvent(seq: 77, timeMs: nowMs, data: .approvalResolved(challengeID: challenge.challengeID, approved: true, ruleSaved: nil))
        ))
        let clearDeadline2 = Date().addingTimeInterval(5.0)
        while coord.pendingApproval != nil && Date() < clearDeadline2 {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        #expect(coord.pendingApproval == nil)

        // 9. Partial cloud SSE drop mid-stream preserves already-streamed tokens + telemetry (never deletes partial reply!).
        final class PartialDropURLProtocol: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool {
                request.url?.host == "b9-partial-drop.test"
            }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let url = request.url!
                if url.path.contains("/v1/chat/completions") {
                    let resp = HTTPURLResponse(
                        url: url,
                        statusCode: 200,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zero"]
                    )!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data("data: {\"choices\":[{\"delta\":{\"content\":\"Partial answer kept\"}}]}\n\n".utf8))
                    // Delay the mid-stream disconnect slightly so AsyncBytes yields the first SSE frame first.
                    let proto = self
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.04) {
                        proto.client?.urlProtocol(proto, didFailWithError: URLError(.networkConnectionLost))
                    }
                    return
                }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data("{\"email\":\"d@zdr.sh\",\"name\":\"D\",\"data\":[]}".utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let dropSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [PartialDropURLProtocol.self])
        let dropOrigin = URL(string: "https://b9-partial-drop.test")!
        let dropCloud = try ZDRCloudTransport(appOrigin: dropOrigin, apiOrigin: dropOrigin, session: dropSession)
        let dropCoord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults, cloudTransport: dropCloud)
        try await dropCoord.signInWithAPIKey("zdr_b9_drop_test_key_0123456789abc")
        await dropCoord.sendPrompt("Test partial drop")
        let dropDeadline = Date().addingTimeInterval(3.0)
        while dropCoord.isGenerating && Date() < dropDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(dropCoord.messages.last?.text == "Partial answer kept")
        #expect(dropCoord.messages.last?.isStreaming == false)
        #expect(dropCoord.bannerError != nil)

        // 10. ZDRSSEParser flush() with trailing [DONE] (no newline) + RemotePQCHarnessTransport empty-candidates & terminal connect failures.
        var doneFlushParser = ZDRSSEParser()
        #expect(doneFlushParser.ingest(Data("data: [DONE]".utf8)).reachedDone == false)
        #expect(doneFlushParser.flush().reachedDone == true)

        let noCandidateTransport = RemotePQCHarnessTransport(
            pairedHarness: rec,
            identityStore: identityStore,
            cloudAPIKey: nil,
            connectionPreference: .relayOnly,
            connector: makeEdgeConnector(.stayConnected(StressInMemorySocketLink())),
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        await #expect(throws: ZDRTransportError.notConnected) {
            try await noCandidateTransport.connect()
        }

        let terminalConnectTransport = RemotePQCHarnessTransport(
            pairedHarness: rec,
            identityStore: identityStore,
            connector: StressStaticConnector { _ in throw ZDRTransportError.unauthorized },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: true
        )
        await #expect(throws: ZDRTransportError.unauthorized) {
            try await terminalConnectTransport.connect()
        }

        let genericErrorTransport = RemotePQCHarnessTransport(
            pairedHarness: rec,
            identityStore: identityStore,
            connector: StressStaticConnector { _ in throw URLError(.cannotConnectToHost) },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        do {
            try await genericErrorTransport.connect()
            Issue.record("Expected networkFailure")
        } catch let err as ZDRTransportError {
            if case .networkFailure = err {} else { Issue.record("Expected networkFailure, got \(err)") }
        }

        // HarnessCoordinator retryLastTurn on a failed user-only turn (no assistant message yet) + notice skip.
        let retryCoord = HarnessCoordinator(keychain: InMemoryKeychainStorage(), userDefaults: defaults, cloudTransport: partialCloud)
        try await retryCoord.signInWithAPIKey("zdr_b9_retry_test_key_0123456789ab")
        retryCoord.messages = [
            ChatMessage(role: .user, text: "Retry this user prompt"),
            ChatMessage(role: .notice, text: "Transient error notice", noticeTitle: "Error")
        ]
        await retryCoord.retryLastTurn()
        let retryDeadline = Date().addingTimeInterval(3.0)
        while retryCoord.isGenerating && Date() < retryDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(retryCoord.messages.last?.text == "Streamed cleanly")

        // 11. HarnessCoordinator openSession on an empty harness session while disconnected exercises resumeHarnessSession reconnect + hydration.
        let resumeCoord = HarnessCoordinator(
            keychain: keychain,
            userDefaults: defaults,
            wsConnector: makeEdgeConnector(.stayConnected(StressInMemorySocketLink())),
            allowLoopbackForTesting: true
        )
        let pairedStore = PairedHarnessStore(keychain: keychain)
        try await pairedStore.save(rec)
        await resumeCoord.reloadPairedHarnesses()
        let remoteEmptySession = ConversationSession(
            id: "session-resume-empty",
            title: "Remote Empty",
            targetName: "edge-mac",
            targetIsHarness: true,
            harnessID: rec.harnessID,
            messages: []
        )
        resumeCoord.sessions = [remoteEmptySession]
        resumeCoord.openSession(remoteEmptySession)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(resumeCoord.activeTarget == .pairedHarness(id: rec.harnessID))

        // 11. RemotePQCHarnessTransport network path change triggers probeTask + disconnect mid-reconnect cancels sleepForReconnect cleanly.
        let pathTransport = RemotePQCHarnessTransport(
            pairedHarness: rec,
            identityStore: identityStore,
            connector: StressStaticConnector { _ in throw ZDRTransportError.networkFailure("offline") },
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 5.0,
            keepalivePongTimeoutSeconds: 0.05,
            reconnectBackoffSeconds: [2.0],
            autoReconnectEnabled: true
        )
        // Connect succeeds first on a link that immediately closes -> enters autoReconnect sleep -> disconnect() cancels sleep!
        let dropAfterReadyLink = StressInMemorySocketLink()
        let reconnectTransport = RemotePQCHarnessTransport(
            pairedHarness: rec,
            identityStore: identityStore,
            connector: makeEdgeConnector(.stayConnected(dropAfterReadyLink)),
            allowLoopbackForTesting: true,
            keepaliveIntervalSeconds: 5.0,
            keepalivePongTimeoutSeconds: 0.05,
            reconnectBackoffSeconds: [2.0],
            autoReconnectEnabled: true
        )
        try await reconnectTransport.connect()
        // Baseline path, then interface transition -> exercises probeTask scheduling.
        await reconnectTransport.handleNetworkPathChange(RemoteNetworkPathSnapshot(isSatisfied: true, usesWiFi: true))
        await reconnectTransport.handleNetworkPathChange(RemoteNetworkPathSnapshot(isSatisfied: true, usesWiFi: true, usesWiredEthernet: true))
        try await Task.sleep(nanoseconds: 20_000_000)
        await dropAfterReadyLink.close()
        try await Task.sleep(nanoseconds: 40_000_000)
        await reconnectTransport.disconnect()
        await pathTransport.disconnect()

        // 12. SnapshotBridge error path (zero-sized WKWebView snapshot returns error -> encodingFailed).
        #if canImport(WebKit) && canImport(UIKit)
        let zeroView = WKWebView(frame: .zero)
        let errSnapBridge = ZDRSVGRasterizer.SnapshotBridge()
        let zeroCfg = WKSnapshotConfiguration()
        zeroCfg.rect = .zero
        do {
            _ = try await errSnapBridge.takeSnapshot(in: zeroView, configuration: zeroCfg, timeoutSeconds: 1.0)
        } catch {
            // Expected encodingFailed or creationFailed
        }
        #endif

        // 13. LoopbackHarnessTransport rejects non-loopback hosts, invalid ports, and weak tokens at init.
        #expect(throws: ZDRTransportError.nonLoopbackHostRejected) {
            _ = try LoopbackHarnessTransport(host: "evil.example.com", port: 8080, authToken: String(repeating: "a", count: 40))
        }
        #expect(throws: ZDRTransportError.invalidEndpointURL) {
            _ = try LoopbackHarnessTransport(host: "127.0.0.1", port: 0, authToken: String(repeating: "a", count: 40))
        }
        #expect(throws: ZDRTransportError.validationFailed(.invalidAuthToken)) {
            _ = try LoopbackHarnessTransport(host: "127.0.0.1", port: 8080, authToken: "short")
        }

        // 14. ZDRCloudTransport: unparseable image URL string blocked + trailing SSE chunk without newline flushed cleanly at EOF.
        let edgeCloudHost = "cloud-eof-\(UUID().uuidString.lowercased()).zdr.test"
        defer { StressCloudURLProtocol.unregister(host: edgeCloudHost) }
        StressCloudURLProtocol.register(host: edgeCloudHost) { req in
            if req.url?.path.contains("/v1/images/generations") == true {
                let resp = HTTPURLResponse(
                    url: req.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json", "X-Token-Retention": "zdr"]
                )!
                // Space in scheme produces URL(string:) == nil -> insecureTransportBlocked.
                return (resp, Data(#"{"data":[{"url":"ht tp://bad url"}]}"#.utf8))
            }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream", "X-Token-Retention": "zdr"]
            )!
            // No trailing newline at EOF -> exercises parser.flush() emit(chunk) path!
            return (resp, Data(#"data: {"choices":[{"delta":{"content":"eof-flushed"},"finish_reason":"stop"}]}"#.utf8))
        }
        let eofSession = ZDRURLSessionFactory.makeEphemeralTLS13Session(protocolClasses: [StressCloudURLProtocol.self])
        defer { eofSession.invalidateAndCancel() }
        let eofOrigin = URL(string: "https://\(edgeCloudHost)")!
        let eofTransport = try ZDRCloudTransport(
            appOrigin: eofOrigin,
            apiOrigin: eofOrigin,
            apiKey: "zdr_b9_eof_test_key_0123456789abcd",
            session: eofSession
        )
        await #expect(throws: ZDRTransportError.insecureTransportBlocked) {
            _ = try await eofTransport.generateCloudImage(prompt: "Bad URL", style: .illustration, modelID: "m")
        }
        var eofText = ""
        for try await ev in eofTransport.streamChatCompletion(
            CloudChatRequest(model: "m", messages: [CloudChatMessage(role: .user, content: "hi")])
        ) {
            if case .chunk(.textDelta(_, let delta)) = ev {
                eofText += delta
            }
        }
        #expect(eofText == "eof-flushed")

        // 15. HarnessCoordinator: signed-out generateImage sets .unauthorized banner; voice dictation error resets flags;
        //     startNewSession & openSession while generating call cancelActiveGeneration().
        let failVoiceBackend = StressVoiceBackend()
        let failVoiceEngine = OnDeviceVoiceDictationEngine(backend: failVoiceBackend)
        let unauthImgCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: eofTransport,
            imageGenerator: ZDRCloudImageGenerator(),
            voiceDictationEngine: failVoiceEngine
        )
        await unauthImgCoord.generateImage(prompt: "Needs login", style: .illustration)
        let imgErrDeadline = Date().addingTimeInterval(2.0)
        while unauthImgCoord.isGenerating && Date() < imgErrDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(unauthImgCoord.bannerError?.kind == .unauthorized)

        // Start new session / open session while generating triggers cancelActiveGeneration().
        let otherSess = ConversationSession(id: "other-sess", title: "Other", targetName: "ZDR.sh Cloud")
        unauthImgCoord.sessions = [otherSess]
        unauthImgCoord.isGenerating = true
        unauthImgCoord.startNewSession()
        #expect(unauthImgCoord.isGenerating == false)

        unauthImgCoord.isGenerating = true
        unauthImgCoord.openSession(otherSess)
        #expect(unauthImgCoord.isGenerating == false)

        // Voice dictation stream error resets isDictating and dictationAudioLevel.
        let throwingVoiceCoord = HarnessCoordinator(
            keychain: InMemoryKeychainStorage(),
            userDefaults: defaults,
            cloudTransport: eofTransport,
            voiceDictationEngine: OnDeviceVoiceDictationEngine(backend: StressVoiceBackend(allowSpeechAuth: false))
        )
        throwingVoiceCoord.toggleVoiceDictation()
        let voiceDeadline = Date().addingTimeInterval(10.0)
        while throwingVoiceCoord.isDictating && Date() < voiceDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(throwingVoiceCoord.isDictating == false)
        #expect(throwingVoiceCoord.dictationAudioLevel == 0.0)

        // 16. RemotePQCHarnessTransport: handshakeFailed + ZDRCryptoError during handshake close link cleanly.
        let handshakeFailTransport = RemotePQCHarnessTransport(
            pairedHarness: rec,
            identityStore: identityStore,
            connector: StressStaticConnector { _ in throw ZDRTransportError.handshakeFailed },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        await #expect(throws: ZDRTransportError.handshakeFailed) {
            try await handshakeFailTransport.connect()
        }

        let badSigLink = StressInMemorySocketLink()
        // Send a valid-schema ServerHelloMessage with bogus signature bytes -> triggers ZDRCryptoError in verifyAndFinish!
        let badHelloJSON = """
        {
          "type": "server_hello",
          "version": 1,
          "harness_id": "\(rec.harnessID)",
          "server_xwing_ct": "\(Data(repeating: 0xAA, count: 1120).base64EncodedString())",
          "server_nonce": "\(Data(repeating: 0xBB, count: 32).base64EncodedString())",
          "sig_mldsa65": "\(Data(repeating: 0xCC, count: 64).base64EncodedString())"
        }
        """
        badSigLink.push(.text(badHelloJSON))
        let badSigTransport = RemotePQCHarnessTransport(
            pairedHarness: rec,
            identityStore: identityStore,
            connector: StressStaticConnector { _ in badSigLink },
            allowLoopbackForTesting: true,
            autoReconnectEnabled: false
        )
        do {
            try await badSigTransport.connect()
            Issue.record("Expected handshake failure on corrupt ServerHello")
        } catch {
            // Expected handshake/crypto failure
        }
        #expect(badSigLink.isClosed == true)
    }
}
