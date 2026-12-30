import SwiftUI
import ZDRDesignSystem
import ZDRProtocol

/// One-off "Run in MicroVM" sheet for a paired computer. Uses a dedicated E2EE
/// connection through `HarnessCoordinator` so the active chat target is unchanged.
/// The host's API key never reaches this screen; every result is labeled "Via <computer>".
struct RunInMicroVmSheetView: View {
    let coordinator: HarnessCoordinator
    let harnessID: String
    let harnessName: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var boxes: [RemoteMicroVmBox] = []
    @State private var selectedBoxID: String = ""
    @State private var command: String = ""
    @State private var timeoutSeconds: UInt64 = 60
    @State private var isLoadingBoxes = false
    @State private var isRunning = false
    @State private var loadFailure: RemoteMicroVmError?
    @State private var runFailure: RemoteMicroVmError?
    @State private var result: RemoteMicroVmOutput?

    private let timeoutOptions: [UInt64] = [5, 15, 30, 60]
    private let maxCommandBytes = 8192

    private var groupedListBackground: Color {
        colorScheme == .dark ? ZDRColor.canvas : ZDRColor.rail
    }

    private var groupedRowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    private var trimmedCommand: String {
        command.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var commandByteCount: Int {
        command.utf8.count
    }

    private var commandTooLong: Bool {
        commandByteCount > maxCommandBytes
    }

    private var canRun: Bool {
        !isRunning
            && !trimmedCommand.isEmpty
            && !commandTooLong
            && !selectedBoxID.isEmpty
            && boxes.contains(where: { $0.id == selectedBoxID })
    }

    var body: some View {
        NavigationStack {
            List {
                provenanceSection

                if let loadFailure {
                    noticeSection(
                        title: "Could not list boxes",
                        message: loadFailure.errorDescription ?? "The computer did not return its boxes.",
                        hint: failureHint(loadFailure),
                        actionTitle: isLoadingBoxes ? nil : "Try again",
                        action: { Task { await loadBoxes() } }
                    )
                    .accessibilityIdentifier("microvm.loadError")
                }

                boxesSection

                if !boxes.isEmpty {
                    commandSection
                    timeoutSection
                    submitSection
                }

                if let runFailure, !isRunning {
                    noticeSection(
                        title: failureTitle(runFailure),
                        message: runFailure.errorDescription ?? "The computer could not run the command.",
                        hint: failureHint(runFailure),
                        actionTitle: retryTitle(for: runFailure),
                        action: { Task { await runCommand() } }
                    )
                    .accessibilityIdentifier("microvm.error")
                }

                if let result {
                    resultSection(result)
                } else if isRunning {
                    runningSection
                }
            }
            .listStyle(.insetGrouped)
            .listSectionSpacing(ZDRSpacing.sm)
            .scrollContentBackground(.hidden)
            .background(groupedListBackground)
            .zdrSoftScrollEdge()
            .navigationTitle("Run in MicroVM")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(isRunning)
                        .accessibilityIdentifier("microvm.closeButton")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await loadBoxes() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoadingBoxes || isRunning)
                    .accessibilityLabel(Text("Refresh boxes"))
                    .accessibilityIdentifier("microvm.refreshButton")
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isRunning)
        .task { await loadBoxes() }
        .accessibilityIdentifier("microvm.sheet")
    }

    // MARK: - Sections

    private var provenanceSection: some View {
        Section {
            HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                Image(systemName: "desktopcomputer")
                    .font(.body)
                    .foregroundStyle(ZDRColor.brandAccent)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Via \(harnessName)")
                        .font(.body.weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Text("Delegated through end-to-end encrypted remote control")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 2)
            .listRowBackground(groupedRowBackground)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("microvm.provenance")
        } footer: {
            sectionFooter(
                "Runs on the paired computer with its own ZDR account and host policy. No computer API key is stored or entered on this iPhone. Remote MicroVM execution is off by default until enabled in the computer's remote policy."
            )
        }
    }

    @ViewBuilder
    private var boxesSection: some View {
        Section {
            if isLoadingBoxes && boxes.isEmpty {
                HStack(spacing: ZDRSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Listing boxes on \(harnessName)…")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
                .listRowBackground(groupedRowBackground)
                .accessibilityIdentifier("microvm.loadingBoxes")
            } else if boxes.isEmpty {
                HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                    Image(systemName: "shippingbox")
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("No MicroVMs on this computer's account")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Text("Create one in a direct Cloud Sandbox, or use an account that already has boxes, then refresh.")
                            .font(.footnote)
                            .foregroundStyle(ZDRColor.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(groupedRowBackground)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("microvm.emptyBoxes")
            } else {
                ForEach(boxes) { box in
                    boxRow(box)
                }
            }
        } header: {
            sectionHeader("MicroVM box")
        } footer: {
            if !boxes.isEmpty {
                sectionFooter("Boxes are listed over the encrypted connection to \(harnessName).")
            }
        }
    }

    private func boxRow(_ box: RemoteMicroVmBox) -> some View {
        let isSelected = selectedBoxID == box.id
        let imageLabel = box.image?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let detailLine = [
            "State \(box.state)",
            "Size \(box.size)",
            "Image \(imageLabel.isEmpty ? "not reported" : imageLabel)",
        ].joined(separator: " · ")

        return Button {
            selectedBoxID = box.id
            result = nil
            runFailure = nil
        } label: {
            HStack(alignment: .top, spacing: ZDRSpacing.sm) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.body)
                    .foregroundStyle(isSelected ? ZDRColor.brandAccent : ZDRColor.inkTertiary)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(box.displayName)
                        .font(.body.weight(isSelected ? .medium : .regular))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(box.id)
                        .font(.caption.monospaced())
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(detailLine)
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isRunning)
        .listRowBackground(groupedRowBackground)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(box.displayName), id \(box.id), \(detailLine)"))
        .accessibilityValue(Text(isSelected ? "Selected" : "Not selected"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("microvm.box.\(box.id)")
    }

    private var commandSection: some View {
        Section {
            ZStack(alignment: .topLeading) {
                if command.isEmpty {
                    Text("e.g. uname -a")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .accessibilityHidden(true)
                }
                TextEditor(text: $command)
                    .font(.system(.body, design: .monospaced))
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 96)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .disabled(isRunning)
                    .accessibilityLabel(Text("Command"))
                    .accessibilityIdentifier("microvm.commandField")
            }
            .listRowBackground(groupedRowBackground)

            HStack(spacing: ZDRSpacing.xs) {
                Text("\(commandByteCount) / \(maxCommandBytes) bytes")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(commandTooLong ? ZDRColor.dangerText : ZDRColor.inkTertiary)
                Spacer()
                if commandTooLong {
                    Text("Too long")
                        .font(.caption)
                        .foregroundStyle(ZDRColor.dangerText)
                }
            }
            .listRowBackground(groupedRowBackground)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("Command size \(commandByteCount) of \(maxCommandBytes) bytes"))
        } header: {
            sectionHeader("Command")
        } footer: {
            sectionFooter("The command runs non-interactively in the selected box. The computer may enforce a smaller command size limit.")
        }
    }

    private var timeoutSection: some View {
        Section {
            Picker("Command timeout", selection: $timeoutSeconds) {
                ForEach(timeoutOptions, id: \.self) { seconds in
                    Text(seconds == 60 ? "\(seconds) seconds (default)" : "\(seconds) seconds")
                        .tag(seconds)
                }
            }
            .pickerStyle(.menu)
            .disabled(isRunning)
            .listRowBackground(groupedRowBackground)
            .accessibilityLabel(Text("Command timeout"))
            .accessibilityIdentifier("microvm.timeoutPicker")
        } footer: {
            sectionFooter("The computer's remote policy may enforce a lower maximum. Keep this screen open while the command runs.")
        }
    }

    private var submitSection: some View {
        Section {
            Button {
                Task { await runCommand() }
            } label: {
                HStack(spacing: ZDRSpacing.xs) {
                    Spacer(minLength: 0)
                    if isRunning {
                        ProgressView().controlSize(.small)
                        Text("Running on \(harnessName)…")
                    } else {
                        Image(systemName: "play.fill")
                        Text("Run command")
                    }
                    Spacer(minLength: 0)
                }
                .font(ZDRTypography.control)
                .frame(minHeight: ZDRSpacing.minTouchTarget)
            }
            .disabled(!canRun)
            .listRowBackground(groupedRowBackground)
            .accessibilityIdentifier("microvm.runButton")
            .accessibilityLabel(
                Text(isRunning ? "Running command on \(harnessName)" : "Run command in MicroVM on \(harnessName)")
            )
        } footer: {
            sectionFooter(
                "Runs on \(harnessName), not on this iPhone. The iPhone does not automatically retry commands."
            )
        }
    }

    private var runningSection: some View {
        Section {
            HStack(spacing: ZDRSpacing.sm) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Running on \(harnessName)…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ZDRColor.inkPrimary)
                    Text("Waiting for the final exit code and output. Keep this screen open.")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.vertical, 4)
            .listRowBackground(groupedRowBackground)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("microvm.running")
        }
    }

    private func resultSection(_ output: RemoteMicroVmOutput) -> some View {
        let succeeded = output.exitCode == 0
        return Section {
            HStack(spacing: ZDRSpacing.sm) {
                Label("Exit code", systemImage: succeeded ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(succeeded ? ZDRColor.positive : ZDRColor.warning)
                Spacer()
                Text("\(output.exitCode)")
                    .font(.body.monospacedDigit().weight(.semibold))
                    .foregroundStyle(succeeded ? ZDRColor.positive : ZDRColor.warning)
            }
            .listRowBackground(groupedRowBackground)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text("Exit code \(output.exitCode)"))
            .accessibilityIdentifier("microvm.exitCode")

            if output.wasTruncated {
                Label("Output truncated by the computer", systemImage: "scissors")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(ZDRColor.warning)
                    .listRowBackground(groupedRowBackground)
                    .accessibilityIdentifier("microvm.truncated")
            }

            outputWell(title: "stdout", text: output.stdout, identifier: "microvm.stdout")
                .listRowBackground(groupedRowBackground)
            outputWell(title: "stderr", text: output.stderr, identifier: "microvm.stderr")
                .listRowBackground(groupedRowBackground)
        } header: {
            HStack(alignment: .firstTextBaseline, spacing: ZDRSpacing.xs) {
                Text("Result")
                Spacer(minLength: ZDRSpacing.xs)
                Text(output.provenanceLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(ZDRColor.brandAccent)
                    .accessibilityIdentifier("microvm.resultProvenance")
            }
        } footer: {
            sectionFooter(
                "Output was redacted on the computer and checked again on this iPhone before display. Treat command output as untrusted text."
            )
        }
        .accessibilityIdentifier("microvm.result")
    }

    private func outputWell(title: String, text: String, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: ZDRSpacing.xxs) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(ZDRColor.inkSecondary)
                .accessibilityHidden(true)

            if text.isEmpty {
                Text("No output")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkTertiary)
            } else {
                ScrollView(.vertical) {
                    Text(text)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(ZDRColor.inkPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .scrollIndicators(.automatic)
            }
        }
        .padding(ZDRSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ZDRColor.codeWell,
            in: RoundedRectangle(cornerRadius: ZDRRadius.chip, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(title): \(text.isEmpty ? "No output" : text)"))
        .accessibilityIdentifier(identifier)
    }

    private func noticeSection(
        title: String,
        message: String,
        hint: String?,
        actionTitle: String?,
        action: @escaping () -> Void
    ) -> some View {
        Section {
            VStack(alignment: .leading, spacing: ZDRSpacing.xs) {
                Label(title, systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ZDRColor.warning)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let hint, !hint.isEmpty {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let actionTitle {
                    Button(actionTitle, action: action)
                        .font(.footnote.weight(.semibold))
                        .frame(minHeight: ZDRSpacing.minTouchTarget)
                        .accessibilityIdentifier("microvm.noticeAction")
                }
            }
            .padding(.vertical, 4)
            .listRowBackground(groupedRowBackground)
            .accessibilityElement(children: .contain)
        }
    }

    // MARK: - Actions

    @MainActor
    private func loadBoxes() async {
        guard !isLoadingBoxes else { return }
        isLoadingBoxes = true
        loadFailure = nil
        do {
            let listed = try await coordinator.listRemoteMicroVmBoxes(harnessID: harnessID)
            boxes = listed.filter { !$0.id.isEmpty }
            if !boxes.contains(where: { $0.id == selectedBoxID }) {
                selectedBoxID = (boxes.first(where: { $0.state.lowercased() == "running" }) ?? boxes.first)?.id ?? ""
                result = nil
                runFailure = nil
            }
        } catch {
            loadFailure = Self.mapError(error)
            if boxes.isEmpty {
                selectedBoxID = ""
            }
        }
        isLoadingBoxes = false
    }

    @MainActor
    private func runCommand() async {
        guard canRun else { return }
        isRunning = true
        runFailure = nil
        result = nil
        // Stable for this one submission; an explicit tap again is a new submission.
        let key = "ios:microvm:\(UUID().uuidString.lowercased())"
        do {
            result = try await coordinator.runRemoteMicroVmCommand(
                harnessID: harnessID,
                boxID: selectedBoxID,
                command: command,
                timeoutSeconds: timeoutSeconds,
                idempotencyKey: key
            )
        } catch {
            runFailure = Self.mapError(error)
        }
        isRunning = false
    }

    // MARK: - Presentation Helpers

    private static func mapError(_ error: Error) -> RemoteMicroVmError {
        if let remoteError = error as? RemoteMicroVmError {
            return remoteError
        }
        return .commandFailed(error.localizedDescription)
    }

    private func failureTitle(_ failure: RemoteMicroVmError) -> String {
        switch failure {
        case .disabledOnComputer:
            return "Disabled on computer"
        case .updateComputer, .timedOut:
            return "Update the computer"
        case .notPaired:
            return "Pair again"
        case .malformedReply:
            return "Unexpected response"
        case .commandFailed:
            return "Could not run command"
        }
    }

    private func failureHint(_ failure: RemoteMicroVmError) -> String? {
        switch failure {
        case .disabledOnComputer:
            return "On the computer, turn on remote MicroVM execution in its remote policy, then try again. No API key is needed on this iPhone."
        case .updateComputer, .timedOut:
            return "A current computer also needs remote MicroVM execution enabled in its remote policy."
        case .notPaired, .malformedReply, .commandFailed:
            return nil
        }
    }

    private func retryTitle(for failure: RemoteMicroVmError) -> String? {
        switch failure {
        case .disabledOnComputer, .updateComputer:
            // Retrying immediately cannot succeed until the computer changes.
            return nil
        case .notPaired, .timedOut, .malformedReply, .commandFailed:
            return "Try again"
        }
    }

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
            .fixedSize(horizontal: false, vertical: true)
    }
}
