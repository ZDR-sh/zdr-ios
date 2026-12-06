import Testing
@testable import ZDRApp
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

@Test func appLinksAllZDRKitModules() {
    #expect(ZDRCryptoModule.version == "0.1.0")
    #expect(ZDRProtocolModule.version == "0.1.0")
    #expect(ZDRDesignSystemModule.version == "0.1.0")
}
