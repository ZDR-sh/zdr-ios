import Foundation
import ZDRProtocol

/// A model family section for the model picker. Families are derived from the
/// stable model-id prefix so server catalog changes stay grouped without a
/// hard-coded model list.
struct CloudModelFamilyGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let models: [ZdrModelInfo]
}

enum CloudModelFilter: String, CaseIterable, Identifiable {
    case all
    case reasoning
    case vision
    case tools

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All models"
        case .reasoning: return "Reasoning"
        case .vision: return "Vision"
        case .tools: return "Tools"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .reasoning: return "lightbulb"
        case .vision: return "eye"
        case .tools: return "wrench.and.screwdriver"
        }
    }

    func matches(_ model: ZdrModelInfo) -> Bool {
        switch self {
        case .all:
            return true
        case .reasoning:
            return model.reasoning || !model.supportedReasoningEfforts.isEmpty
        case .vision:
            return model.supportsVisionInput
        case .tools:
            return model.supportsTools
        }
    }
}

/// Pure presentation helpers shared by the model picker, Targets and onboarding.
/// Keeping family grouping, search and metadata here makes the selection
/// surfaces consistent and unit-testable without rendering SwiftUI.
enum CloudModelCatalogPresentation {
    static func familyID(for model: ZdrModelInfo) -> String {
        let id = model.id.lowercased()
        if id.hasPrefix("deepseek") { return "deepseek" }
        if id.hasPrefix("glm") { return "glm" }
        if id.hasPrefix("kimi") { return "kimi" }
        if id.hasPrefix("qwen") { return "qwen" }
        return "other"
    }

    static func familyTitle(for model: ZdrModelInfo) -> String {
        familyTitle(forFamilyID: familyID(for: model))
    }

    static func familyTitle(forFamilyID id: String) -> String {
        switch id {
        case "deepseek": return "DeepSeek"
        case "glm": return "GLM"
        case "kimi": return "Kimi"
        case "qwen": return "Qwen"
        default: return "Other models"
        }
    }

    static func groups(_ models: [ZdrModelInfo]) -> [CloudModelFamilyGroup] {
        var order: [String] = []
        var buckets: [String: [ZdrModelInfo]] = [:]
        for model in models {
            let id = familyID(for: model)
            if buckets[id] == nil {
                order.append(id)
                buckets[id] = []
            }
            buckets[id, default: []].append(model)
        }
        return order.map { id in
            CloudModelFamilyGroup(id: id, title: familyTitle(forFamilyID: id), models: buckets[id] ?? [])
        }
    }

    static func matches(_ model: ZdrModelInfo, query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let haystack = [
            model.id,
            model.displayName,
            model.routeDescription,
            familyTitle(for: model),
            metadataLine(for: model)
        ].joined(separator: " ").lowercased()
        return haystack.contains(trimmed.lowercased())
    }

    static func metadataLine(for model: ZdrModelInfo) -> String {
        [capabilityLine(for: model), priceLine(for: model)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    /// Capabilities and context only; used in compact destination summaries
    /// where a wrapped price line would crowd the target choice.
    static func capabilityLine(for model: ZdrModelInfo) -> String {
        var parts: [String] = []
        if model.contextWindow > 0 {
            parts.append("\(CloudModelPickerView.compactContextLabel(model.contextWindow)) context")
        }
        if model.reasoning || !model.supportedReasoningEfforts.isEmpty {
            parts.append("Reasoning")
        }
        if model.supportsVisionInput {
            parts.append("Vision")
        }
        if model.supportsTools {
            parts.append("Tools")
        }
        if model.supportsImageOutput {
            parts.append("Image output")
        }
        return parts.joined(separator: " · ")
    }

    static func priceLine(for model: ZdrModelInfo) -> String? {
        if model.inputEurPer1m > 0 || model.outputEurPer1m > 0 {
            return String(format: "€%.2f / €%.2f", model.inputEurPer1m, model.outputEurPer1m)
        }
        return nil
    }
}
