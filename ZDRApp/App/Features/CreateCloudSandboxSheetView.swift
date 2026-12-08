import Observation
import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// Observable controller encapsulating catalog loading, compatibility reconciliation,
/// validation, and submission for `CreateCloudSandboxSheetView`.
@MainActor
@Observable
final class CreateCloudSandboxViewModel {
    let coordinator: HarnessCoordinator
    let initialFromSnapshot: CloudSandboxSnapshot?

    var nameInput: String = ""
    var startingPoint: CreateCloudSandboxSheetView.StartingPoint
    var selectedImageName: String
    var selectedSnapshotID: String
    var selectedSize: CloudSandboxSize = .s
    var autoSleep: CreateCloudSandboxSheetView.AutoSleepOption = .fiveMinutes
    var wakeOnStopped: Bool = false
    var isSubmitting: Bool = false
    var errorMessage: String?
    var selectionTick = 0

    init(
        coordinator: HarnessCoordinator,
        initialFromSnapshot: CloudSandboxSnapshot? = nil,
        initialErrorMessage: String? = nil
    ) {
        self.coordinator = coordinator
        self.initialFromSnapshot = initialFromSnapshot

        let defaultImage = coordinator.cloudSandboxImages.first(where: \.isDefault)?.name
            ?? coordinator.cloudSandboxImages.first?.name
            ?? "agent"
        let firstSnapshot = initialFromSnapshot
            ?? coordinator.cloudSandboxSnapshots.first
            ?? coordinator.cloudSandboxGallerySnapshots.first

        self.startingPoint = initialFromSnapshot != nil ? .snapshot : .image
        self.selectedImageName = defaultImage
        self.selectedSnapshotID = firstSnapshot?.id ?? ""
        self.errorMessage = initialErrorMessage
    }

    var availableImages: [CloudSandboxImage] {
        coordinator.cloudSandboxImages.isEmpty
            ? CreateCloudSandboxSheetView.fallbackImages
            : coordinator.cloudSandboxImages
    }

    var selectedImage: CloudSandboxImage {
        availableImages.first(where: { $0.name == selectedImageName })
            ?? availableImages.first(where: \.isDefault)
            ?? availableImages[0]
    }

    var allSnapshots: [CloudSandboxSnapshot] {
        var combined: [CloudSandboxSnapshot] = []
        var seen: Set<String> = []
        if let initialFromSnapshot, seen.insert(initialFromSnapshot.id).inserted {
            combined.append(initialFromSnapshot)
        }
        for snapshot in coordinator.cloudSandboxSnapshots where seen.insert(snapshot.id).inserted {
            combined.append(snapshot)
        }
        for snapshot in coordinator.cloudSandboxGallerySnapshots where seen.insert(snapshot.id).inserted {
            combined.append(snapshot)
        }
        return combined
    }

    var selectedSnapshot: CloudSandboxSnapshot? {
        allSnapshots.first(where: { $0.id == selectedSnapshotID }) ?? allSnapshots.first
    }

    var compatibleSizes: [CloudSandboxSize] {
        let supported = selectedImage.supportedSizes
        return supported.isEmpty ? CloudSandboxSize.allCases : supported
    }

    var isNameValid: Bool {
        CreateCloudSandboxSheetView.isNameInputValid(nameInput)
    }

    var canSubmit: Bool {
        guard !isSubmitting, isNameValid else { return false }
        switch startingPoint {
        case .image:
            return compatibleSizes.contains(selectedSize)
        case .snapshot:
            return selectedSnapshot != nil
        }
    }

    func selectImage(_ imageName: String) {
        selectionTick += 1
        selectedImageName = imageName
        reconcileSizeForSelectedImage()
    }

    func selectSnapshot(_ snapshotID: String) {
        selectionTick += 1
        selectedSnapshotID = snapshotID
    }

    func selectSize(_ size: CloudSandboxSize) {
        selectionTick += 1
        selectedSize = size
    }

    func dismissError() {
        errorMessage = nil
    }

    func loadCatalogIfNeeded() async {
        guard !coordinator.isRunningQAScene else { return }
        if coordinator.cloudSandboxImages.isEmpty {
            await coordinator.loadCloudSandboxImages()
        }
        if coordinator.cloudSandboxSnapshots.isEmpty && coordinator.cloudSandboxGallerySnapshots.isEmpty {
            await coordinator.loadCloudSandboxSnapshots()
        }
        if !availableImages.contains(where: { $0.name == selectedImageName }) {
            selectedImageName = availableImages.first(where: \.isDefault)?.name ?? availableImages[0].name
        }
        if selectedSnapshotID.isEmpty, let first = allSnapshots.first {
            selectedSnapshotID = first.id
        }
        reconcileSizeForSelectedImage()
    }

    func reconcileSizeForSelectedImage() {
        let supported = compatibleSizes
        if !supported.contains(selectedSize) {
            selectedSize = supported.contains(.s) ? .s : (supported.first ?? .s)
        }
    }

    @discardableResult
    func submitCreate() async -> CloudSandboxSummary? {
        guard canSubmit else { return nil }
        let request = CreateCloudSandboxSheetView.buildCreateRequest(
            name: nameInput,
            startingPoint: startingPoint,
            imageName: selectedImage.name,
            snapshotName: selectedSnapshot?.name,
            size: selectedSize,
            autoSleep: autoSleep,
            wakeOnStopped: wakeOnStopped
        )
        isSubmitting = true
        errorMessage = nil
        selectionTick += 1
        defer { isSubmitting = false }
        do {
            return try await coordinator.createCloudSandbox(request, selectAsActiveTarget: true)
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }
}

/// Native `.insetGrouped` sheet for creating a new Cloud Sandbox from a curated image
/// profile or an existing snapshot. Strictly Layer-1 opaque (zero Liquid Glass on content,
/// zero billing/purchase copy per App Store Guideline 3.1.1).
struct CreateCloudSandboxSheetView: View {
    let onCreated: ((CloudSandboxSummary) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.zdrHapticsEnabled) private var hapticsEnabled

    @ScaledMetric(relativeTo: .body) private var iconColumnWidth: CGFloat = 24
    @State private var model: CreateCloudSandboxViewModel

    enum StartingPoint: String, CaseIterable, Identifiable, Equatable {
        case image
        case snapshot

        var id: String { rawValue }

        var title: String {
            switch self {
            case .image: "Image"
            case .snapshot: "Snapshot"
            }
        }
    }

    enum AutoSleepOption: Int, CaseIterable, Identifiable, Equatable {
        case fiveMinutes = 300
        case fifteenMinutes = 900
        case oneHour = 3600
        case never = 0

        var id: Int { rawValue }

        var displayName: String {
            switch self {
            case .fiveMinutes: "5 min"
            case .fifteenMinutes: "15 min"
            case .oneHour: "1 hour"
            case .never: "Never"
            }
        }
    }

    init(
        coordinator: HarnessCoordinator,
        initialFromSnapshot: CloudSandboxSnapshot? = nil,
        initialErrorMessage: String? = nil,
        onCreated: ((CloudSandboxSummary) -> Void)? = nil
    ) {
        self.onCreated = onCreated
        _model = State(
            initialValue: CreateCloudSandboxViewModel(
                coordinator: coordinator,
                initialFromSnapshot: initialFromSnapshot,
                initialErrorMessage: initialErrorMessage
            )
        )
    }

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage = model.errorMessage, !errorMessage.isEmpty {
                    Section {
                        ZDRSectionNotice(
                            systemImage: "exclamationmark.triangle",
                            message: errorMessage,
                            tone: .danger,
                            actionTitle: "Dismiss",
                            onAction: { model.dismissError() }
                        )
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("sandbox.create.errorBanner")
                    }
                }

                basicsSection
                startingPointSection

                if model.startingPoint == .image {
                    sizeSection
                }

                powerSection
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(ZDRSpacing.sm)
            .scrollContentBackground(.hidden)
            .background(groupedListBackground)
            .zdrSoftScrollEdge()
            .navigationTitle("New sandbox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(model.isSubmitting)
                        .accessibilityIdentifier("sandbox.create.cancelButton")
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            if let created = await model.submitCreate() {
                                onCreated?(created)
                                dismiss()
                            }
                        }
                    } label: {
                        if model.isSubmitting {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Create").fontWeight(.semibold)
                        }
                    }
                    .disabled(!model.canSubmit)
                    .accessibilityIdentifier("sandbox.create.submitButton")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(model.isSubmitting)
        .task { await model.loadCatalogIfNeeded() }
        .onChange(of: model.selectedImageName) { _, _ in
            model.reconcileSizeForSelectedImage()
        }
        .sensoryFeedback(trigger: model.selectionTick) {
            hapticsEnabled ? .selection : nil
        }
    }

    // MARK: - Section 1: Basics

    private var basicsSection: some View {
        let trimmed = Self.trimmedName(model.nameInput)
        let showInvalid = !trimmed.isEmpty && !model.isNameValid

        return Section {
            HStack(spacing: ZDRSpacing.xs) {
                TextField("Name (optional)", text: $model.nameInput)
                    .font(.body.monospaced())
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .submitLabel(.done)
                    .accessibilityIdentifier("sandbox.create.nameField")

                if !trimmed.isEmpty {
                    Image(systemName: model.isNameValid ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(model.isNameValid ? ZDRColor.positive : ZDRColor.dangerText)
                        .accessibilityLabel(Text(model.isNameValid ? "Valid name" : "Invalid name"))
                }
            }
            .listRowBackground(groupedRowBackground)
        } header: {
            sectionHeader("Basics")
        } footer: {
            Text(
                showInvalid
                    ? "Use 1 to 24 lowercase letters, numbers, or hyphens, starting with a letter or number."
                    : "Lowercase letters, numbers, and hyphens (up to 24 characters). Leave blank to auto-name."
            )
            .font(.footnote)
            .foregroundStyle(showInvalid ? ZDRColor.dangerText : ZDRColor.inkTertiary)
        }
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Section 2: Starting Point

    private var startingPointSection: some View {
        let snapshots = model.allSnapshots

        return Section {
            if !snapshots.isEmpty {
                Picker("Starting point", selection: $model.startingPoint) {
                    ForEach(StartingPoint.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
                .listRowBackground(groupedRowBackground)
                .accessibilityIdentifier("sandbox.create.startingPointPicker")
            }

            if model.startingPoint == .snapshot && !snapshots.isEmpty {
                ForEach(snapshots) { snapshot in
                    snapshotRow(snapshot)
                }
            } else {
                ForEach(model.availableImages) { image in
                    imageRow(image)
                }
            }
        } header: {
            sectionHeader("Starting point")
        } footer: {
            if model.startingPoint == .snapshot && !snapshots.isEmpty {
                sectionFooter("Sandboxes created from a snapshot keep the snapshot's configured size.")
            }
        }
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    private func imageRow(_ image: CloudSandboxImage) -> some View {
        let isSelected = model.selectedImage.name == image.name
        let isInstant = image.isWarm(for: model.selectedSize)

        return Button {
            model.selectImage(image.name)
        } label: {
            HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                rowIcon(Self.iconName(for: image), color: isSelected ? ZDRColor.positive : ZDRColor.inkSecondary)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .center, spacing: 6) {
                        Text(image.displayName)
                            .font(.body.weight(isSelected ? .medium : .regular))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)

                        if isInstant {
                            badgeLabel("Instant", foreground: ZDRColor.positive, background: ZDRColor.positiveTint)
                        }

                        if image.desktop {
                            badgeLabel("Desktop", foreground: ZDRColor.inkSecondary, background: neutralBadgeBackground)
                        }
                    }

                    if let description = image.description, !description.isEmpty {
                        Text(description)
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ZDRColor.positive)
                        .accessibilityLabel(Text("Selected"))
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .listRowBackground(groupedRowBackground)
        .accessibilityIdentifier("sandbox.create.image.\(image.name)")
    }

    private func snapshotRow(_ snapshot: CloudSandboxSnapshot) -> some View {
        let isSelected = model.selectedSnapshot?.id == snapshot.id
        let subtitle = Self.snapshotSubtitle(for: snapshot)

        return Button {
            model.selectSnapshot(snapshot.id)
        } label: {
            HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                rowIcon(
                    snapshot.gallery ? "sparkles.rectangle.stack" : "square.stack",
                    color: isSelected ? ZDRColor.positive : ZDRColor.inkSecondary
                )

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(snapshot.displayName)
                            .font(.body.weight(isSelected ? .medium : .regular))
                            .foregroundStyle(ZDRColor.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if snapshot.gallery {
                            badgeLabel("Gallery", foreground: ZDRColor.inkSecondary, background: neutralBadgeBackground)
                        }
                    }

                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ZDRColor.positive)
                        .accessibilityLabel(Text("Selected"))
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .listRowBackground(groupedRowBackground)
        .accessibilityIdentifier("sandbox.create.snapshot.\(snapshot.id)")
    }

    // MARK: - Section 3: Size

    private var sizeSection: some View {
        Section {
            ForEach(model.compatibleSizes) { size in
                let isSelected = model.selectedSize == size
                Button {
                    model.selectSize(size)
                } label: {
                    HStack(alignment: .center, spacing: ZDRSpacing.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(size.displayName)
                                .font(.body.weight(isSelected ? .medium : .regular))
                                .foregroundStyle(ZDRColor.inkPrimary)
                            Text(Self.sizeSpecDescription(for: size))
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(ZDRColor.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ZDRColor.positive)
                                .accessibilityLabel(Text("Selected"))
                        }
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .listRowBackground(groupedRowBackground)
                .accessibilityIdentifier("sandbox.create.size.\(size.rawValue)")
            }
        } header: {
            sectionHeader("Size")
        } footer: {
            sectionFooter(
                model.selectedImage.desktop
                    ? "Desktop profiles require Small or larger. You can upgrade to a larger size later."
                    : "You can upgrade to a larger size later."
            )
        }
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Section 4: Power

    private var powerSection: some View {
        Section {
            Picker("Auto-sleep", selection: $model.autoSleep) {
                ForEach(AutoSleepOption.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .tint(ZDRColor.inkSecondary)
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("sandbox.create.autoSleepPicker")

            Toggle("Wake when stopped", isOn: $model.wakeOnStopped)
                .tint(ZDRColor.positive)
                .listRowBackground(groupedRowBackground)
                .accessibilityIdentifier("sandbox.create.wakeOnStoppedToggle")
        } header: {
            sectionHeader("Power")
        } footer: {
            sectionFooter("Idle sandboxes suspend automatically to preserve state. Turn on wake when stopped to start automatically on new prompts.")
        }
        .listRowSeparatorTint(ZDRColor.hairline)
    }

    // MARK: - Pure Helpers

    nonisolated static let fallbackImages: [CloudSandboxImage] = [
        CloudSandboxImage(
            name: "agent",
            displayName: "Agent",
            description: "Coding workspace with Git, compilers, and shell tools.",
            desktop: false,
            isDefault: true,
            sizes: ["micro", "s", "m", "l"],
            tags: ["default"],
            warmSizes: ["s", "m"]
        ),
        CloudSandboxImage(
            name: "base",
            displayName: "Base",
            description: "Minimal Linux environment for lightweight tasks.",
            desktop: false,
            isDefault: false,
            sizes: ["micro", "s", "m", "l"],
            warmSizes: ["micro", "s"]
        ),
        CloudSandboxImage(
            name: "python",
            displayName: "Python",
            description: "Python 3.13 with uv, pytest, and data libraries.",
            desktop: false,
            isDefault: false,
            sizes: ["micro", "s", "m", "l"],
            warmSizes: ["s"]
        ),
        CloudSandboxImage(
            name: "node",
            displayName: "Node.js",
            description: "Node.js LTS, TypeScript, and modern web tooling.",
            desktop: false,
            isDefault: false,
            sizes: ["micro", "s", "m", "l"],
            warmSizes: ["s"]
        ),
        CloudSandboxImage(
            name: "browser",
            displayName: "Browser",
            description: "Headless browser automation and testing tools.",
            desktop: false,
            isDefault: false,
            sizes: ["micro", "s", "m", "l"],
            warmSizes: ["s"]
        ),
        CloudSandboxImage(
            name: "dev",
            displayName: "Developer",
            description: "Full multi-language toolchain for builds and tests.",
            desktop: false,
            isDefault: false,
            sizes: ["micro", "s", "m", "l"],
            warmSizes: ["m"]
        ),
        CloudSandboxImage(
            name: "desktop",
            displayName: "Desktop",
            description: "Graphical Linux desktop with live screen preview.",
            desktop: true,
            isDefault: false,
            sizes: ["s", "m", "l"],
            warmSizes: ["m"]
        )
    ]

    nonisolated static func trimmedName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func isNameInputValid(_ raw: String) -> Bool {
        let trimmed = trimmedName(raw)
        return trimmed.isEmpty || CloudSandboxValidator.isValidCreateOrRenameName(trimmed)
    }

    nonisolated static func sizeSpecDescription(for size: CloudSandboxSize) -> String {
        let base = "\(size.vcpus) vCPU · \(size.memGiB) GB RAM · \(size.diskGiB) GB disk"
        return size == .defaultSize ? "\(base) · Default" : base
    }

    nonisolated static func iconName(for image: CloudSandboxImage) -> String {
        if image.desktop { return "macwindow" }
        switch image.name.lowercased() {
        case "agent": return "cpu"
        case "python": return "chevron.left.forwardslash.chevron.right"
        case "node": return "shippingbox"
        case "browser": return "globe"
        case "dev": return "hammer"
        default: return "cube"
        }
    }

    nonisolated static func snapshotSubtitle(for snapshot: CloudSandboxSnapshot, now: Date = Date()) -> String {
        var parts: [String] = []
        if let parsed = snapshot.parsedSize {
            parts.append("\(parsed.displayName) (\(parsed.specLabel))")
        } else if let rawSize = snapshot.size, !rawSize.isEmpty {
            parts.append(rawSize.uppercased())
        }
        if let rel = relativeTimestamp(snapshot.createdAt, now: now) {
            parts.append(rel)
        }
        return parts.joined(separator: " · ")
    }

    nonisolated static func relativeTimestamp(_ raw: String, now: Date = Date()) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        guard let date = fractional.date(from: trimmed) ?? standard.date(from: trimmed) else {
            return nil
        }
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 { return "Just now" }
        let minutes = Int(elapsed / 60)
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = Int(elapsed / 3600)
        if hours < 24 { return "\(hours)h ago" }
        let days = Int(elapsed / 86_400)
        return "\(days)d ago"
    }

    nonisolated static func buildCreateRequest(
        name: String,
        startingPoint: StartingPoint,
        imageName: String,
        snapshotName: String?,
        size: CloudSandboxSize,
        autoSleep: AutoSleepOption,
        wakeOnStopped: Bool
    ) -> CloudSandboxCreateRequest {
        let cleanName = trimmedName(name)
        let keepAwake = (autoSleep == .never)
        let idleTimeout: Int? = keepAwake ? nil : autoSleep.rawValue

        if startingPoint == .snapshot, let snapshotName, !snapshotName.isEmpty {
            return CloudSandboxCreateRequest(
                name: cleanName.isEmpty ? nil : cleanName,
                size: nil,
                fromSnapshot: snapshotName,
                image: nil,
                keepAwake: keepAwake,
                idleTimeoutSeconds: idleTimeout,
                wakeOnStopped: wakeOnStopped
            )
        }
        return CloudSandboxCreateRequest(
            name: cleanName.isEmpty ? nil : cleanName,
            size: size,
            fromSnapshot: nil,
            image: imageName,
            keepAwake: keepAwake,
            idleTimeoutSeconds: idleTimeout,
            wakeOnStopped: wakeOnStopped
        )
    }

    // MARK: - Section Chrome Helpers

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(ZDRColor.inkSecondary)
            .textCase(nil)
    }

    private func sectionFooter(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(ZDRColor.inkTertiary)
    }

    private func rowIcon(_ systemName: String, color: Color = ZDRColor.inkSecondary) -> some View {
        Image(systemName: systemName)
            .font(.body)
            .foregroundStyle(color)
            .frame(width: iconColumnWidth, alignment: .center)
            .accessibilityHidden(true)
    }

    private var neutralBadgeBackground: Color {
        colorScheme == .dark ? ZDRColor.surface : ZDRColor.rail
    }

    private func badgeLabel(_ text: String, foreground: Color, background: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(background, in: Capsule())
            .zdrHairlineBorder(in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
    }
}
