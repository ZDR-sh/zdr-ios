import EventKit
import Foundation
import ZDRDesignSystem
import ZDRProtocol

/// Abstraction for executing user-confirmed on-device actions (Reminders, Calendar).
protocol ZDRDeviceActionPerforming: Sendable {
    func execute(_ proposal: ZDRDeviceActionProposal) async -> ZDRDeviceActionCardState
}

struct ZDRReminderSaveRequest: Equatable, Sendable {
    let title: String
    let notes: String?
    let dueDate: Date?
}

struct ZDRCalendarEventSaveRequest: Equatable, Sendable {
    let title: String
    let notes: String?
    let startDate: Date
    let endDate: Date
}

enum ZDRDeviceEventStoreFailure: Error, Equatable, Sendable {
    case missingDefaultCalendar
    case saveFailed
}

protocol ZDREventKitActionStore: Sendable {
    func requestFullAccessToReminders() async throws -> Bool
    func reminderAuthorizationStatus() -> EKAuthorizationStatus
    func saveReminder(_ request: ZDRReminderSaveRequest) throws

    func requestWriteOnlyAccessToEvents() async throws -> Bool
    func eventAuthorizationStatus() -> EKAuthorizationStatus
    func saveCalendarEvent(_ request: ZDRCalendarEventSaveRequest) throws
}

private final class SystemEventKitActionStore: ZDREventKitActionStore, @unchecked Sendable {
    private let eventStore: EKEventStore

    init(eventStore: EKEventStore) {
        self.eventStore = eventStore
    }

    func requestFullAccessToReminders() async throws -> Bool {
        try await eventStore.requestFullAccessToReminders()
    }

    func reminderAuthorizationStatus() -> EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .reminder)
    }

    func saveReminder(_ request: ZDRReminderSaveRequest) throws {
        guard let calendar = eventStore.defaultCalendarForNewReminders() else {
            throw ZDRDeviceEventStoreFailure.missingDefaultCalendar
        }
        let reminder = EKReminder(eventStore: eventStore)
        reminder.title = request.title
        reminder.notes = request.notes
        reminder.calendar = calendar

        if let dueDate = request.dueDate {
            var components = Calendar.current.dateComponents(
                [.era, .year, .month, .day, .hour, .minute, .second],
                from: dueDate
            )
            components.calendar = Calendar.current
            components.timeZone = TimeZone.current
            reminder.dueDateComponents = components
            reminder.addAlarm(EKAlarm(absoluteDate: dueDate))
        }
        try eventStore.save(reminder, commit: true)
    }

    func requestWriteOnlyAccessToEvents() async throws -> Bool {
        // Write-only access: ZDR.sh never reads existing calendar events.
        try await eventStore.requestWriteOnlyAccessToEvents()
    }

    func eventAuthorizationStatus() -> EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .event)
    }

    func saveCalendarEvent(_ request: ZDRCalendarEventSaveRequest) throws {
        guard let calendar = eventStore.defaultCalendarForNewEvents else {
            throw ZDRDeviceEventStoreFailure.missingDefaultCalendar
        }
        let event = EKEvent(eventStore: eventStore)
        event.title = request.title
        event.notes = request.notes
        event.startDate = request.startDate
        event.endDate = request.endDate
        event.calendar = calendar
        try eventStore.save(event, span: .thisEvent, commit: true)
    }
}

/// On-device EventKit action executor supporting full Reminders creation and
/// privacy-minimized write-only Calendar event creation.
final class EventKitDeviceActionExecutor: ZDRDeviceActionPerforming, @unchecked Sendable {
    static let shared = EventKitDeviceActionExecutor()

    private let store: any ZDREventKitActionStore

    init(eventStore: EKEventStore = EKEventStore()) {
        self.store = SystemEventKitActionStore(eventStore: eventStore)
    }

    init(store: any ZDREventKitActionStore) {
        self.store = store
    }

    func execute(_ proposal: ZDRDeviceActionProposal) async -> ZDRDeviceActionCardState {
        switch proposal.kind {
        case .reminder:
            return await createReminder(from: proposal)
        case .event:
            return await createCalendarEvent(from: proposal)
        case .attachFile:
            // Handled directly in the UI by opening the Files importer.
            return .idle
        }
    }

    private func createReminder(from proposal: ZDRDeviceActionProposal) async -> ZDRDeviceActionCardState {
        let granted: Bool
        do {
            granted = try await store.requestFullAccessToReminders()
        } catch {
            let status = store.reminderAuthorizationStatus()
            if status == .denied || status == .restricted {
                return .failed("Allow Reminders access in Settings.", canOpenSettings: true)
            }
            return .failed("Could not request Reminders access.", canOpenSettings: true)
        }

        guard granted else {
            return .failed("Allow Reminders access in Settings.", canOpenSettings: true)
        }

        let request = ZDRReminderSaveRequest(
            title: proposal.title,
            notes: proposal.notes,
            dueDate: proposal.resolvedDueDate
        )
        do {
            try store.saveReminder(request)
            return .completed("Added to Reminders")
        } catch ZDRDeviceEventStoreFailure.missingDefaultCalendar {
            return .failed("No default Reminders list is available.", canOpenSettings: false)
        } catch {
            return .failed("Could not save reminder.", canOpenSettings: false)
        }
    }

    private func createCalendarEvent(from proposal: ZDRDeviceActionProposal) async -> ZDRDeviceActionCardState {
        let granted: Bool
        do {
            granted = try await store.requestWriteOnlyAccessToEvents()
        } catch {
            let status = store.eventAuthorizationStatus()
            if status == .denied || status == .restricted {
                return .failed("Allow Calendar access in Settings.", canOpenSettings: true)
            }
            return .failed("Could not request Calendar access.", canOpenSettings: true)
        }

        guard granted else {
            return .failed("Allow Calendar access in Settings.", canOpenSettings: true)
        }

        let startDate = proposal.resolvedDueDate ?? Date().addingTimeInterval(3600)
        let endDate: Date
        if let proposedEnd = proposal.resolvedEndDate, proposedEnd > startDate {
            endDate = proposedEnd
        } else {
            endDate = startDate.addingTimeInterval(3600)
        }

        let request = ZDRCalendarEventSaveRequest(
            title: proposal.title,
            notes: proposal.notes,
            startDate: startDate,
            endDate: endDate
        )
        do {
            try store.saveCalendarEvent(request)
            return .completed("Added to Calendar")
        } catch ZDRDeviceEventStoreFailure.missingDefaultCalendar {
            return .failed("No default calendar is available.", canOpenSettings: false)
        } catch {
            return .failed("Could not save calendar event.", canOpenSettings: false)
        }
    }
}

// MARK: - Device Action Card Display Helpers

enum ZDRDeviceActionPresentation: Sendable {
    static func systemImage(for kind: ZDRDeviceActionKind) -> String {
        switch kind {
        case .reminder:
            return "checklist"
        case .event:
            return "calendar.badge.plus"
        case .attachFile:
            return "paperclip"
        }
    }

    static func actionTitle(for kind: ZDRDeviceActionKind) -> String {
        switch kind {
        case .reminder:
            return "Add to Reminders"
        case .event:
            return "Add to Calendar"
        case .attachFile:
            return "Attach file"
        }
    }

    static func subtitle(for proposal: ZDRDeviceActionProposal) -> String? {
        switch proposal.kind {
        case .reminder:
            if let dueDate = proposal.resolvedDueDate {
                return dueDate.formatted(date: .abbreviated, time: .shortened)
            }
            return "Reminder"

        case .event:
            if let startDate = proposal.resolvedDueDate {
                if let endDate = proposal.resolvedEndDate, endDate > startDate {
                    if Calendar.current.isDate(startDate, inSameDayAs: endDate) {
                        return "\(startDate.formatted(date: .abbreviated, time: .shortened)) to \(endDate.formatted(date: .omitted, time: .shortened))"
                    }
                    return "\(startDate.formatted(date: .abbreviated, time: .shortened)) to \(endDate.formatted(date: .abbreviated, time: .shortened))"
                }
                return startDate.formatted(date: .abbreviated, time: .shortened)
            }
            return "Calendar event"

        case .attachFile:
            guard !proposal.suggestedFileTypes.isEmpty else { return nil }
            let formatted = proposal.suggestedFileTypes.map { $0.uppercased() }.joined(separator: ", ")
            return "Suggested: \(formatted)"
        }
    }
}
