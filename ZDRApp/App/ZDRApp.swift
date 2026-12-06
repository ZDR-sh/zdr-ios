import SwiftUI
import ZDRCrypto
import ZDRDesignSystem
import ZDRProtocol

@main
struct ZDRApp: App {
    init() {
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0)
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                Color("zdrCanvas")
                    .ignoresSafeArea()
                HStack(spacing: 0) {
                    Text("zdr")
                        .foregroundStyle(Color("zdrInkPrimary"))
                    Text(".")
                        .foregroundStyle(Color("zdrBrandAccentText"))
                    Text("sh")
                        .foregroundStyle(Color("zdrInkSecondary"))
                }
                .font(.title2.weight(.semibold))
                .tracking(-0.6)
            }
        }
    }
}
