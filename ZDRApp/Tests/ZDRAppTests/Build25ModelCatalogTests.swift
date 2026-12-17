import Foundation
import Testing
import ZDRProtocol
@testable import ZDRApp

@Suite("Build 25: model catalog presentation")
struct Build25ModelCatalogTests {
    @Test("Models are grouped by family in server order")
    func groupsByFamily() {
        let groups = CloudModelCatalogPresentation.groups(ZDRModelCatalog.builtinModels)
        #expect(groups.map(\.title) == ["DeepSeek", "GLM", "Kimi", "Qwen"])
        #expect(groups.first(where: { $0.id == "deepseek" })?.models.count == 3)
        #expect(groups.first(where: { $0.id == "glm" })?.models.count == 4)
        #expect(groups.first(where: { $0.id == "kimi" })?.models.count == 1)
        #expect(groups.first(where: { $0.id == "qwen" })?.models.count == 1)
        #expect(groups.flatMap(\.models).count == ZDRModelCatalog.builtinModels.count)
    }

    @Test("Capability filters and search narrow the catalog without losing a model")
    func filtersAndSearch() {
        let models = ZDRModelCatalog.builtinModels
        let reasoning = models.filter(CloudModelFilter.reasoning.matches)
        let vision = models.filter(CloudModelFilter.vision.matches)
        let tools = models.filter(CloudModelFilter.tools.matches)
        #expect(reasoning.count == 7)
        #expect(vision.count == 3)
        #expect(tools.count == models.count)
        #expect(models.filter { CloudModelCatalogPresentation.matches($0, query: "kimi") }.map(\.id) == ["kimi-k3.1-pro-abliterated"])
        #expect(models.filter { CloudModelCatalogPresentation.matches($0, query: "vision") }.count == 3)
        #expect(models.filter { CloudModelCatalogPresentation.matches($0, query: "  ") }.count == models.count)
    }

    @Test("Row metadata is concise and includes context, capabilities and price")
    func metadataLine() throws {
        let model = try #require(ZDRModelCatalog.builtinModel(for: "deepseek-v4.1-flash"))
        let line = CloudModelCatalogPresentation.metadataLine(for: model)
        #expect(line == "1M context · Reasoning · Vision · Tools · €0.18 / €0.52")
        #expect(line.components(separatedBy: " · ").count == 5)
        #expect(CloudModelCatalogPresentation.capabilityLine(for: model) == "1M context · Reasoning · Vision · Tools")
        #expect(CloudModelCatalogPresentation.priceLine(for: model) == "€0.18 / €0.52")

        let flash = try #require(ZDRModelCatalog.builtinModel(for: "glm-5.3-flash"))
        let flashLine = CloudModelCatalogPresentation.metadataLine(for: flash)
        #expect(!flashLine.contains("Reasoning"))
        #expect(flashLine.contains("Vision"))
    }

    @Test("Unknown model prefixes stay visible under Other models")
    func unknownFamilyFallback() {
        let custom = ZdrModelInfo(
            id: "custom-model",
            displayName: "Custom Model",
            seriesColorHex: "#123456",
            contextWindow: 0,
            maxOutputTokens: 0,
            inputEurPer1m: 0,
            outputEurPer1m: 0,
            routeDescription: "A custom route"
        )
        let groups = CloudModelCatalogPresentation.groups([custom])
        #expect(groups.map(\.title) == ["Other models"])
        #expect(groups.first?.models.first?.id == "custom-model")
        #expect(CloudModelCatalogPresentation.metadataLine(for: custom) == "")
    }
}
