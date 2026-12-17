import SwiftUI
import UIKit
import ZDRDesignSystem
import ZDRProtocol

/// Outbound admin webhook configuration and delivery log, rendered as sections
/// inside the admin console list. The endpoint and delivery log are readable by
/// any authorized admin; changing, rotating, testing or removing the endpoint
/// is owner-only on the gateway, so those controls are hidden for admins and
/// the store refuses them too.
struct AdminWebhookSections: View {
    @Bindable var store: AdminStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var url = ""
    @State private var selectedEvents: Set<String> = []
    @State private var enabled = true
    @State private var showRotateConfirm = false
    @State private var showDeleteConfirm = false
    @State private var copiedSecret = false

    private var rowBackground: Color {
        colorScheme == .dark ? ZDRColor.surfaceElevated : ZDRColor.surface
    }

    var body: some View {
        Group {
            configurationSection
            if let endpoint = store.webhookEndpoint {
                endpointSection(endpoint)
            }
            if store.webhookEndpoint != nil || store.isLoadingWebhook {
                deliveriesSection
            }
        }
        .listRowBackground(rowBackground)
        .task { await store.loadWebhook() }
        .onAppear { seed(from: store.webhookEndpoint) }
        .onChange(of: store.webhookEndpoint) { _, next in
            seed(from: next)
        }
        .confirmationDialog(
            "Rotate the webhook signing keys?",
            isPresented: $showRotateConfirm,
            titleVisibility: .visible
        ) {
            Button("Rotate keys") {
                Task { await store.rotateWebhook() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The previous verifying key stays valid until its expiry so receivers can roll over without missing a signature.")
        }
        .confirmationDialog(
            "Remove the outbound webhook?",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove webhook", role: .destructive) {
                Task { await store.deleteWebhook() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deliveries stop immediately and the configured URL and keys are forgotten.")
        }
    }

    // MARK: Configuration

    @ViewBuilder
    private var configurationSection: some View {
        Section {
            if store.isLoadingWebhook, store.webhookEndpoint == nil {
                HStack(spacing: ZDRSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Loading webhook")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            }

            Text("The gateway signs every delivery and posts it to one HTTPS endpoint. Choose the event kinds to deliver.")
                .font(.footnote)
                .foregroundStyle(ZDRColor.inkSecondary)

            TextField("https://example.com/webhooks/zdr", text: $url)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.callout.monospaced())
                .disabled(!store.isOwner || store.isUpdatingWebhook)
                .accessibilityIdentifier("admin.webhook.urlField")

            Toggle("Enabled", isOn: $enabled)
                .disabled(!store.isOwner || store.isUpdatingWebhook)
                .accessibilityIdentifier("admin.webhook.enabledToggle")

            if !store.isOwner {
                Text("Owner access is required to change webhook settings.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .accessibilityIdentifier("admin.webhook.ownerOnlyNote")
            }

            Button(action: performSave) {
                Text(store.isUpdatingWebhook ? "Saving" : "Save webhook")
            }
            .disabled(!store.isOwner || store.isUpdatingWebhook || url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedEvents.isEmpty)
            .accessibilityIdentifier("admin.webhook.saveButton")
        } header: {
            Text("Outbound webhook")
        } footer: {
            Text("The signing secret is shown once after a save or key rotation. Configure the receiver to verify deliveries before enabling it.")
        }

        Section("Event kinds") {
            ForEach(AdminWebhookEvent.allCases) { event in
                Button {
                    toggle(event)
                } label: {
                    HStack(spacing: ZDRSpacing.sm) {
                        Image(systemName: selectedEvents.contains(event.rawValue) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selectedEvents.contains(event.rawValue) ? ZDRColor.positive : ZDRColor.inkTertiary)
                        Text(event.displayLabel)
                            .font(.subheadline)
                            .foregroundStyle(ZDRColor.inkPrimary)
                        Spacer(minLength: ZDRSpacing.xs)
                        Text(event.rawValue)
                            .font(.caption2.monospaced())
                            .foregroundStyle(ZDRColor.inkTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!store.isOwner || store.isUpdatingWebhook)
                .accessibilityIdentifier("admin.webhook.event.\(event.rawValue)")
            }
        }
    }

    // MARK: Current endpoint & controls

    @ViewBuilder
    private func endpointSection(_ endpoint: AdminWebhookEndpoint) -> some View {
        Section {
            if store.isOwner {
                Button("Send test event") {
                    Task { await store.testWebhook() }
                }
                .disabled(store.isTestingWebhook || store.isUpdatingWebhook)
                .accessibilityIdentifier("admin.webhook.testButton")

                Button("Rotate keys") {
                    showRotateConfirm = true
                }
                .disabled(store.isUpdatingWebhook || store.isTestingWebhook)
                .accessibilityIdentifier("admin.webhook.rotateButton")

                Button("Remove webhook", role: .destructive) {
                    showDeleteConfirm = true
                }
                .disabled(store.isUpdatingWebhook || store.isTestingWebhook)
                .accessibilityIdentifier("admin.webhook.deleteButton")
            } else {
                Text("Owner access is required to test, rotate or remove the webhook.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
            }

            if let message = store.webhookStatusMessage, !message.isEmpty {
                Label(message, systemImage: "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.positive)
                    .accessibilityIdentifier("admin.webhook.statusMessage")
            }
            if let result = store.webhookTestResult {
                Label(
                    result.isDelivered ? "Test event delivered." : "Test event was not delivered.",
                    systemImage: result.isDelivered ? "checkmark.circle" : "exclamationmark.triangle"
                )
                .font(.footnote)
                .foregroundStyle(result.isDelivered ? ZDRColor.positive : ZDRColor.warning)
                if let detail = result.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            }
        } header: {
            Text("Current configuration")
        } footer: {
            Text("Testing is rate limited to one delivery per minute.")
        }

        Section {
            row("URL", endpoint.url)
            row("Key id", endpoint.keyID.isEmpty ? "None" : endpoint.keyID)
            row("Status", endpoint.enabled ? "Enabled" : "Disabled", tint: endpoint.enabled ? ZDRColor.positive : ZDRColor.inkSecondary)
            if endpoint.consecutiveFailures > 0 {
                row("Consecutive failures", "\(endpoint.consecutiveFailures)", tint: ZDRColor.warning)
            }
            if let lastSuccess = endpoint.lastSuccessAt.flatMap(relative) {
                row("Last success", lastSuccess)
            }
            if let lastFailure = endpoint.lastFailureAt.flatMap(relative) {
                row("Last failure", lastFailure, tint: ZDRColor.dangerText)
            }
            if let updated = endpoint.updatedAt.flatMap(relative) {
                row("Updated", updated)
            }
        } header: {
            Text("Endpoint")
        }

        if !endpoint.verifyingKey.isEmpty {
            Section {
                Text(endpoint.verifyingKey)
                    .font(.caption.monospaced())
                    .foregroundStyle(ZDRColor.inkSecondary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("admin.webhook.verifyingKey")
                if let previous = endpoint.previousKeyID, !previous.isEmpty {
                    Text("Previous key \(previous) still verifies deliveries until its expiry.")
                        .font(.caption)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
                if let expires = endpoint.previousExpiresAt.flatMap(relative) {
                    row("Previous key expires", expires)
                }
            } header: {
                Text("Verifying key")
            } footer: {
                Text("Share this public key with the receiver to verify delivery signatures. The HMAC secret is answered once and never listed.")
            }
        }

        if let secret = store.webhookHMACSecret, !secret.isEmpty {
            Section {
                Text(secret)
                    .font(.caption.monospaced())
                    .foregroundStyle(ZDRColor.inkPrimary)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("admin.webhook.secret")
                Button(copiedSecret ? "Copied" : "Copy secret") {
                    UIPasteboard.general.string = secret
                    copiedSecret = true
                }
                .accessibilityIdentifier("admin.webhook.copySecretButton")
            } header: {
                Text("Signing secret")
            } footer: {
                Text("Copy this secret now. It is shown once and cannot be retrieved again.")
            }
        }
    }

    // MARK: Delivery log

    @ViewBuilder
    private var deliveriesSection: some View {
        Section {
            if store.isLoadingWebhookDeliveries, store.webhookDeliveries.isEmpty {
                HStack(spacing: ZDRSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Loading deliveries")
                        .font(.footnote)
                        .foregroundStyle(ZDRColor.inkSecondary)
                }
            } else if store.webhookDeliveries.isEmpty {
                Text("No deliveries recorded yet.")
                    .font(.footnote)
                    .foregroundStyle(ZDRColor.inkSecondary)
            } else {
                ForEach(store.webhookDeliveries) { delivery in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(AdminWebhookEvent.label(for: delivery.eventKind))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(ZDRColor.inkPrimary)
                            Spacer()
                            Text(delivery.status.capitalized)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(statusColor(delivery.status))
                        }
                        Text("\(delivery.attempts) attempts\(delivery.eventID.map { " · event \($0)" } ?? "")")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(ZDRColor.inkSecondary)
                        if !delivery.lastError.isEmpty {
                            Text(delivery.lastError)
                                .font(.caption)
                                .foregroundStyle(ZDRColor.dangerText)
                                .lineLimit(3)
                        }
                        if let created = delivery.createdAt.flatMap(relative) {
                            Text(created)
                                .font(.caption2)
                                .foregroundStyle(ZDRColor.inkTertiary)
                        }
                    }
                }
            }
            Button("Refresh deliveries") {
                Task { await store.loadWebhookDeliveries() }
            }
            .disabled(store.isLoadingWebhookDeliveries)
            .accessibilityIdentifier("admin.webhook.refreshDeliveriesButton")
        } header: {
            Text("Recent deliveries")
        } footer: {
            Text("The newest 50 delivery attempts. Failed deliveries are retried by the gateway.")
        }
    }

    // MARK: Helpers

    private func toggle(_ event: AdminWebhookEvent) {
        if selectedEvents.contains(event.rawValue) {
            selectedEvents.remove(event.rawValue)
        } else {
            selectedEvents.insert(event.rawValue)
        }
    }

    private var orderedSelectedEvents: [String] {
        let known = AdminWebhookEvent.allCases.map(\.rawValue).filter { selectedEvents.contains($0) }
        let knownSet = Set(known)
        return known + selectedEvents.filter { !knownSet.contains($0) }.sorted()
    }

    private func performSave() {
        let events = orderedSelectedEvents
        Task { await store.saveWebhook(url: url, events: events, enabled: enabled) }
    }

    private func seed(from endpoint: AdminWebhookEndpoint?) {
        guard let endpoint else {
            url = ""
            selectedEvents = []
            enabled = true
            return
        }
        url = endpoint.url
        selectedEvents = Set(endpoint.events)
        enabled = endpoint.enabled
    }

    private func row(_ title: String, _ value: String, tint: Color = ZDRColor.inkSecondary) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(ZDRColor.inkPrimary)
            Spacer(minLength: ZDRSpacing.sm)
            Text(value)
                .font(.subheadline)
                .foregroundStyle(tint)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status.lowercased() {
        case "delivered": return ZDRColor.positive
        case "pending": return ZDRColor.warning
        case "failed", "gone": return ZDRColor.dangerText
        default: return ZDRColor.inkSecondary
        }
    }

    private func relative(_ raw: String) -> String? {
        guard let date = HostedAgentDateParsing.parse(raw) else { return nil }
        return date.formatted(.relative(presentation: .named))
    }
}
