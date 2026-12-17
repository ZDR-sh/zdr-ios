import Foundation
#if canImport(AuthenticationServices)
import AuthenticationServices
#endif
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Passkey wire models (gateway/internal/identity passkey routes)

/// `POST /api/auth/passkeys/login/begin` and `POST /api/auth/stepup/passkey/begin`
/// answer `{challenge_id, publicKey}`. `publicKey` is the WebAuthn request
/// options JSON (`challenge`, `rpId`, `timeout`, `userVerification`, ...) and is
/// kept verbatim: the native assertion is built from these exact options and
/// the gateway verifies the assertion itself.
public struct AdminPasskeyRequestOptions: Codable, Sendable, Equatable {
    public let challenge: String
    public let rpID: String?
    public let timeout: Int?
    public let userVerification: String?

    public init(
        challenge: String = "",
        rpID: String? = nil,
        timeout: Int? = nil,
        userVerification: String? = nil
    ) {
        self.challenge = challenge
        self.rpID = rpID
        self.timeout = timeout
        self.userVerification = userVerification
    }

    private enum CodingKeys: String, CodingKey {
        case challenge, timeout, userVerification
        case rpID = "rpId"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        challenge = (try? c.decodeIfPresent(String.self, forKey: .challenge)) ?? ""
        rpID = try? c.decodeIfPresent(String.self, forKey: .rpID)
        timeout = try? c.decodeIfPresent(Int.self, forKey: .timeout)
        userVerification = try? c.decodeIfPresent(String.self, forKey: .userVerification)
    }
}

public struct AdminPasskeyBeginResponse: Codable, Sendable, Equatable {
    public let challengeID: String
    public let publicKey: AdminPasskeyRequestOptions

    public init(challengeID: String = "", publicKey: AdminPasskeyRequestOptions = AdminPasskeyRequestOptions()) {
        self.challengeID = challengeID
        self.publicKey = publicKey
    }

    private enum CodingKeys: String, CodingKey {
        case challengeID = "challenge_id"
        case publicKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        challengeID = (try? c.decodeIfPresent(String.self, forKey: .challengeID)) ?? ""
        publicKey = (try? c.decodeIfPresent(AdminPasskeyRequestOptions.self, forKey: .publicKey)) ?? AdminPasskeyRequestOptions()
    }
}

/// The WebAuthn assertion body posted to the finish routes. Binary members are
/// base64url without padding, the encoding go-webauthn parses on the gateway.
public struct AdminPasskeyCredential: Codable, Sendable, Equatable {
    public struct AssertionResponse: Codable, Sendable, Equatable {
        public let clientDataJSON: String
        public let authenticatorData: String
        public let signature: String
        public let userHandle: String?

        public init(
            clientDataJSON: String,
            authenticatorData: String,
            signature: String,
            userHandle: String? = nil
        ) {
            self.clientDataJSON = clientDataJSON
            self.authenticatorData = authenticatorData
            self.signature = signature
            self.userHandle = userHandle
        }
    }

    public let id: String
    public let rawID: String
    public let type: String
    public let response: AssertionResponse
    public let clientExtensionResults: [String: String]

    public init(
        id: String,
        rawID: String? = nil,
        type: String = "public-key",
        response: AssertionResponse,
        clientExtensionResults: [String: String] = [:]
    ) {
        self.id = id
        self.rawID = rawID ?? id
        self.type = type
        self.response = response
        self.clientExtensionResults = clientExtensionResults
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, response, clientExtensionResults
        case rawID = "rawId"
    }
}

public enum AdminBase64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ text: String) -> Data? {
        var padded = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = padded.count % 4
        if remainder > 0 {
            padded += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: padded)
    }
}

// MARK: - Injectable authorization seam

public enum AdminPasskeyAuthorizationError: Error, LocalizedError, Sendable, Equatable {
    case cancelled
    case unavailable
    case invalidChallenge
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cancelled:
            return "Passkey verification was canceled."
        case .unavailable:
            return "Passkeys are not available on this device right now."
        case .invalidChallenge:
            return "The passkey challenge could not be read."
        case .failed(let detail):
            return detail.isEmpty ? "Passkey verification failed." : detail
        }
    }
}

/// Presents the platform assertion ceremony for the server's request options
/// and returns the assertion to post to the matching finish route. It never
/// verifies the assertion itself: the gateway does, and a fake implementation
/// only lets tests drive the store state machine.
@MainActor
public protocol AdminPasskeyAuthorizing: Sendable {
    func authorize(passkeyBegin: AdminPasskeyBeginResponse) async throws -> AdminPasskeyCredential
}

#if canImport(AuthenticationServices) && canImport(UIKit)
/// `AuthenticationServices` backed assertion: a discoverable credential prompt
/// (`createCredentialAssertionRequest`) whose response is encoded exactly as the
/// gateway's go-webauthn parser expects. No assertion verification is faked;
/// the gateway consumes the signed response and decides.
@MainActor
public final class SystemAdminPasskeyAuthorizer: NSObject, AdminPasskeyAuthorizing,
    ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {

    private var continuation: CheckedContinuation<AdminPasskeyCredential, Error>?
    private var activeController: ASAuthorizationController?

    public override init() {
        super.init()
    }

    public func authorize(passkeyBegin: AdminPasskeyBeginResponse) async throws -> AdminPasskeyCredential {
        guard let challenge = AdminBase64URL.decode(passkeyBegin.publicKey.challenge), !challenge.isEmpty else {
            throw AdminPasskeyAuthorizationError.invalidChallenge
        }
        let rpID = passkeyBegin.publicKey.rpID.flatMap { $0.isEmpty ? nil : $0 } ?? "zdr.sh"
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rpID)
        let request = provider.createCredentialAssertionRequest(challenge: challenge)
        switch passkeyBegin.publicKey.userVerification?.lowercased() {
        case "required":
            request.userVerificationPreference = .required
        case "discouraged":
            request.userVerificationPreference = .discouraged
        default:
            request.userVerificationPreference = .preferred
        }

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AdminPasskeyCredential, Error>) in
            self.continuation = continuation
            self.activeController = controller
            controller.performRequests()
        }
    }

    public func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        guard let assertion = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion else {
            finish(.failure(AdminPasskeyAuthorizationError.failed("The device returned an unexpected credential.")))
            return
        }
        let credentialID = AdminBase64URL.encode(assertion.credentialID)
        guard !credentialID.isEmpty else {
            finish(.failure(AdminPasskeyAuthorizationError.failed("The passkey response had no credential.")))
            return
        }
        let userHandle = assertion.userID.isEmpty ? nil : AdminBase64URL.encode(assertion.userID)
        let credential = AdminPasskeyCredential(
            id: credentialID,
            rawID: credentialID,
            type: "public-key",
            response: AdminPasskeyCredential.AssertionResponse(
                clientDataJSON: AdminBase64URL.encode(assertion.rawClientDataJSON),
                authenticatorData: AdminBase64URL.encode(assertion.rawAuthenticatorData),
                signature: AdminBase64URL.encode(assertion.signature),
                userHandle: userHandle
            )
        )
        finish(.success(credential))
    }

    public func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        if let authError = error as? ASAuthorizationError {
            switch authError.code {
            case .canceled:
                finish(.failure(AdminPasskeyAuthorizationError.cancelled))
                return
            case .notHandled, .failed, .invalidResponse, .unknown:
                finish(.failure(AdminPasskeyAuthorizationError.failed(authError.localizedDescription)))
                return
            default:
                break
            }
        }
        finish(.failure(AdminPasskeyAuthorizationError.failed(error.localizedDescription)))
    }

    public func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
    }

    private func finish(_ result: Result<AdminPasskeyCredential, Error>) {
        let continuation = self.continuation
        self.continuation = nil
        self.activeController = nil
        switch result {
        case .success(let credential):
            continuation?.resume(returning: credential)
        case .failure(let error):
            continuation?.resume(throwing: error)
        }
    }
}
#endif
