import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// The agent's settings: model, reasoning effort, external effects,
/// instructions, box size, keep awake and vault. Reads
/// GET /api/agents/{id}/settings when it appears and writes only the fields
/// that changed with PATCH /api/agents/{id}/settings. The platform's whole
/// answer is applied after a save, so the screen shows what actually landed.
struct HostedAgentSettingsView: View {
    @Bindable var store: HostedAgentStore

    @Environment(\.colorScheme) private var colorScheme

    @State private var model = ""
    @State private var reasoningEffort = ""
    @State private var externalEffects = HostedAgentExternalEffects.allow
    @State private var instructions = ""
    @State private var boxSize = HostedAgentSettings.defaultBoxSize
    @State private var keepAwake = true
    @State private var vaultID = ""

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        List {
            if let settings = store.settings {
                runtimeSection(settings)
                modelSection(settings)
                reasoningSection(settings)
                externalEffectsSection(settings)
                instructionsSection(settings)
                boxSection(settings)
                vaultSection(settings)
                if let error = store.settingsError, !error.isEmpty {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.dangerText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .listRowBackground(groupedRowBackground)
                }
                saveSection
            } else if let error = store.settingsError, !error.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: ZDRSpacing.sm) {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.dangerText)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try again", action: handleReload)
                            .buttonStyle(Layer1SecondaryCapsuleButtonStyle())
                            .accessibilityIdentifier("agent.settings.retryButton")
                    }
                    .padding(.vertical, ZDRSpacing.xxs)
                } header: {
                    sectionHeader("Settings")
                }
                .listRowBackground(groupedRowBackground)
            } else {
                Section {
                    HStack(spacing: ZDRSpacing.xs) {
                        ProgressView().controlSize(.small)
                        Text("Loading agent settings")
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkSecondary)
                    }
                }
                .listRowBackground(groupedRowBackground)
            }
        }
        .navigationTitle("Agent settings")
        .navigationBarTitleDisplayMode(.inline)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(groupedListBackground)
        .zdrSoftScrollEdge()
        .task {
            if store.settings == nil {
                await store.loadSettings()
            }
            hydrate(from: store.settings)
        }
        .refreshable {
            await store.loadSettings(force: true)
            hydrate(from: store.settings)
        }
        .onChange(of: store.settings) { _, newValue in
            hydrate(from: newValue)
        }
    }

    // MARK: Sections

    private func runtimeSection(_ settings: HostedAgentSettings) -> some View {
        Section {
            HStack(alignment: .firstTextBaseline) {
                Text("Runtime")
                    .font(.body)
                    .foregroundStyle(ZDRColor.inkPrimary)
                Spacer(minLength: ZDRSpacing.sm)
                Text(runtimeName(settings))
                    .font(.subheadline)
                    .foregroundStyle(ZDRColor.inkSecondary)
            }
            .accessibilityIdentifier("agent.settings.runtime")
        } header: {
            sectionHeader("Runtime")
        } footer: {
            if settings.runtime.changeable {
                EmptyView()
            } else {
                Text(
                    settings.runtime.reason.isEmpty
                        ? "The runtime is fixed for this agent."
                        : settings.runtime.reason
                )
            }
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func modelSection(_ settings: HostedAgentSettings) -> some View {
        Section {
            if settings.model.options.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text("Model")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Spacer(minLength: ZDRSpacing.sm)
                    Text(model.isEmpty ? "Default" : model)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            } else {
                Picker("Model", selection: $model) {
                    ForEach(modelOptions(settings)) { option in
                        Text(option.name.isEmpty ? option.id : option.name).tag(option.id)
                    }
                }
                .accessibilityIdentifier("agent.settings.modelPicker")
            }
            if !settings.model.inEffect.isEmpty, settings.model.inEffect != model {
                HStack(alignment: .firstTextBaseline) {
                    Text("Answering with")
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                    Spacer(minLength: ZDRSpacing.sm)
                    Text(settings.model.inEffect)
                        .font(.subheadline)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            }
        } header: {
            sectionHeader("Model")
        } footer: {
            footerText(
                [
                    "The model your agent answers with.",
                    settings.model.defaultValue.isEmpty ? nil : "Deployment default: \(settings.model.defaultValue).",
                    appliesText(settings.model.appliesAt),
                ]
            )
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func reasoningSection(_ settings: HostedAgentSettings) -> some View {
        Section {
            Picker("Reasoning effort", selection: $reasoningEffort) {
                ForEach(HostedAgentSettings.reasoningEffortOptions, id: \.self) { value in
                    Text(reasoningLabel(value)).tag(value)
                }
            }
            .accessibilityIdentifier("agent.settings.reasoningPicker")
        } header: {
            sectionHeader("Reasoning effort")
        } footer: {
            footerText(
                [
                    "How much thinking the model may do before it answers.",
                    appliesText(settings.applies),
                ]
            )
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func externalEffectsSection(_ settings: HostedAgentSettings) -> some View {
        Section {
            Picker("External effects", selection: $externalEffects) {
                ForEach(externalEffectOptions(settings), id: \.self) { value in
                    Text(externalEffectsLabel(value)).tag(value)
                }
            }
            .accessibilityIdentifier("agent.settings.externalEffectsPicker")
        } header: {
            sectionHeader("External effects")
        } footer: {
            footerText(
                [
                    store.approvalsAdvertised
                        ? "Ask waits for your approval before a tool acts outside the machine. Allow runs without asking; deny refuses the action."
                        : "Allow runs tools without asking; deny refuses external effects. This runtime does not pause for approvals.",
                    appliesText(settings.externalEffects.appliesAt),
                ]
            )
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func instructionsSection(_ settings: HostedAgentSettings) -> some View {
        Section {
            TextField("Optional instructions for your agent", text: $instructions, axis: .vertical)
                .lineLimit(4...12)
                .font(.body)
                .accessibilityIdentifier("agent.settings.instructionsField")
            HStack {
                Spacer()
                Text("\(instructions.count) / 8000")
                    .font(.caption)
                    .foregroundStyle(
                        instructions.count > 8000 ? ZDRColor.dangerText : ZDRColor.inkTertiary
                    )
                    .monospacedDigit()
            }
        } header: {
            sectionHeader("Instructions")
        } footer: {
            footerText(
                [
                    "Optional instructions your agent keeps in mind. Up to 8,000 characters.",
                    appliesText(settings.applies),
                ]
            )
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func boxSection(_ settings: HostedAgentSettings) -> some View {
        Section {
            Picker("Box size", selection: $boxSize) {
                ForEach(HostedAgentSettings.boxSizeOptions, id: \.self) { value in
                    Text(boxSizeLabel(value)).tag(value)
                }
            }
            .accessibilityIdentifier("agent.settings.boxSizePicker")

            Toggle(isOn: $keepAwake) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep awake")
                        .font(.body)
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Text("Agent boxes stay always on so proactive work never sleeps.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(ZDRColor.positive)
            .disabled(true)
            .accessibilityIdentifier("agent.settings.keepAwakeToggle")
        } header: {
            sectionHeader("Machine")
        } footer: {
            footerText(
                [
                    "Micro is the default; larger boxes give your agent more CPU and memory.",
                    appliesText(settings.applies),
                ]
            )
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func vaultSection(_ settings: HostedAgentSettings) -> some View {
        Section {
            TextField("Vault ID", text: $vaultID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.body, design: .monospaced))
                .accessibilityIdentifier("agent.settings.vaultField")
            if !vaultID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("Remove vault link", role: .destructive) {
                    vaultID = ""
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ZDRColor.dangerText)
                .accessibilityIdentifier("agent.settings.clearVaultButton")
            }
        } header: {
            sectionHeader("Vault")
        } footer: {
            footerText(
                [
                    "The ZDR Vault this agent works in, by its ID. Leave empty for no vault.",
                    appliesText(settings.applies),
                ]
            )
        }
        .listRowBackground(groupedRowBackground)
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private var saveSection: some View {
        Section {
            Button(action: handleSave) {
                HStack(spacing: ZDRSpacing.xs) {
                    if store.isSavingSettings {
                        ProgressView().controlSize(.small)
                    }
                    Text(store.isSavingSettings ? "Saving" : "Save changes")
                        .font(ZDRTypography.control)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(Layer1PrimaryCapsuleButtonStyle())
            .disabled(pendingPatch == nil || store.isSavingSettings || instructions.count > 8000)
            .accessibilityIdentifier("agent.settings.saveButton")
        } footer: {
            if instructions.count > 8000 {
                Text("Instructions are limited to 8,000 characters.")
                    .foregroundStyle(ZDRColor.dangerText)
            } else {
                Text(
                    pendingPatch == nil
                        ? "Changes save to your agent and apply as described above."
                        : "Only the fields you changed are sent."
                )
            }
        }
        .listRowBackground(groupedRowBackground)
    }

    // MARK: Actions

    internal func handleReload() {
        Task {
            await store.loadSettings(force: true)
            hydrate(from: store.settings)
        }
    }

    internal func handleSave() {
        guard let patch = pendingPatch else { return }
        Task {
            let saved = await store.updateSettings(patch)
            if saved {
                hydrate(from: store.settings)
            }
        }
    }

    // MARK: Draft state

    private func hydrate(from settings: HostedAgentSettings?) {
        guard let settings else { return }
        model = settings.model.effectiveValue
        reasoningEffort = settings.reasoningEffort
        var effects = settings.externalEffects.effectiveValue
        if !store.approvalsAdvertised, effects == HostedAgentExternalEffects.ask {
            // A runtime that cannot pause has no use for "ask"; the platform's
            // default for it is allow.
            effects = HostedAgentExternalEffects.allow
        }
        externalEffects = effects
        instructions = settings.instructions
        boxSize = settings.boxSize.isEmpty ? HostedAgentSettings.defaultBoxSize : settings.boxSize
        keepAwake = settings.keepAwake
        vaultID = settings.vaultID ?? ""
    }

    /// The PATCH for exactly the fields the person changed, or nil when the
    /// draft matches the platform's answer.
    private var pendingPatch: HostedAgentSettingsPatch? {
        guard let settings = store.settings else { return nil }
        var patch = HostedAgentSettingsPatch()

        if model != settings.model.effectiveValue {
            patch.model = model
        }
        if reasoningEffort != settings.reasoningEffort {
            patch.reasoningEffort = reasoningEffort
        }
        if externalEffects != settings.externalEffects.effectiveValue {
            patch.externalEffects = externalEffects
        }
        if instructions != settings.instructions {
            patch.instructions = instructions
        }
        let currentBox = settings.boxSize.isEmpty ? HostedAgentSettings.defaultBoxSize : settings.boxSize
        if boxSize != currentBox {
            patch.boxSize = boxSize
        }
        if keepAwake != settings.keepAwake {
            patch.keepAwake = keepAwake
        }
        let currentVault = (settings.vaultID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let draftVault = vaultID.trimmingCharacters(in: .whitespacesAndNewlines)
        if draftVault != currentVault {
            if draftVault.isEmpty {
                patch.clearVaultID = true
            } else {
                patch.vaultID = draftVault
            }
        }
        return patch.isEmpty ? nil : patch
    }

    // MARK: Wording

    private func runtimeName(_ settings: HostedAgentSettings) -> String {
        if !settings.runtime.name.isEmpty { return settings.runtime.name }
        if !settings.runtime.kind.isEmpty { return settings.runtime.kind }
        return "Agent"
    }

    private func modelOptions(_ settings: HostedAgentSettings) -> [HostedAgentModelOption] {
        var options = settings.model.options
        if !model.isEmpty, !options.contains(where: { $0.id == model }) {
            options.insert(HostedAgentModelOption(id: model, name: model), at: 0)
        }
        return options
    }

    private func externalEffectOptions(_ settings: HostedAgentSettings) -> [String] {
        var options = settings.externalEffects.options
        if !store.approvalsAdvertised {
            options.removeAll { $0 == HostedAgentExternalEffects.ask }
        }
        if options.isEmpty {
            options = [HostedAgentExternalEffects.allow, HostedAgentExternalEffects.deny]
        }
        if !options.contains(externalEffects) {
            options.append(externalEffects)
        }
        return options
    }

    private func reasoningLabel(_ value: String) -> String {
        switch value {
        case "": return "Model default"
        case "xhigh": return "Extra high"
        default: return value.capitalized
        }
    }

    private func externalEffectsLabel(_ value: String) -> String {
        switch value {
        case HostedAgentExternalEffects.ask: return "Ask first"
        case HostedAgentExternalEffects.allow: return "Allow"
        case HostedAgentExternalEffects.deny: return "Deny"
        default: return value.capitalized
        }
    }

    private func boxSizeLabel(_ value: String) -> String {
        switch value {
        case "micro": return "Micro"
        case "s": return "Small"
        case "m": return "Medium"
        case "l": return "Large"
        default: return value.capitalized
        }
    }

    private func appliesText(_ value: String) -> String? {
        switch value {
        case "immediate": return "Applies immediately."
        case "next_turn": return "Applies from the next turn."
        case "next_rebuild": return "Applies at the next rebuild."
        case "": return nil
        default: return value
        }
    }

    private func footerText(_ parts: [String?]) -> some View {
        let lines = parts.compactMap { $0 }.filter { !$0.isEmpty }
        return Text(lines.joined(separator: " "))
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(ZDRColor.inkSecondary)
            .textCase(nil)
    }
}
