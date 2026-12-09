//
//  EventKitToolAdapters.swift
//  Mallow
//
//  Created by Codex on 2026.06.22.
//

import Foundation
#if canImport(EventKit)
import EventKit
#endif

protocol CalendarToolServing: Sendable {
    func listEvents(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func createEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func deleteEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func showEvents(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
}

protocol RemindersToolServing: Sendable {
    func listReminders(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func createReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func deleteReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func showReminders(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
}

enum EventKitReminderDateComponentsFactory {
    static func make(
        date: Date,
        isDateOnly: Bool,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let fields: Set<Calendar.Component> = isDateOnly
            ? [.year, .month, .day]
            : [.year, .month, .day, .hour, .minute, .second]
        var components = calendar.dateComponents(fields, from: date)
        components.calendar = calendar
        components.timeZone = timeZone
        return components
    }
}

#if canImport(EventKit)
struct EventKitCalendarTool: CalendarToolServing {
    func listEvents(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        try await queryEvents(arguments: arguments, includePresentation: false)
    }

    func showEvents(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        try await queryEvents(arguments: arguments, includePresentation: true)
    }

    func createEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let store = EKEventStore()
        try await EventKitHelper.requestAccess(for: .event, store: store)

        let title = try arguments.requiredString("title")
        let start = try arguments.requiredTemporalDate("start")
        let end = try arguments.requiredTemporalDate("end")
        guard end > start else {
            throw ChatToolError.invalidArguments(NSLocalizedString("TOOLS_CALENDAR_EVENT_INVALID_RANGE", value: "Event end must be after start.", comment: "Tool-use error"))
        }

        let event = EKEvent(eventStore: store)
        event.title = title
        event.startDate = start
        event.endDate = end
        event.isAllDay = try arguments.bool("is_all_day")
        event.location = arguments.string("location")
        event.notes = arguments.string("notes")
        event.calendar = try EventKitHelper.resolveCalendar(named: arguments.string("calendar_name"), entityType: .event, in: store)
        try Task.checkCancellation()
        try store.save(event, span: .thisEvent, commit: true)

        let startISO = EventKitHelper.localISO(event.startDate)
        let endISO = EventKitHelper.localISO(event.endDate)
        var payload: [String: JSONValue] = [
            "event_id": .string(event.eventIdentifier ?? ""),
            "title": .string(event.title ?? ""),
            "calendar": .string(event.calendar?.title ?? ""),
            "start": .string(startISO),
            "start_utc": .string(EventKitHelper.utcISO(event.startDate)),
            "end": .string(endISO),
            "end_utc": .string(EventKitHelper.utcISO(event.endDate)),
            "is_all_day": .bool(event.isAllDay)
        ]
        payload.merge(ChatToolTimeFormatter.timeZonePayloadFields(for: event.startDate)) { current, _ in current }

        return ChatToolExecutionPayload(
            payload: payload,
            summary: NSLocalizedString("TOOLS_CALENDAR_EVENT_CREATED", value: "Calendar event was created.", comment: "Tool summary"),
            presentation: ChatToolPresentation(
                title: NSLocalizedString("TOOLS_CALENDAR_CREATED_ACTIVITY", value: "Created Calendar Event", comment: "Tool presentation title"),
                subtitle: event.calendar?.title,
                items: [
                    ChatToolPresentationItem(
                        id: event.eventIdentifier ?? UUID().uuidString,
                        title: event.title ?? "",
                        subtitle: "\(startISO) - \(endISO)",
                        detail: event.location,
                        metadata: [
                            "calendar": event.calendar?.title ?? "",
                            "all_day": event.isAllDay ? "true" : "false",
                            "notes": event.notes ?? ""
                        ]
                    )
                ],
                kind: .calendar
            )
        )
    }

    func deleteEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let store = EKEventStore()
        try await EventKitHelper.requestAccess(for: .event, store: store)

        let eventID = try arguments.requiredString("event_id")
        guard let event = store.event(withIdentifier: eventID) else {
            throw ChatToolError.invalidArguments(
                NSLocalizedString("TOOLS_CALENDAR_EVENT_NOT_FOUND", value: "No calendar event matches the supplied event_id.", comment: "Tool-use error")
            )
        }
        let deleteFutureEvents = try arguments.bool("delete_future_events")
        let payload: [String: JSONValue] = [
            "event_id": .string(event.eventIdentifier ?? eventID),
            "title": .string(event.title ?? ""),
            "calendar": .string(event.calendar?.title ?? ""),
            "start": .string(EventKitHelper.localISO(event.startDate)),
            "end": .string(EventKitHelper.localISO(event.endDate)),
            "deleted_future_events": .bool(deleteFutureEvents)
        ]
        try Task.checkCancellation()
        try store.remove(event, span: deleteFutureEvents ? .futureEvents : .thisEvent, commit: true)
        return ChatToolExecutionPayload(
            payload: payload,
            summary: NSLocalizedString("TOOLS_CALENDAR_EVENT_DELETED", value: "Calendar event was deleted.", comment: "Tool summary")
        )
    }

    private func queryEvents(
        arguments: ChatToolArgumentReader,
        includePresentation: Bool
    ) async throws -> ChatToolExecutionPayload {
        let store = EKEventStore()
        try await EventKitHelper.requestAccess(for: .event, store: store)

        let calendar = Calendar.autoupdatingCurrent
        let requestedRange = try arguments.temporalRange(defaultRange: .today, calendar: calendar)
        guard let requestedRange, requestedRange.isValid else {
            throw ChatToolError.invalidArguments(NSLocalizedString("TOOLS_CALENDAR_INVALID_RANGE", value: "Calendar range end must be after start.", comment: "Tool-use error"))
        }
        let cappedEndExclusive = min(calendar.date(byAdding: .day, value: 31, to: requestedRange.start) ?? requestedRange.end, requestedRange.end)
        let rangeTruncated = requestedRange.end > cappedEndExclusive
        let limit = try arguments.int("limit", default: 20, range: 1...50)
        let calendarName = arguments.string("calendar_name")?.lowercased()
        let keywords = try EventKitHelper.keywords(from: arguments)

        let calendars = store.calendars(for: .event).filter { cal in
            calendarName.map { cal.title.lowercased() == $0 } ?? true
        }

        let events: [EKEvent]
        let truncated: Bool
        if calendarName != nil && calendars.isEmpty {
            events = []
            truncated = false
        } else {
            let predicate = store.predicateForEvents(withStart: requestedRange.start, end: cappedEndExclusive, calendars: calendars)
            let sorted = store.events(matching: predicate)
                .filter { EventKitHelper.matches(fields: [$0.title, $0.location, $0.notes, $0.calendar?.title], keywords: keywords) }
                .sorted { $0.startDate < $1.startDate }
            events = Array(sorted.prefix(limit))
            truncated = sorted.count > limit || rangeTruncated
        }

        let rows: [JSONValue] = events.map { event in
            .object([
                "event_id": .string(event.eventIdentifier ?? ""),
                "title": .string(event.title ?? ""),
                "calendar": .string(event.calendar?.title ?? ""),
                "start": .string(EventKitHelper.localISO(event.startDate)),
                "start_utc": .string(EventKitHelper.utcISO(event.startDate)),
                "end": .string(EventKitHelper.localISO(event.endDate)),
                "end_utc": .string(EventKitHelper.utcISO(event.endDate)),
                "is_all_day": .bool(event.isAllDay),
                "location": .string(event.location ?? ""),
                "notes": .string(event.notes ?? "")
            ])
        }
        var payload: [String: JSONValue] = [
            "events": .array(rows),
            "count": .number(Double(rows.count)),
            "truncated": .bool(truncated),
            "range_truncated": .bool(rangeTruncated),
            "start": .string(EventKitHelper.localISO(requestedRange.start)),
            "end": .string(EventKitHelper.localISO(cappedEndExclusive)),
            "keywords": .array(keywords.map(JSONValue.string))
        ]
        payload.merge(ChatToolTimeFormatter.timeZonePayloadFields()) { current, _ in current }

        let summary = String(format: NSLocalizedString("TOOLS_CALENDAR_FOUND_COUNT", value: "Calendar events found: %d.", comment: "Tool summary"), rows.count)
        let presentation: ChatToolPresentation? = includePresentation ? ChatToolPresentation(
            title: NSLocalizedString("TOOLS_CALENDAR_EVENTS", value: "Calendar Events", comment: "Tool presentation title"),
            subtitle: summary,
            items: events.enumerated().map { index, event in
                let title = EventKitHelper.nonEmpty(event.title) ?? NSLocalizedString("TOOLS_CALENDAR_UNTITLED_EVENT", value: "Untitled Event", comment: "Tool presentation fallback")
                let start = EventKitHelper.localISO(event.startDate)
                let end = EventKitHelper.localISO(event.endDate)
                return ChatToolPresentationItem(
                    id: EventKitHelper.nonEmpty(event.eventIdentifier) ?? "\(index)-\(title)-\(start)",
                    title: title,
                    subtitle: "\(start) - \(end)",
                    detail: EventKitHelper.nonEmpty(event.location),
                    metadata: [
                        "calendar": event.calendar?.title ?? "",
                        "all_day": event.isAllDay ? "true" : "false",
                        "notes": event.notes ?? ""
                    ]
                )
            },
            kind: .calendar
        ) : nil

        return ChatToolExecutionPayload(payload: payload, summary: summary, presentation: presentation)
    }
}

struct EventKitRemindersTool: RemindersToolServing {
    func listReminders(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        try await queryReminders(arguments: arguments, includePresentation: false)
    }

    func showReminders(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        try await queryReminders(arguments: arguments, includePresentation: true)
    }

    func createReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let store = EKEventStore()
        try await EventKitHelper.requestAccess(for: .reminder, store: store)

        let reminder = EKReminder(eventStore: store)
        reminder.title = try arguments.requiredString("title")
        reminder.notes = arguments.string("notes")
        reminder.priority = try arguments.int("priority", default: 0, range: 0...9)
        reminder.calendar = try EventKitHelper.resolveCalendar(named: arguments.string("list_name"), entityType: .reminder, in: store)
        if let due = try arguments.temporalTimePoint("due") {
            let dateComponents = EventKitReminderDateComponentsFactory.make(date: due.date, isDateOnly: due.isDateOnly)
            reminder.startDateComponents = dateComponents
            reminder.dueDateComponents = dateComponents
        }
        try Task.checkCancellation()
        try store.save(reminder, commit: true)

        let dueDate = reminder.dueDateComponents?.date
        var payload: [String: JSONValue] = [
            "reminder_id": .string(reminder.calendarItemIdentifier),
            "title": .string(reminder.title ?? ""),
            "list": .string(reminder.calendar.title),
            "due": .string(EventKitHelper.localISO(dueDate)),
            "due_utc": .string(EventKitHelper.utcISO(dueDate)),
            "priority": .number(Double(reminder.priority))
        ]
        payload.merge(ChatToolTimeFormatter.timeZonePayloadFields(for: dueDate ?? Date())) { current, _ in current }

        return ChatToolExecutionPayload(
            payload: payload,
            summary: NSLocalizedString("TOOLS_REMINDERS_CREATED", value: "Reminder was created.", comment: "Tool summary"),
            presentation: ChatToolPresentation(
                title: NSLocalizedString("TOOLS_REMINDERS_CREATED_ACTIVITY", value: "Created Reminder", comment: "Tool presentation title"),
                subtitle: reminder.calendar.title,
                items: [
                    ChatToolPresentationItem(
                        id: reminder.calendarItemIdentifier,
                        title: reminder.title ?? "",
                        subtitle: dueDate.map { EventKitHelper.localISO($0) },
                        detail: reminder.notes,
                        metadata: [
                            "list": reminder.calendar.title,
                            "priority": "\(reminder.priority)",
                            "completed": "false"
                        ]
                    )
                ],
                kind: .reminders
            )
        )
    }

    func deleteReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let store = EKEventStore()
        try await EventKitHelper.requestAccess(for: .reminder, store: store)

        let reminderID = try arguments.requiredString("reminder_id")
        guard let reminder = store.calendarItem(withIdentifier: reminderID) as? EKReminder else {
            throw ChatToolError.invalidArguments(
                NSLocalizedString("TOOLS_REMINDERS_NOT_FOUND", value: "No reminder matches the supplied reminder_id.", comment: "Tool-use error")
            )
        }
        let payload: [String: JSONValue] = [
            "reminder_id": .string(reminder.calendarItemIdentifier),
            "title": .string(reminder.title ?? ""),
            "list": .string(reminder.calendar.title),
            "due": .string(EventKitHelper.localISO(reminder.dueDateComponents?.date)),
            "is_completed": .bool(reminder.isCompleted)
        ]
        try Task.checkCancellation()
        try store.remove(reminder, commit: true)
        return ChatToolExecutionPayload(
            payload: payload,
            summary: NSLocalizedString("TOOLS_REMINDERS_DELETED", value: "Reminder was deleted.", comment: "Tool summary")
        )
    }

    private func queryReminders(
        arguments: ChatToolArgumentReader,
        includePresentation: Bool
    ) async throws -> ChatToolExecutionPayload {
        let store = EKEventStore()
        try await EventKitHelper.requestAccess(for: .reminder, store: store)

        let status = arguments.string("status") ?? "incomplete"
        guard ["incomplete", "completed", "all"].contains(status) else {
            throw ChatToolError.invalidArguments(NSLocalizedString("TOOLS_REMINDERS_INVALID_STATUS", value: "status must be incomplete, completed, or all.", comment: "Tool-use error"))
        }
        let listName = arguments.string("list_name")?.lowercased()
        let limit = try arguments.int("limit", default: 20, range: 1...50)
        let requestedRange = try arguments.temporalRange(defaultRange: nil, calendar: .autoupdatingCurrent)
        if let requestedRange, !requestedRange.isValid {
            throw ChatToolError.invalidArguments(NSLocalizedString("TOOLS_REMINDERS_INVALID_RANGE", value: "Reminder range end must be after start.", comment: "Tool-use error"))
        }
        let keywords = try EventKitHelper.keywords(from: arguments)

        let calendars = store.calendars(for: .reminder).filter { cal in
            listName.map { cal.title.lowercased() == $0 } ?? true
        }

        let limitedReminders: [EventKitReminderSnapshot]
        let truncated: Bool
        if listName != nil && calendars.isEmpty {
            limitedReminders = []
            truncated = false
        } else {
            let predicate = store.predicateForReminders(in: calendars)
            let fetched: [EventKitReminderSnapshot] = await withCheckedContinuation { continuation in
                store.fetchReminders(matching: predicate) { reminders in
                    continuation.resume(returning: (reminders ?? []).map(EventKitReminderSnapshot.init(reminder:)))
                }
            }
            let sorted = fetched
                .filter { reminder in
                    let statusMatches = status == "all" || (status == "completed" ? reminder.isCompleted : !reminder.isCompleted)
                    let rangeMatches = requestedRange.map { range in
                        reminder.dueDate.map { $0 >= range.start && $0 < range.end } ?? false
                    } ?? true
                    return statusMatches && rangeMatches && EventKitHelper.matches(fields: [reminder.title, reminder.notes, reminder.listTitle], keywords: keywords)
                }
                .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
            limitedReminders = Array(sorted.prefix(limit))
            truncated = sorted.count > limit
        }

        let rows: [JSONValue] = limitedReminders.map { reminder in
            .object([
                "reminder_id": .string(reminder.identifier),
                "title": .string(reminder.title ?? ""),
                "list": .string(reminder.listTitle),
                "is_completed": .bool(reminder.isCompleted),
                "due": .string(EventKitHelper.localISO(reminder.dueDate)),
                "due_utc": .string(EventKitHelper.utcISO(reminder.dueDate)),
                "priority": .number(Double(reminder.priority)),
                "notes": .string(reminder.notes ?? "")
            ])
        }
        var payload: [String: JSONValue] = [
            "reminders": .array(rows),
            "count": .number(Double(rows.count)),
            "truncated": .bool(truncated),
            "start": .string(EventKitHelper.localISO(requestedRange?.start)),
            "end": .string(EventKitHelper.localISO(requestedRange?.end)),
            "keywords": .array(keywords.map(JSONValue.string))
        ]
        payload.merge(ChatToolTimeFormatter.timeZonePayloadFields()) { current, _ in current }

        let summary = String(format: NSLocalizedString("TOOLS_REMINDERS_FOUND_COUNT", value: "Reminders found: %d.", comment: "Tool summary"), rows.count)
        let presentation: ChatToolPresentation? = includePresentation ? ChatToolPresentation(
            title: NSLocalizedString("TOOLS_REMINDERS", value: "Reminders", comment: "Tool presentation title"),
            subtitle: summary,
            items: limitedReminders.enumerated().map { index, reminder in
                let title = EventKitHelper.nonEmpty(reminder.title) ?? NSLocalizedString("TOOLS_REMINDERS_UNTITLED", value: "Untitled Reminder", comment: "Tool presentation fallback")
                let due = EventKitHelper.localISO(reminder.dueDate)
                return ChatToolPresentationItem(
                    id: EventKitHelper.nonEmpty(reminder.identifier) ?? "\(index)-\(title)-\(due)",
                    title: title,
                    subtitle: due.isEmpty ? nil : due,
                    detail: EventKitHelper.nonEmpty(reminder.notes),
                    metadata: [
                        "list": reminder.listTitle,
                        "priority": "\(reminder.priority)",
                        "completed": reminder.isCompleted ? "true" : "false"
                    ]
                )
            },
            kind: .reminders
        ) : nil

        return ChatToolExecutionPayload(payload: payload, summary: summary, presentation: presentation)
    }
}

private enum EventKitHelper {
    static func requestAccess(for entityType: EKEntityType, store: EKEventStore) async throws {
        let granted: Bool
        let deniedMessage: String
        switch entityType {
        case .event:
            granted = try await store.requestFullAccessToEvents()
            deniedMessage = NSLocalizedString("TOOLS_CALENDAR_PERMISSION_DENIED", value: "Calendar permission was denied.", comment: "Tool-use error")
        case .reminder:
            granted = try await store.requestFullAccessToReminders()
            deniedMessage = NSLocalizedString("TOOLS_REMINDERS_PERMISSION_DENIED", value: "Reminders permission was denied.", comment: "Tool-use error")
        @unknown default:
            granted = false
            deniedMessage = NSLocalizedString("TOOLS_CALENDAR_PERMISSION_DENIED", value: "Calendar permission was denied.", comment: "Tool-use error")
        }
        guard granted else { throw ChatToolError.denied(deniedMessage) }
    }

    static func resolveCalendar(named name: String?, entityType: EKEntityType, in store: EKEventStore) throws -> EKCalendar {
        let isEvent = entityType == .event
        guard let name else {
            let defaultCalendar = isEvent ? store.defaultCalendarForNewEvents : store.defaultCalendarForNewReminders()
            guard let defaultCalendar else {
                let message = isEvent
                    ? NSLocalizedString("TOOLS_CALENDAR_DEFAULT_UNAVAILABLE", value: "No default calendar is available.", comment: "Tool-use error")
                    : NSLocalizedString("TOOLS_REMINDERS_DEFAULT_LIST_UNAVAILABLE", value: "No default reminder list is available.", comment: "Tool-use error")
                throw ChatToolError.failed(message)
            }
            return defaultCalendar
        }
        let lowercased = name.lowercased()
        let exactMatches = store.calendars(for: entityType).filter { $0.title.lowercased() == lowercased }
        if exactMatches.count == 1, let calendar = exactMatches.first {
            return calendar
        }
        if exactMatches.count > 1 {
            let format = isEvent
                ? NSLocalizedString("TOOLS_CALENDAR_NAME_AMBIGUOUS", value: "Calendar name is ambiguous: %@", comment: "Tool-use error")
                : NSLocalizedString("TOOLS_REMINDERS_LIST_AMBIGUOUS", value: "Reminder list name is ambiguous: %@", comment: "Tool-use error")
            throw ChatToolError.invalidArguments(String(format: format, name))
        }
        let format = isEvent
            ? NSLocalizedString("TOOLS_CALENDAR_NOT_FOUND", value: "Calendar not found: %@", comment: "Tool-use error")
            : NSLocalizedString("TOOLS_REMINDERS_LIST_NOT_FOUND", value: "Reminder list not found: %@", comment: "Tool-use error")
        throw ChatToolError.invalidArguments(String(format: format, name))
    }

    static func keywords(from arguments: ChatToolArgumentReader) throws -> [String] {
        var output: [String] = []
        var seen = Set<String>()
        for value in try arguments.stringArray("keywords") {
            let normalized = value.lowercased()
            if seen.insert(normalized).inserted {
                output.append(normalized)
            }
        }
        return output
    }

    static func matches(fields: [String?], keywords: [String]) -> Bool {
        guard !keywords.isEmpty else { return true }
        let haystack = fields.compactMap { $0?.lowercased() }.joined(separator: "\n")
        return keywords.contains { haystack.contains($0) }
    }

    static func localISO(_ date: Date?) -> String {
        date.map { ChatToolTimeFormatter.localISO8601String(from: $0) } ?? ""
    }

    static func utcISO(_ date: Date?) -> String {
        date.map(ChatToolTimeFormatter.utcISO8601String) ?? ""
    }

    static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

private struct EventKitReminderSnapshot: Sendable {
    let identifier: String
    let title: String?
    let listTitle: String
    let isCompleted: Bool
    let dueDate: Date?
    let priority: Int
    let notes: String?

    init(reminder: EKReminder) {
        identifier = reminder.calendarItemIdentifier
        title = reminder.title
        listTitle = reminder.calendar.title
        isCompleted = reminder.isCompleted
        dueDate = reminder.dueDateComponents?.date
        priority = reminder.priority
        notes = reminder.notes
    }
}
#else
struct EventKitCalendarTool: CalendarToolServing {
    private static var unsupportedError: ChatToolError {
        .unsupported(NSLocalizedString("TOOLS_CALENDAR_UNSUPPORTED", value: "Calendar access is not available on this platform.", comment: "Tool-use error"))
    }

    func listEvents(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload { throw Self.unsupportedError }
    func createEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload { throw Self.unsupportedError }
    func deleteEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload { throw Self.unsupportedError }
    func showEvents(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload { throw Self.unsupportedError }
}

struct EventKitRemindersTool: RemindersToolServing {
    private static var unsupportedError: ChatToolError {
        .unsupported(NSLocalizedString("TOOLS_REMINDERS_UNSUPPORTED", value: "Reminders access is not available on this platform.", comment: "Tool-use error"))
    }

    func listReminders(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload { throw Self.unsupportedError }
    func createReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload { throw Self.unsupportedError }
    func deleteReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload { throw Self.unsupportedError }
    func showReminders(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload { throw Self.unsupportedError }
}
#endif
