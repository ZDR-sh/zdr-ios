import Testing
@testable import ZDRProtocol
import ZDRCrypto

@Test func protocolModuleCompiles() {
    #expect(ZDRProtocolModule.version == "0.1.0")
    #expect(ZDRCryptoModule.version == "0.1.0")
}
