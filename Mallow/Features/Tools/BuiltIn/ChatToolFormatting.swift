import Foundation

enum ChatToolFormatting {
    static func joinedSummary(_ parts: String?...) -> String? {
        var output: [String] = []
        var seen = Set<String>()
        for part in parts {
            guard let value = part?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty,
                  seen.insert(value.lowercased()).inserted else { continue }
            output.append(value)
        }
        return output.isEmpty ? nil : output.joined(separator: " · ")
    }

    static func quotedTitleSummary(_ title: String?) -> String? {
        title.map { "“\($0)”" }
    }

    static func namedScopeSummary(label: String, value: String?) -> String? {
        guard let value else { return nil }
        return String(format: NSLocalizedString("COMMON_NAME_VALUE", value: "%@: %@", comment: "Tool activity summary"), label, value)
    }

    static func reminderStatusSummary(_ rawStatus: String?) -> String {
        switch rawStatus?.lowercased() {
        case "completed":
            return NSLocalizedString("TOOLS_REMINDERS_COMPLETED", value: "Completed reminders", comment: "Tool activity summary")
        case "all":
            return NSLocalizedString("TOOLS_REMINDERS_ALL", value: "All reminders", comment: "Tool activity summary")
        case "incomplete", nil:
            return NSLocalizedString("TOOLS_REMINDERS_INCOMPLETE", value: "Incomplete reminders", comment: "Tool activity summary for a query limited to incomplete reminders.")
        default:
            return rawStatus ?? NSLocalizedString("TOOLS_REMINDERS_INCOMPLETE", value: "Incomplete reminders", comment: "Tool activity summary for a query limited to incomplete reminders.")
        }
    }

    static func dueTimeRangeSummary(startRaw: String?, endRaw: String?) -> String? {
        guard startRaw != nil || endRaw != nil,
              let range = temporalRangeSummary(startRaw: startRaw, endRaw: endRaw, defaultToToday: false) else {
            return nil
        }
        return String(format: NSLocalizedString("TOOLS_REMINDER_DUE", value: "Due %@", comment: "Tool activity summary"), range)
    }

    static func calendarTimeRangeSummary(startRaw: String?, endRaw: String?) -> String? {
        guard let range = temporalRangeSummary(startRaw: startRaw, endRaw: endRaw, defaultToToday: true) else {
            return nil
        }
        return String(format: NSLocalizedString("TOOLS_CALENDAR_NAME", value: "Calendar: %@", comment: "Tool activity summary"), range)
    }

    static func keywordsSummary(_ arguments: ChatToolArgumentReader) -> String? {
        let keywords = (try? arguments.stringArray("keywords")) ?? []
        guard !keywords.isEmpty else { return nil }
        return String(
            format: NSLocalizedString("TOOLS_SEARCH_KEYWORDS", value: "Keywords: %@", comment: "Tool activity summary"),
            keywords.joined(separator: ", ")
        )
    }

    static func dueDateTimeSummary(_ rawValue: String?) -> String? {
        guard let rawValue else { return nil }
        return String(format: NSLocalizedString("TOOLS_REMINDER_DUE", value: "Due %@", comment: "Tool activity summary"), dateTimeSummary(rawValue))
    }

    static func prioritySummary(_ value: Double?) -> String? {
        guard let value, value > 0 else { return nil }
        return String(format: NSLocalizedString("TOOLS_REMINDER_PRIORITY", value: "Priority %d", comment: "Tool activity summary"), Int(value))
    }

    static func temporalRangeSummary(
        startRaw: String?,
        endRaw: String?,
        defaultToToday: Bool
    ) -> String? {
        let calendar = Calendar.autoupdatingCurrent
        let fallbackStart = defaultToToday ? calendar.startOfDay(for: Date()) : nil
        let startDate = startRaw.flatMap { try? ChatToolTemporalResolver.date(from: $0) } ?? fallbackStart
        let endDate = endRaw.flatMap { try? ChatToolTemporalResolver.date(from: $0) } ?? startDate

        if let startDate, let endDate {
            return formatDateRange(
                start: startDate,
                end: endDate,
                includeTime: hasExplicitTime(startRaw) || hasExplicitTime(endRaw),
                calendar: calendar
            )
        }
        if let startRaw, let endRaw, startRaw != endRaw {
            return "\(startRaw) - \(endRaw)"
        }
        return startRaw ?? endRaw
    }

    static func dateTimeRangeSummary(startRaw: String?, endRaw: String?) -> String? {
        guard startRaw != nil || endRaw != nil else { return nil }
        let calendar = Calendar.autoupdatingCurrent
        if let startDate = startRaw.flatMap({ ChatToolTemporalResolver.parseDateTime($0) }),
           let endDate = endRaw.flatMap({ ChatToolTemporalResolver.parseDateTime($0) }) {
            return formatDateRange(start: startDate, end: endDate, includeTime: true, calendar: calendar)
        }
        if let startRaw, let endRaw {
            return "\(startRaw) - \(endRaw)"
        }
        return (startRaw ?? endRaw).map(dateTimeSummary)
    }

    static func dateTimeSummary(_ rawValue: String) -> String {
        guard let date = ChatToolTemporalResolver.parseDateTime(rawValue) else { return rawValue }
        return dateTimeText(date)
    }

    private static func formatDateRange(start: Date, end: Date, includeTime: Bool, calendar: Calendar) -> String {
        let startDay = relativeDateText(start, calendar: calendar)
        if includeTime {
            return calendar.isDate(start, inSameDayAs: end)
                ? "\(startDay) \(timeText(start)) - \(timeText(end))"
                : "\(dateTimeText(start)) - \(dateTimeText(end))"
        }
        return calendar.isDate(start, inSameDayAs: end)
            ? startDay
            : "\(startDay) - \(relativeDateText(end, calendar: calendar))"
    }

    private static func hasExplicitTime(_ rawValue: String?) -> Bool {
        guard let value = rawValue?.lowercased() else { return false }
        return value.contains(":") || value.contains("now") || value.contains("hour") || value.contains("minute") || value.contains("second")
    }

    static func relativeDateText(_ date: Date, calendar: Calendar) -> String {
        if calendar.isDateInToday(date) {
            return NSLocalizedString("DATE_TODAY", value: "Today", comment: "Tool activity date")
        }
        if calendar.isDateInTomorrow(date) {
            return NSLocalizedString("DATE_TOMORROW", value: "Tomorrow", comment: "Tool activity date")
        }
        if calendar.isDateInYesterday(date) {
            return NSLocalizedString("DATE_YESTERDAY", value: "Yesterday", comment: "Tool activity date")
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func dateTimeText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    static func timeText(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static var emptyObjectSchema: JSONValue {
        schemaObject()
    }

    static func schemaObject(
        required: [String] = [],
        properties: [String: JSONValue] = [:]
    ) -> JSONValue {
        var schema: [String: JSONValue] = [
            "type": .string("object"),
            "additionalProperties": .bool(false),
            "properties": .object(properties)
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map(JSONValue.string))
        }
        return .object(schema)
    }

    static func stringDescription(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    static func boolSchema(_ description: String) -> JSONValue {
        .object(["type": .string("boolean"), "description": .string(description)])
    }

    static func enumSchema(_ description: String, values: [String]) -> JSONValue {
        .object([
            "type": .string("string"),
            "description": .string(description),
            "enum": .array(values.map(JSONValue.string))
        ])
    }

    static func temporalDescription(_ description: String, acceptsNamedWeekRanges: Bool = false) -> JSONValue {
        var parts = [description, ChatToolTemporalResolver.generalToolRuleReference]
        if acceptsNamedWeekRanges {
            parts.append(ChatToolTemporalResolver.namedWeekRangeRuleReference)
        }
        return stringDescription(parts.joined(separator: " "))
    }

    static func keywordsDescription(_ description: String) -> JSONValue {
        .object([
            "type": .string("array"),
            "description": .string(description),
            "items": .object(["type": .string("string")])
        ])
    }

    static func integerSchema(_ description: String, minimum: Double = 1, maximum: Double = 50) -> JSONValue {
        .object([
            "type": .string("integer"),
            "description": .string(description),
            "minimum": .number(minimum),
            "maximum": .number(maximum)
        ])
    }

    static func numberSchema(_ description: String, minimum: Double, maximum: Double) -> JSONValue {
        .object([
            "type": .string("number"),
            "description": .string(description),
            "minimum": .number(minimum),
            "maximum": .number(maximum)
        ])
    }

    static let reminderRangeArgument =
        "Omit both start and end to include reminders with or without due dates. A due range excludes undated reminders. Use date_field=completed and status=completed for completion history."

    static func startTimeDescription(defaultsToToday: Bool) -> String {
        let defaultText = defaultsToToday ? " Omit only to default to today." : " Omit both boundaries for all dates."
        let limitText = defaultsToToday ? " Calendar queries return at most the first 31 days and set range_truncated when a longer range was requested." : ""
        return "Query window start, inclusive.\(defaultText)\(limitText)"
    }

    static let endTimeDescription =
        "Query window end; start is required when end is present. Omit end to use the full day or week represented by a date-only or week-relative start. A date-only end includes that full local day. Precise-time ranges require both start and end."

    static let eventStartDescription =
        "Event start. For an all-day event, use its local YYYY-MM-DD start date."

    static let eventEndDescription =
        "Event end. For an all-day event, use the exclusive next local YYYY-MM-DD date."

    static let dueTimeDescription = "Optional reminder due time."

    static func exactNameDescription(_ label: String) -> String {
        "Optional exact \(label) name. Omit unless user specified it; do not guess default/primary."
    }

    static func toolDescription(
        purpose: String,
        useWhen: [String],
        arguments: [String] = [],
        returns: String,
        afterUse: String
    ) -> String {
        var sections = [
            "Purpose: \(purpose)",
            "Use when:\n\(bulletList(useWhen))"
        ]
        if !arguments.isEmpty {
            sections.append("Arguments:\n\(bulletList(arguments))")
        }
        sections.append("Returns: \(returns)")
        sections.append("After use: \(afterUse)")
        return sections.joined(separator: "\n")
    }

    static func bulletList(_ values: [String]) -> String {
        values.map { "- \($0)" }.joined(separator: "\n")
    }
}

extension ChatToolFormatting {
    static func itemConfirmation(_ item: [String: JSONValue], arguments: ChatToolArgumentReader, key: String?) throws -> String {
        let row = ChatToolArgumentReader(fields: item)
        var lines = [row.string("title") ?? row.string("name"), row.string("calendar") ?? row.string("list") ?? row.string("account")]
        if let start = row.string("start"), let end = row.string("end") {
            lines.append("\(start) – \(end)")
        } else if let due = row.string("due") {
            lines.append(due)
        }
        if case let .array(rules)? = row.value("rules") {
            for case let .object(rule) in rules {
                let details = ChatToolArgumentReader(fields: rule)
                let frequency: Calendar.Component?
                switch details.string("frequency") {
                case "daily": frequency = .day
                case "weekly": frequency = .weekOfMonth
                case "monthly": frequency = .month
                case "yearly": frequency = .year
                default: frequency = nil
                }
                if let frequency, let interval = details.number("interval") {
                    let formatter = DateComponentsFormatter()
                    formatter.unitsStyle = .full
                    var duration = DateComponents()
                    duration.setValue(Int(interval), for: frequency)
                    lines.append(formatter.string(from: duration))
                }
                lines.append(details.string("until"))
            }
        }
        if row.value("recurring") == .bool(true) {
            if key == "event_id" {
                let future = try arguments.bool("delete_future_events") || arguments.bool("future_events")
                lines.append(future
                    ? String(localized: "TOOLS_FUTURE_EVENTS", defaultValue: "This and all following events")
                    : String(localized: "TOOLS_THIS_EVENT", defaultValue: "Only this event"))
            } else {
                lines.append(String(localized: "TOOLS_REPEATING", defaultValue: "Repeating"))
            }
        }
        let excluded = Set([key ?? "", "future_events", "delete_future_events"])
        for field in arguments.keys.subtracting(excluded).sorted() {
            guard let value = arguments.value(field) else { continue }
            if field == "is_completed", case let .bool(completed) = value {
                lines.append(completed
                    ? String(localized: "TOOLS_REMINDER_STATUS_COMPLETED", defaultValue: "Completed")
                    : String(localized: "TOOLS_REMINDER_STATUS_INCOMPLETE", defaultValue: "Incomplete"))
            } else {
                lines.append("\(field) → \(value.prettyPrintedJSONString)")
            }
        }
        return lines.compactMap { $0 }.joined(separator: "\n")
    }

    static let pagingFields: [String: JSONValue] = [
        "offset": integerSchema("Zero-based offset. Follow next_offset with the same filters until null.", minimum: 0, maximum: 10_000_000)
    ]

    static func scheduleFields(event: Bool) -> [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "recurrence": enumSchema("Replace recurrence only when requested. Use none to remove. Starts on the supplied date.",
                values: ["none", "daily", "weekly", "monthly", "yearly"]),
            "interval": integerSchema("Recurrence interval, default 1.", maximum: 999),
            "weekdays": .object([
                "type": .string("array"), "uniqueItems": .bool(true), "minItems": .number(1), "maxItems": .number(7),
                "description": .string("Weekly recurrence only. Include the start weekday."),
                "items": enumSchema("Weekday", values: ["MO", "TU", "WE", "TH", "FR", "SA", "SU"])
            ]),
            "repeat_count": integerSchema("Total occurrences including the first. Mutually exclusive with repeat_until.", maximum: 10_000),
            "repeat_until": temporalDescription("Last day or instant to repeat, inclusive."),
            "alert_minutes": .object([
                "type": .string("array"), "maxItems": .number(5), "uniqueItems": .bool(true),
                "description": .string("Replace alerts with minutes before start or timed due. 0 means at that time, [] clears. Omit to preserve."),
                "items": integerSchema("Minutes before.", minimum: 0, maximum: 525_600)
            ]),
            "url": stringDescription("Associated HTTP(S) link. Empty clears.")
        ]
        fields[event ? "calendar_id" : "list_id"] = stringDescription("Exact destination ID from the catalog. Use ID or name, never both.")
        if !event {
            fields["alert_at"] = temporalDescription("Replace alerts with an independent, precise, non-repeating notification time. Do not combine with alert_minutes.")
            fields["place_alert"] = schemaObject(required: ["name", "latitude", "longitude", "when"], properties: [
                "name": stringDescription("Place name."),
                "latitude": numberSchema("Latitude.", minimum: -90, maximum: 90),
                "longitude": numberSchema("Longitude.", minimum: -180, maximum: 180),
                "when": enumSchema("Replace alerts with one location alert.", values: ["arrive", "leave"]),
                "radius": integerSchema("Radius in meters.", minimum: 1, maximum: 100_000)
            ])
        }
        return fields
    }

    static func editSchema(from create: JSONValue, event: Bool) -> JSONValue {
        guard case let .object(schema) = create, case var .object(fields)? = schema["properties"] else {
            preconditionFailure("Missing schedule fields")
        }
        let key = event ? "event_id" : "reminder_id"
        fields[key] = stringDescription("Exact ID from this turn's read or create result.")
        if event {
            fields["future_events"] = boolSchema("Also modify following occurrences only if explicitly requested. Default false.")
        } else {
            fields["is_completed"] = boolSchema("True completes the task. False reopens it.")
            fields["clear_due"] = boolSchema("Remove the due date. Cannot be combined with due.")
        }
        return schemaObject(required: [key], properties: fields)
    }
}
