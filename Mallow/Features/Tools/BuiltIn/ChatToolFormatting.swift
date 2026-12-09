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
        "Omit both start and end to include reminders with or without due dates. Supplying a time range excludes reminders without a due date."

    static func startTimeDescription(defaultsToToday: Bool) -> String {
        let defaultText = defaultsToToday ? " Omit only to default to today." : " Omit for an unbounded lower end."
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
