//
//  EventKitToolAdapters.swift
//  Mallow
//
//  Created by Codex on 2026.06.22.
//

import Foundation
#if canImport(EventKit)
import EventKit
import CoreLocation
#endif

protocol CalendarToolServing: Sendable {
    func saveContainer(_ args: ChatToolArgumentReader, rename: Bool) async throws -> ChatToolExecutionPayload
    func containers() async throws -> ChatToolExecutionPayload
    func updateEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func listEvents(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func createEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func deleteEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func showEvents(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
}

protocol RemindersToolServing: Sendable {
    func saveContainer(_ args: ChatToolArgumentReader, rename: Bool) async throws -> ChatToolExecutionPayload
    func containers() async throws -> ChatToolExecutionPayload
    func updateReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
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

    func saveContainer(_ args: ChatToolArgumentReader, rename: Bool) async throws -> ChatToolExecutionPayload {
        try await EventKitHelper.saveContainer(args, type: .event, rename: rename)
    }

    func containers() async throws -> ChatToolExecutionPayload {
        try await EventKitHelper.catalog(.event)
    }

    func createEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        try await save(arguments, creating: true)
    }

    func updateEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        try await save(arguments, creating: false)
    }

    private func save(_ args: ChatToolArgumentReader, creating: Bool) async throws -> ChatToolExecutionPayload {
        let store = EventKitHelper.sharedStore
        try await EventKitHelper.requestAccess(for: .event, store: store)
        let event = creating ? EKEvent(eventStore: store) : try existing(args, store)
        let future = try args.bool("future_events")
        if !creating {
            guard !args.keys.subtracting(["event_id", "future_events"]).isEmpty else { throw Schedule.invalid }
            if future && !Self.recurring(event) { throw Schedule.invalid }
            if Self.recurring(event) && args.contains("recurrence") && !future { throw Schedule.invalid }
        }
        try Schedule.applyFields(args, to: event, type: .event, in: store, creating: creating)
        if args.contains("location") { event.location = args.string("location") }
        let allDay = try args.bool("is_all_day", default: event.isAllDay)
        let newStart = try args.temporalTimePoint("start")
        let newEnd = try args.temporalTimePoint("end")
        if creating || allDay != event.isAllDay {
            guard newStart != nil, newEnd != nil else { throw Schedule.invalid }
        }
        guard newStart.map({ $0.isDateOnly == allDay }) ?? true,
              newEnd.map({ $0.isDateOnly == allDay }) ?? true,
              let start = newStart?.date ?? event.startDate else { throw Schedule.invalid }
        var end = newEnd?.date ?? event.endDate
        if !creating, newStart != nil, newEnd == nil {
            if allDay {
                let calendar = Calendar.autoupdatingCurrent
                let days = calendar.dateComponents([.day], from: event.startDate, to: event.endDate).day
                end = days.flatMap { calendar.date(byAdding: .day, value: $0, to: start) }
            } else {
                end = start.addingTimeInterval(event.endDate.timeIntervalSince(event.startDate))
            }
        }
        guard let end, end > start else {
            throw ChatToolError.invalidArguments(String(localized: "TOOLS_CALENDAR_EVENT_INVALID_RANGE", defaultValue: "Event end must be after start."))
        }
        if newStart != nil { event.startDate = start }
        if newEnd != nil || newStart != nil { event.endDate = end }
        if creating || args.contains("is_all_day") { event.isAllDay = allDay }
        try Schedule.configure(event, args, anchor: start)
        try Task.checkCancellation()
        try store.save(event, span: future ? .futureEvents : .thisEvent, commit: true)
        let record = Self.record(event)
        return ChatToolExecutionPayload(
            payload: record.fields,
            summary: creating ? String(localized: "TOOLS_CALENDAR_EVENT_CREATED", defaultValue: "Calendar event was created.") : Schedule.saved,
            presentation: ChatToolPresentation(
                title: creating ? String(localized: "TOOLS_CALENDAR_CREATED_ACTIVITY", defaultValue: "Created Calendar Event") : Schedule.saved,
                subtitle: event.calendar.title, items: [record.card], kind: .calendar
            )
        )
    }

    private func existing(_ args: ChatToolArgumentReader, _ store: EKEventStore) throws -> EKEvent {
        guard let snapshot = args.verifiedItem else { throw ChatToolError.staleItem }
        let row = ChatToolArgumentReader(fields: snapshot)
        let event = try occurrence(try args.requiredString("event_id"), startText: row.string("start_utc"), calendarID: row.string("calendar_id"), store: store)
        guard Self.record(event).fields == snapshot else { throw ChatToolError.staleItem }
        return event
    }

    func editorRecord(_ item: ChatToolPresentationItem) async throws -> [String: JSONValue] {
        let store = EventKitHelper.sharedStore
        try await EventKitHelper.requestAccess(for: .event, store: store)
        let event = try occurrence(item.id, startText: item.metadata["start"], calendarID: item.metadata["calendar_id"], store: store)
        return Self.record(event).fields
    }

    private func occurrence(_ eventID: String, startText: String?, calendarID: String?, store: EKEventStore) throws -> EKEvent {
        guard let start = startText.flatMap({ ChatToolTemporalResolver.parseDateTime($0) }),
              let id = calendarID, let calendar = store.calendar(withIdentifier: id),
              calendar.allowsContentModifications else { throw ChatToolError.staleItem }
        // An identifier lookup returns the first event in a series. Resolve the concrete occurrence instead.
        let predicate = store.predicateForEvents(withStart: start.addingTimeInterval(-1), end: start.addingTimeInterval(1), calendars: [calendar])
        let matches = store.events(matching: predicate).filter { Self.record($0).card.id == eventID }
        guard matches.count == 1, let event = matches.first else { throw ChatToolError.staleItem }
        return event
    }

    func deleteEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let store = EventKitHelper.sharedStore
        try await EventKitHelper.requestAccess(for: .event, store: store)
        let event = try existing(arguments, store)
        let future = try arguments.bool("delete_future_events")
        guard !future || Self.recurring(event) else { throw Schedule.invalid }
        var payload = Self.record(event).fields
        payload["deleted_future_events"] = .bool(future)
        payload["deleted"] = .bool(true)
        try Task.checkCancellation()
        try store.remove(event, span: future ? .futureEvents : .thisEvent, commit: true)
        return ChatToolExecutionPayload(payload: payload, summary: String(localized: "TOOLS_CALENDAR_EVENT_DELETED", defaultValue: "Calendar event was deleted."))
    }

    private static func recurring(_ event: EKEvent) -> Bool { event.hasRecurrenceRules || event.isDetached }

    private static func record(_ event: EKEvent) -> ScheduleRecord {
        let start = EventKitHelper.localISO(event.startDate)
        let end = EventKitHelper.localISO(event.endDate)
        let occurrence = EventKitHelper.utcISO(event.occurrenceDate ?? event.startDate)
        let id = (event.eventIdentifier ?? event.calendarItemIdentifier) + (recurring(event) ? "@" + occurrence : "")
        var fields = Schedule.fields(event)
        fields["event_id"] = .string(id)
        fields["recurring"] = .bool(recurring(event))
        fields["calendar"] = .string(event.calendar.title)
        fields["calendar_id"] = .string(event.calendar.calendarIdentifier)
        fields["start"] = .string(start)
        fields["end"] = .string(end)
        fields["start_utc"] = .string(EventKitHelper.utcISO(event.startDate))
        fields["end_utc"] = .string(EventKitHelper.utcISO(event.endDate))
        fields["location"] = .string(event.location ?? "")
        fields["is_all_day"] = .bool(event.isAllDay)
        fields["is_free"] = .bool(event.availability == .free)
        return ScheduleRecord(fields: fields, card: ChatToolPresentationItem(
            id: id, title: EventKitHelper.nonEmpty(event.title) ?? String(localized: "TOOLS_CALENDAR_UNTITLED_EVENT", defaultValue: "Untitled Event"),
            subtitle: "\(start) - \(end)", detail: event.location,
            metadata: ["calendar": event.calendar.title, "all_day": String(event.isAllDay), "notes": event.notes ?? "",
                       "recurring": String(recurring(event)), "writable": String(event.calendar.allowsContentModifications),
                       "start": start, "end": end, "calendar_id": event.calendar.calendarIdentifier]
        ))
    }

    private func queryEvents(arguments args: ChatToolArgumentReader, includePresentation: Bool) async throws -> ChatToolExecutionPayload {
        let store = EventKitHelper.sharedStore
        try await EventKitHelper.requestAccess(for: .event, store: store)
        let calendar = Calendar.autoupdatingCurrent
        guard let range = try args.temporalRange(defaultRange: .today), range.isValid,
              let cap = calendar.date(byAdding: .day, value: 31, to: range.start) else {
            throw ChatToolError.invalidArguments(String(localized: "TOOLS_CALENDAR_INVALID_RANGE", defaultValue: "Calendar range end must be after start."))
        }
        let end = min(cap, range.end)
        let calendars = try EventKitHelper.sources(args, .event, store)
        let keywords = try EventKitHelper.keywords(from: args)
        var events: [EKEvent] = []
        if !calendars.isEmpty {
            let predicate = store.predicateForEvents(withStart: range.start, end: end, calendars: calendars)
            events = store.events(matching: predicate).filter {
                EventKitHelper.matches(fields: [$0.title, $0.location, $0.notes, $0.calendar.title], keywords: keywords)
            }.sorted { lhs, rhs in
                if lhs.startDate != rhs.startDate { return lhs.startDate < rhs.startDate }
                return lhs.calendarItemIdentifier < rhs.calendarItemIdentifier
            }
        }
        if args.contains("free_minutes") {
            guard keywords.isEmpty, end == range.end, !calendars.isEmpty else { throw Schedule.invalid }
            let duration = Double(try args.int("free_minutes", default: 30, range: 1...44640)) * 60
            var cursor = range.start
            var gaps: [JSONValue] = []
            func addGap(to boundary: Date) {
                if boundary.timeIntervalSince(cursor) >= duration {
                    gaps.append(.object(["start": .string(EventKitHelper.localISO(cursor)), "end": .string(EventKitHelper.localISO(boundary))]))
                }
            }
            for event in events where event.availability != .free && event.status != .canceled {
                addGap(to: min(event.startDate, end))
                cursor = max(cursor, event.endDate)
            }
            addGap(to: end)
            return ChatToolExecutionPayload(payload: ["free_intervals": .array(gaps), "count": .number(Double(gaps.count))],
                                            summary: String(localized: "TOOLS_CALENDAR", defaultValue: "Calendar"))
        }
        let page = try Schedule.page(args, total: events.count)
        let rows = events[page].map(Self.record)
        return Schedule.results(rows, total: events.count, page: page, start: range.start, end: end, keywords: keywords,
                                clipped: end != range.end, show: includePresentation, event: true)
    }
}

struct EventKitRemindersTool: RemindersToolServing {
    func saveContainer(_ args: ChatToolArgumentReader, rename: Bool) async throws -> ChatToolExecutionPayload {
        try await EventKitHelper.saveContainer(args, type: .reminder, rename: rename)
    }

    func containers() async throws -> ChatToolExecutionPayload {
        try await EventKitHelper.catalog(.reminder)
    }

    func listReminders(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        try await queryReminders(arguments, show: false)
    }

    func showReminders(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        try await queryReminders(arguments, show: true)
    }

    func createReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        try await save(arguments, creating: true)
    }

    func updateReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        try await save(arguments, creating: false)
    }

    func editorRecord(_ item: ChatToolPresentationItem) async throws -> [String: JSONValue] {
        let store = EventKitHelper.sharedStore
        try await EventKitHelper.requestAccess(for: .reminder, store: store)
        guard let reminder = store.calendarItem(withIdentifier: item.id) as? EKReminder,
              reminder.calendar.allowsContentModifications else { throw ChatToolError.staleItem }
        return Self.record(reminder).fields
    }

    private func existing(_ args: ChatToolArgumentReader, _ store: EKEventStore) throws -> EKReminder {
        let id = try args.requiredString("reminder_id")
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder,
              reminder.calendar.allowsContentModifications,
              Self.record(reminder).fields == args.verifiedItem else { throw ChatToolError.staleItem }
        return reminder
    }

    private func save(_ args: ChatToolArgumentReader, creating: Bool) async throws -> ChatToolExecutionPayload {
        let store = EventKitHelper.sharedStore
        try await EventKitHelper.requestAccess(for: .reminder, store: store)
        let reminder = creating ? EKReminder(eventStore: store) : try existing(args, store)
        guard !args.keys.subtracting(["reminder_id"]).isEmpty else { throw Schedule.invalid }
        try Schedule.applyFields(args, to: reminder, type: .reminder, in: store, creating: creating)
        if args.contains("priority") { reminder.priority = try args.int("priority", default: 0, range: 0...9) }
        if try args.bool("clear_due") {
            guard !args.contains("due") else { throw Schedule.invalid }
            if reminder.startDateComponents == reminder.dueDateComponents { reminder.startDateComponents = nil }
            reminder.dueDateComponents = nil
        } else if args.contains("due") {
            guard let due = try args.temporalTimePoint("due") else { throw Schedule.invalid }
            let components = EventKitReminderDateComponentsFactory.make(date: due.date, isDateOnly: due.isDateOnly)
            if reminder.startDateComponents == nil || reminder.startDateComponents == reminder.dueDateComponents {
                reminder.startDateComponents = components
            }
            reminder.dueDateComponents = components
        }
        if args.value("clear_due") == .bool(false) && args.keys == ["reminder_id", "clear_due"] { throw Schedule.invalid }
        try Schedule.configure(reminder, args, anchor: reminder.dueDateComponents?.date)
        if (args.contains("due") || args.contains("clear_due")) && reminder.dueDateComponents?.hour == nil,
           reminder.alarms?.contains(where: { $0.absoluteDate == nil && $0.structuredLocation == nil }) == true {
            throw Schedule.invalid
        }
        if args.contains("is_completed") { reminder.isCompleted = try args.bool("is_completed") }
        try Task.checkCancellation()
        try store.save(reminder, commit: true)
        let record = Self.record(reminder)
        return ChatToolExecutionPayload(
            payload: record.fields,
            summary: creating ? String(localized: "TOOLS_REMINDERS_CREATED", defaultValue: "Reminder was created.") : Schedule.saved,
            presentation: ChatToolPresentation(
                title: creating ? String(localized: "TOOLS_REMINDERS_CREATED_ACTIVITY", defaultValue: "Created Reminder") : Schedule.saved,
                subtitle: reminder.calendar.title, items: [record.card], kind: .reminders
            )
        )
    }

    func deleteReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let store = EventKitHelper.sharedStore
        try await EventKitHelper.requestAccess(for: .reminder, store: store)
        let reminder = try existing(arguments, store)
        var fields = Self.record(reminder).fields
        fields["deleted"] = .bool(true)
        try Task.checkCancellation()
        try store.remove(reminder, commit: true)
        return ChatToolExecutionPayload(payload: fields, summary: String(localized: "TOOLS_REMINDERS_DELETED", defaultValue: "Reminder was deleted."))
    }

    private static func record(_ reminder: EKReminder) -> ScheduleRecord {
        let components = reminder.dueDateComponents
        let date = components?.date
        let dateOnly = components != nil && components?.hour == nil
        let due = dateOnly ? date.map { ChatToolTimeFormatter.localDateString(from: $0, calendar: components?.calendar ?? .current) } ?? "" : EventKitHelper.localISO(date)
        let id = reminder.calendarItemIdentifier
        var fields = Schedule.fields(reminder)
        fields["reminder_id"] = .string(id)
        fields["list"] = .string(reminder.calendar.title)
        fields["list_id"] = .string(reminder.calendar.calendarIdentifier)
        fields["due"] = .string(due)
        fields["due_utc"] = .string(dateOnly ? "" : EventKitHelper.utcISO(date))
        fields["date_only"] = .bool(dateOnly)
        fields["is_completed"] = .bool(reminder.isCompleted)
        fields["completed_at"] = .string(EventKitHelper.localISO(reminder.completionDate))
        fields["priority"] = .number(Double(reminder.priority))
        return ScheduleRecord(fields: fields, card: ChatToolPresentationItem(
            id: id, title: EventKitHelper.nonEmpty(reminder.title) ?? String(localized: "TOOLS_REMINDERS_UNTITLED", defaultValue: "Untitled Reminder"),
            subtitle: EventKitHelper.nonEmpty(due), detail: reminder.notes,
            metadata: ["list": reminder.calendar.title, "priority": String(reminder.priority), "completed": String(reminder.isCompleted),
                       "recurring": String(reminder.hasRecurrenceRules), "writable": String(reminder.calendar.allowsContentModifications)]
        ))
    }

    private func queryReminders(_ args: ChatToolArgumentReader, show: Bool) async throws -> ChatToolExecutionPayload {
        let store = EventKitHelper.sharedStore
        try await EventKitHelper.requestAccess(for: .reminder, store: store)
        let completion = args.string("date_field") == "completed"
        let status = args.string("status") ?? (completion ? "completed" : "incomplete")
        guard !completion || status != "incomplete" else { throw Schedule.invalid }
        let unscheduled = try args.bool("unscheduled")
        let range = try args.temporalRange(defaultRange: nil)
        guard range?.isValid != false, !(unscheduled && range != nil && !completion) else {
            throw ChatToolError.invalidArguments(String(localized: "TOOLS_REMINDERS_INVALID_RANGE", defaultValue: "Reminder range end must be after start."))
        }
        let keywords = try EventKitHelper.keywords(from: args)
        let calendars = try EventKitHelper.sources(args, .reminder, store)
        guard !calendars.isEmpty else {
            return Schedule.results([], total: 0, page: 0..<0, start: range?.start, end: range?.end,
                                    keywords: keywords, clipped: false, show: show, event: false)
        }
        let predicate = store.predicateForReminders(in: calendars)
        // Only materialize detailed records for the requested page. Keep EventKit objects in the callback,
        // retain the store for the full fetch lifetime, and cancel the request on task cancellation.
        let cancellationBox = EventKitReminderFetchBox(store: store)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                cancellationBox.start(continuation: continuation) {
                    store.fetchReminders(matching: predicate) { reminders in
                        withExtendedLifetime(store) {
                            guard let reminders else {
                                cancellationBox.finish(.failure(ChatToolError.failed(String(localized: "TOOLS_CALL_FAILED", defaultValue: "Tool call failed."))))
                                return
                            }
                            let matches = reminders.compactMap { reminder -> (date: Date, id: String, item: EKReminder)? in
                                guard status == "all" || (status == "completed") == reminder.isCompleted,
                                      !unscheduled || reminder.dueDateComponents == nil,
                                      EventKitHelper.matches(fields: [reminder.title, reminder.notes, reminder.calendar.title], keywords: keywords) else { return nil }
                                let date = completion ? reminder.completionDate : reminder.dueDateComponents?.date
                                if let range {
                                    guard let date, date >= range.start && date < range.end else { return nil }
                                }
                                return (date ?? .distantFuture, reminder.calendarItemIdentifier, reminder)
                            }.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
                            do {
                                let page = try Schedule.page(args, total: matches.count)
                                let records = matches[page].map { Self.record($0.item) }
                                cancellationBox.finish(.success(Schedule.results(records, total: matches.count, page: page, start: range?.start,
                                    end: range?.end, keywords: keywords, clipped: false, show: show, event: false)))
                            } catch {
                                cancellationBox.finish(.failure(error))
                            }
                        }
                    }
                }
            }
        } onCancel: {
            cancellationBox.cancel()
        }
    }
}

private final class EventKitReminderFetchBox: @unchecked Sendable {
    private let lock = NSLock()
    private let store: EKEventStore
    private var continuation: CheckedContinuation<ChatToolExecutionPayload, Error>?
    private var fetchHandle: Any?
    private var isCancelled = false

    init(store: EKEventStore) {
        self.store = store
    }

    func start(
        continuation: CheckedContinuation<ChatToolExecutionPayload, Error>,
        launch: () -> Any
    ) {
        let alreadyCancelled: Bool = lock.withLock {
            if isCancelled {
                return true
            }
            self.continuation = continuation
            return false
        }
        if alreadyCancelled {
            continuation.resume(throwing: CancellationError())
            return
        }
        let handle = launch()
        let shouldCancelHandle: Bool = lock.withLock {
            if isCancelled || self.continuation == nil {
                return true
            }
            fetchHandle = handle
            return false
        }
        if shouldCancelHandle {
            store.cancelFetchRequest(handle)
        }
    }

    func finish(_ result: Result<ChatToolExecutionPayload, Error>) {
        let continuationToResume: CheckedContinuation<ChatToolExecutionPayload, Error>? = lock.withLock {
            fetchHandle = nil
            guard let continuation else { return nil }
            self.continuation = nil
            return continuation
        }
        continuationToResume?.resume(with: result)
    }

    func cancel() {
        let (handleToCancel, continuationToResume): (Any?, CheckedContinuation<ChatToolExecutionPayload, Error>?) = lock.withLock {
            isCancelled = true
            let handle = fetchHandle
            fetchHandle = nil
            let continuation = self.continuation
            self.continuation = nil
            return (handle, continuation)
        }
        if let handleToCancel {
            store.cancelFetchRequest(handleToCancel)
        }
        continuationToResume?.resume(throwing: CancellationError())
    }
}

private enum EventKitHelper {
    nonisolated(unsafe) static let sharedStore = EKEventStore()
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

private extension EventKitHelper {
    static func containerFields(_ calendar: EKCalendar, _ type: EKEntityType, _ primary: EKCalendar?) -> [String: JSONValue] {
        [
            type == .event ? "calendar_id" : "list_id": .string(calendar.calendarIdentifier),
            "name": .string(calendar.title), "account": .string(calendar.source.title),
            "default": .bool(calendar.calendarIdentifier == primary?.calendarIdentifier),
            "writable": .bool(calendar.allowsContentModifications), "can_rename": .bool(!calendar.isImmutable)
        ]
    }

    static func saveContainer(_ args: ChatToolArgumentReader, type: EKEntityType, rename: Bool) async throws -> ChatToolExecutionPayload {
        let store = EventKitHelper.sharedStore
        try await requestAccess(for: type, store: store)
        let primary = type == .event ? store.defaultCalendarForNewEvents : store.defaultCalendarForNewReminders()
        let name = try args.requiredString("name")
        let target: EKCalendar
        if rename {
            guard let calendar = try sources(args, type, store).first, !calendar.isImmutable,
                  containerFields(calendar, type, primary) == args.verifiedItem else { throw ChatToolError.staleItem }
            target = calendar
        } else {
            guard let source = primary?.source else { throw Schedule.invalid }
            target = EKCalendar(for: type, eventStore: store)
            target.source = source
        }
        guard !store.calendars(for: type).contains(where: {
            $0 !== target && $0.source.sourceIdentifier == target.source.sourceIdentifier && $0.title.caseInsensitiveCompare(name) == .orderedSame
        }) else { throw Schedule.invalid }
        target.title = name
        try Task.checkCancellation()
        try store.saveCalendar(target, commit: true)
        return ChatToolExecutionPayload(
            payload: [type == .event ? "calendars" : "lists": .array([.object(containerFields(target, type, primary))])],
            summary: Schedule.saved
        )
    }

    static func catalog(_ type: EKEntityType) async throws -> ChatToolExecutionPayload {
        let store = EventKitHelper.sharedStore
        try await requestAccess(for: type, store: store)
        let event = type == .event
        let primary = event ? store.defaultCalendarForNewEvents : store.defaultCalendarForNewReminders()
        let rows = store.calendars(for: type).map { calendar in
            JSONValue.object(containerFields(calendar, type, primary))
        }
        return ChatToolExecutionPayload(
            payload: [event ? "calendars" : "lists": .array(rows)],
            summary: event ? String(localized: "TOOLS_CALENDAR", defaultValue: "Calendar") : String(localized: "TOOLS_REMINDERS", defaultValue: "Reminders")
        )
    }

    static func sources(_ args: ChatToolArgumentReader, _ type: EKEntityType, _ store: EKEventStore) throws -> [EKCalendar] {
        let name = type == .event ? "calendar_name" : "list_name"
        let id = type == .event ? "calendar_id" : "list_id"
        if args.contains(id) {
            let value = try args.requiredString(id)
            guard !args.contains(name), let source = store.calendars(for: type).first(where: { $0.calendarIdentifier == value }) else {
                throw Schedule.invalid
            }
            return [source]
        }
        if args.contains(name) { return [try resolveCalendar(named: args.requiredString(name), entityType: type, in: store)] }
        return store.calendars(for: type)
    }
}

private struct ScheduleRecord: Sendable {
    let fields: [String: JSONValue]
    let card: ChatToolPresentationItem
}

private enum Schedule {
    static var invalid: ChatToolError {
        .invalidArguments(String(localized: "TOOLS_INVALID_SCHEDULE", defaultValue: "Check the schedule, destination and alert settings."))
    }
    static var saved: String { String(localized: "TOOLS_SAVED", defaultValue: "Changes saved.") }
    static let weekdays = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"]

    static func page(_ args: ChatToolArgumentReader, total: Int) throws -> Range<Int> {
        let start = min(try args.int("offset", default: 0, range: 0...10_000_000), total)
        let limit = try args.int("limit", default: 20, range: 1...50)
        return start..<min(start + limit, total)
    }

    static func results(_ rows: [ScheduleRecord], total: Int, page: Range<Int>, start: Date?, end: Date?,
                        keywords: [String], clipped: Bool, show: Bool, event: Bool) -> ChatToolExecutionPayload {
        let more = page.upperBound < total
        var data: [String: JSONValue] = [
            event ? "events" : "reminders": .array(rows.map { .object($0.fields) }),
            "count": .number(Double(rows.count)), "total": .number(Double(total)),
            "next_offset": more ? .number(Double(page.upperBound)) : .null,
            "truncated": .bool(more || clipped), "range_truncated": .bool(clipped),
            "start": .string(EventKitHelper.localISO(start)), "end": .string(EventKitHelper.localISO(end)),
            "keywords": .array(keywords.map(JSONValue.string))
        ]
        data.merge(ChatToolTimeFormatter.timeZonePayloadFields()) { current, _ in current }
        let summary = String(format: event
            ? NSLocalizedString("TOOLS_CALENDAR_FOUND_COUNT", value: "Calendar events found: %d.", comment: "Tool summary")
            : NSLocalizedString("TOOLS_REMINDERS_FOUND_COUNT", value: "Reminders found: %d.", comment: "Tool summary"), total)
        let title = event ? String(localized: "TOOLS_CALENDAR_EVENTS", defaultValue: "Calendar Events") : String(localized: "TOOLS_REMINDERS", defaultValue: "Reminders")
        return ChatToolExecutionPayload(payload: data, summary: summary, presentation: show ? ChatToolPresentation(
            title: title, subtitle: summary, items: rows.map(\.card), kind: event ? .calendar : .reminders
        ) : nil)
    }

    static func fields(_ item: EKCalendarItem) -> [String: JSONValue] {
        var result: [String: JSONValue] = [
            "title": .string(item.title ?? ""), "notes": .string(item.notes ?? ""),
            "url": .string(item.url?.absoluteString ?? ""), "writable": .bool(item.calendar.allowsContentModifications),
            "modified": .string(EventKitHelper.utcISO(item.lastModifiedDate)),
            "recurring": .bool(item.hasRecurrenceRules),
            "timezone": .string(item.timeZone?.identifier ?? TimeZone.autoupdatingCurrent.identifier)
        ]
        if let alarms = item.alarms, !alarms.isEmpty {
            result["alerts"] = .array(alarms.map { alarm in
                if let place = alarm.structuredLocation {
                    return .object(["place": .string(place.title ?? ""), "when": .string(alarm.proximity == .enter ? "arrive" : "leave")])
                }
                if let date = alarm.absoluteDate { return .object(["at": .string(EventKitHelper.localISO(date))]) }
                return .object(["minutes_before": .number(-alarm.relativeOffset / 60)])
            })
        }
        if let rules = item.recurrenceRules, !rules.isEmpty {
            result["rules"] = .array(rules.map { rule in
                var fields: [String: JSONValue] = ["interval": .number(Double(rule.interval))]
                switch rule.frequency {
                case .daily: fields["frequency"] = .string("daily")
                case .weekly: fields["frequency"] = .string("weekly")
                case .monthly: fields["frequency"] = .string("monthly")
                case .yearly: fields["frequency"] = .string("yearly")
                @unknown default: break
                }
                if let days = rule.daysOfTheWeek {
                    fields["weekdays"] = .array(days.map { .string(weekdays[$0.dayOfTheWeek.rawValue - 1]) })
                }
                if let end = rule.recurrenceEnd {
                    if let date = end.endDate { fields["until"] = .string(EventKitHelper.localISO(date)) }
                    if end.occurrenceCount > 0 { fields["count"] = .number(Double(end.occurrenceCount)) }
                }
                return .object(fields)
            })
        }
        return result
    }

    static func applyFields(_ args: ChatToolArgumentReader, to item: EKCalendarItem, type: EKEntityType,
                            in store: EKEventStore, creating: Bool) throws {
        if creating || args.contains("title") { item.title = try args.requiredString("title") }
        if args.contains("notes") { item.notes = args.string("notes") }
        if args.contains("url") {
            if let raw = args.string("url") {
                guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else { throw invalid }
                item.url = url
            } else { item.url = nil }
        }
        let prefix = type == .event ? "calendar" : "list"
        if args.contains(prefix + "_id") || args.contains(prefix + "_name") {
            guard let destination = try EventKitHelper.sources(args, type, store).first else { throw invalid }
            item.calendar = destination
        } else if creating {
            item.calendar = try EventKitHelper.resolveCalendar(named: nil, entityType: type, in: store)
        }
        guard item.calendar.allowsContentModifications else { throw invalid }
    }

    static func configure(_ item: EKCalendarItem, _ args: ChatToolArgumentReader, anchor: Date?) throws {
        let features = ["interval", "weekdays", "repeat_count", "repeat_until"]
        let hasOptions = features.contains(where: args.contains)
        if let frequency = args.string("recurrence"), frequency != "none" {
            guard let anchor, !(args.contains("repeat_count") && args.contains("repeat_until")) else { throw invalid }
            let end: EKRecurrenceEnd?
            if args.contains("repeat_count") {
                end = EKRecurrenceEnd(occurrenceCount: try args.int("repeat_count", default: 1, range: 1...10_000))
            } else if args.contains("repeat_until") {
                guard let point = try args.temporalTimePoint("repeat_until") else { throw invalid }
                var date = point.date
                if point.isDateOnly {
                    guard let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: date) else { throw invalid }
                    date = nextDay.addingTimeInterval(-1)
                }
                guard date >= anchor else { throw invalid }
                end = EKRecurrenceEnd(end: date)
            } else { end = nil }
            let unit: EKRecurrenceFrequency
            switch frequency {
            case "daily": unit = .daily
            case "weekly": unit = .weekly
            case "monthly": unit = .monthly
            case "yearly": unit = .yearly
            default: throw invalid
            }
            let interval = try args.int("interval", default: 1, range: 1...999)
            let names = try args.stringArray("weekdays")
            if !names.isEmpty {
                guard unit == .weekly, names.contains(weekdays[Calendar.current.component(.weekday, from: anchor) - 1]) else { throw invalid }
                let days = try names.map { name in
                    guard let index = weekdays.firstIndex(of: name), let day = EKWeekday(rawValue: index + 1) else { throw invalid }
                    return EKRecurrenceDayOfWeek(dayOfTheWeek: day, weekNumber: 0)
                }
                item.recurrenceRules = [EKRecurrenceRule(recurrenceWith: unit, interval: interval, daysOfTheWeek: days,
                    daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: end)]
            } else {
                item.recurrenceRules = [EKRecurrenceRule(recurrenceWith: unit, interval: interval, end: end)]
            }
        } else {
            guard !hasOptions else { throw invalid }
            if args.contains("recurrence") { item.recurrenceRules = nil }
        }
        if (args.contains("recurrence") || args.contains("clear_due")) && item.hasRecurrenceRules && anchor == nil { throw invalid }
        guard ["alert_minutes", "alert_at", "place_alert"].filter(args.contains).count <= 1 else { throw invalid }
        if case let .array(offsets)? = args.value("alert_minutes") {
            if !offsets.isEmpty {
                guard anchor != nil else { throw invalid }
                if let reminder = item as? EKReminder, reminder.dueDateComponents?.hour == nil { throw invalid }
            }
            item.alarms = try offsets.map { value in
                guard case let .number(minutes) = value else { throw invalid }
                return EKAlarm(relativeOffset: -minutes * 60)
            }
        } else if args.contains("alert_at") {
            guard let point = try args.temporalTimePoint("alert_at"), !point.isDateOnly, !item.hasRecurrenceRules else { throw invalid }
            item.alarms = [EKAlarm(absoluteDate: point.date)]
        } else if case let .object(fields)? = args.value("place_alert") {
            let place = ChatToolArgumentReader(fields: fields)
            guard let latitude = place.number("latitude"), let longitude = place.number("longitude") else { throw invalid }
            let location = EKStructuredLocation(title: try place.requiredString("name"))
            location.geoLocation = CLLocation(latitude: latitude, longitude: longitude)
            if let radius = place.number("radius") { location.radius = radius }
            let alarm = EKAlarm()
            alarm.structuredLocation = location
            alarm.proximity = place.string("when") == "arrive" ? .enter : .leave
            item.alarms = [alarm]
        }
    }
}
#endif
