import CryptoKit
import Foundation
import Testing
@testable import ZDRCrypto

@Suite("ZDRCrypto Deterministic Swift-Rust Interop Vectors (§1.6)")
struct ZDRCryptoInteropVectorsTests {

    @Test("All 6 deterministic cross-platform vectors match security-protocol-spec.md §1.6")
    func deterministicInteropVectors() throws {
        // 1. XWingMLKEM768X25519 deterministic public key hash from seed [0x01...0x20]
        let xwSeed = Data((1...32).map { UInt8($0) })
        let xwKeypair = try XWingKeypair(seedRepresentation: xwSeed)
        #expect(xwKeypair.publicKeyRaw.count == ZDRRemoteConstants.xwingPublicKeyLength)
        let xwPkHashHex = ZDRHex.encode(ZDRRemoteKeySchedule.sha3_256(xwKeypair.publicKeyRaw))
        #expect(xwPkHashHex == "2dd1fa09b2b71a824b31f12af701afee6984f5970c42f62f56e02f442f3b1bda")

        // 2. ML-DSA-65 deterministic public key hash from seed [0x21...0x40]
        let dsaSeed = Data((33...64).map { UInt8($0) })
        let dsaPriv = try MLDSA65.PrivateKey(seedRepresentation: dsaSeed, publicKey: nil)
        let dsaPkRaw = dsaPriv.publicKey.rawRepresentation
        #expect(dsaPkRaw.count == ZDRRemoteConstants.mldsa65PublicKeyLength)
        let dsaPkHashHex = ZDRHex.encode(ZDRRemoteKeySchedule.sha3_256(dsaPkRaw))
        #expect(dsaPkHashHex == "f049705c490a4623c00fd636d679d8a88b079d7d14e3266a8c8f588fdcab4aec")

        // 3. Pairing fingerprint fp = SHA3-256(mldsa65_pk || xwing_pk)
        let fp = PairingCrypto.computeFingerprint(
            harnessSigPK: dsaPkRaw,
            harnessStaticKemPK: xwKeypair.publicKeyRaw
        )
        #expect(ZDRHex.encode(fp) == "9c9dbe0dcd4d9074b951a13f15add58dddc2966fa6b2788cca846973b11118d2")

        // 4. HKDF-SHA3-256 (ikm = 0xAA * 96, salt = 0xBB * 32, epoch = 0)
        let ikm = Data(repeating: 0xAA, count: 96)
        let salt = Data(repeating: 0xBB, count: 32)
        let prk = ZDRRemoteKeySchedule.extractPRK(salt: salt, ikm: ikm)
        let epoch0 = ZDRRemoteKeySchedule.deriveEpochKeys(prk: prk, epoch: 0, includeConfirmKey: true)
        #expect(ZDRHex.encode(epoch0.keyC2S) == "fab867ce054e11a1252fb361984a2cc2fec1f53e6fcf7cc5fe86be571c933a94")
        #expect(ZDRHex.encode(epoch0.ivC2S) == "d5f3b9be1f4adb6287401e18")

        // 5. Nonce, 17-byte AAD, and ChaCha20-Poly1305 ciphertext+tag at epoch=0, seq=42
        let nonce = try ZDRRemoteKeySchedule.deriveNonce(baseIV: epoch0.ivC2S, sequence: 42)
        let nonceHex = nonce.withUnsafeBytes { ZDRHex.encode(Data($0)) }
        #expect(nonceHex == "d5f3b9be1f4adb6287401e32")

        let header = ZDRFrameHeader(
            direction: .clientToHarness,
            frameType: .commandEnvelope,
            epoch: 0,
            sequence: 42
        )
        let aad = header.encode()
        #expect(ZDRHex.encode(aad) == "5a4401010200000000000000000000002a")

        let plaintext = Data("{\"request_id\":\"req-1\",\"command\":{\"kind\":\"ping\"}}".utf8)
        let sealed = try ChaChaPoly.seal(
            plaintext,
            using: SymmetricKey(data: epoch0.keyC2S),
            nonce: nonce,
            authenticating: aad
        )
        let ctPlusTagHex = ZDRHex.encode(sealed.ciphertext + sealed.tag)
        #expect(ctPlusTagHex == "9b604e2a71ece8e203c9c96d1adf6ce4c121e04de655fbfbd3fc95efb313d2640bc40c5e762baf3f7f73d33d8314c73958a9b9f3b3b1f4b7a8f7b3cd5c850f08")

        // Verify XWingSession (harness role) opens the exact wire frame cleanly!
        var harnessSession = XWingSession(role: .harness, epochKeys: epoch0)
        let wireFrame = aad + sealed.ciphertext + sealed.tag
        let opened = try harnessSession.open(wireFrame)
        #expect(opened.header == header)
        #expect(opened.plaintext == plaintext)

        // 6. SAS derivation test vector
        let sasCode = PairingCrypto.computeSASCode(
            fingerprint: fp,
            clientSigPKHash: Data(repeating: 0x11, count: 32),
            clientPairNonce: Data(repeating: 0x22, count: 32),
            serverPairNonce: Data(repeating: 0x33, count: 32),
            sharedSecret: Data(repeating: 0x44, count: 32)
        )
        #expect(sasCode == "284589")
        #expect(PairingCrypto.formatSASForDisplay(sasCode) == "284 589")
    }
}
