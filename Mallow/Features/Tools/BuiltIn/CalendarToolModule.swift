import Foundation

extension ChatToolID {
    static let calendarListEvents = ChatToolID(rawValue: "calendar_list_events")
    static let calendarCreateEvent = ChatToolID(rawValue: "calendar_create_event")
    static let calendarDeleteEvent = ChatToolID(rawValue: "calendar_delete_event")
    static let calendarShowEvents = ChatToolID(rawValue: "calendar_show_events")
    static let calendarListCalendars = ChatToolID(rawValue: "calendar_list_calendars")
    static let calendarUpdateEvent = ChatToolID(rawValue: "calendar_update_event")
}

enum CalendarToolModule {
    static let group = ChatToolGroup(id: "calendar", title: LocalizedStringResource("TOOLS_CALENDAR", defaultValue: "Calendar"), icon: "calendar")

    static func registrations(services: ChatToolServices) -> [ChatToolRegistration] {
        [
            containerAction(rename: false, services: services),
            containerAction(rename: true, services: services),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .calendarListCalendars, operationKind: .read, requiresHighRiskAutoExecution: false,
                    description: "Discover all calendars, including empty ones, account, default, stable IDs and write access. Use before choosing a destination if uncertain.",
                    parametersSchema: ChatToolFormatting.emptyObjectSchema
                ),
                group: group,
                title: { String(localized: "TOOLS_CALENDAR", defaultValue: "Calendar") },
                execute: { _ in try await services.calendarTool.containers() }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .calendarUpdateEvent, operationKind: .write, requiresHighRiskAutoExecution: true,
                    generalRuleRequirements: [.dateTime],
                    description: "Move or edit an event in place. Omitted fields stay unchanged. A changed start alone preserves duration. To change a repeating rule use future_events=true with explicit user consent. Read the exact target first. Empty notes or location clears the field. Return the saved record.",
                    parametersSchema: ChatToolFormatting.editSchema(from: calendarCreateEventDefinition.parametersSchema, event: true)
                ),
                group: group,
                title: { String(localized: "TOOLS_EDIT_EVENT", defaultValue: "Edit Event") },
                targetKey: "event_id",
                execute: { try await services.calendarTool.updateEvent(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: calendarListEventsDefinition,
                group: group,
                title: { NSLocalizedString("TOOLS_CALENDAR_LISTING", value: "Listing Calendar Events", comment: "Tool activity title") },
                summary: querySummary,
                execute: { try await services.calendarTool.listEvents(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: calendarCreateEventDefinition,
                group: group,
                title: { NSLocalizedString("TOOLS_CALENDAR_CREATING", value: "Creating Calendar Event", comment: "Tool activity title") },
                summary: { arguments in
                    ChatToolFormatting.joinedSummary(
                        ChatToolFormatting.quotedTitleSummary(arguments.string("title")),
                        ChatToolFormatting.dateTimeRangeSummary(startRaw: arguments.string("start"), endRaw: arguments.string("end")),
                        ChatToolFormatting.namedScopeSummary(
                            label: NSLocalizedString("TOOLS_CALENDAR", value: "Calendar", comment: "Tool activity summary label"),
                            value: arguments.string("calendar_name")
                        )
                    )
                },
                execute: { try await services.calendarTool.createEvent(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: calendarDeleteEventDefinition,
                group: group,
                title: { NSLocalizedString("TOOLS_CALENDAR_DELETING", value: "Deleting Calendar Event", comment: "Tool activity title") },
                targetKey: "event_id",
                execute: { try await services.calendarTool.deleteEvent(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: calendarShowEventsDefinition,
                group: group,
                title: { NSLocalizedString("TOOLS_CALENDAR_SHOWING", value: "Showing Calendar Events", comment: "Tool activity title") },
                summary: querySummary,
                execute: { try await services.calendarTool.showEvents(arguments: $0) }
            ),
        ]
    }

    private static func containerAction(rename: Bool, services: ChatToolServices) -> ChatToolRegistration {
        var fields = ["name": ChatToolFormatting.stringDescription("New calendar name.")]
        if rename { fields["calendar_id"] = ChatToolFormatting.stringDescription("Exact ID from this turn's catalog.") }
        return ChatToolRegistration(
            definition: ChatToolDefinition(
                id: ChatToolID(rawValue: rename ? "calendar_rename_calendar" : "calendar_create_calendar"),
                operationKind: .write, requiresHighRiskAutoExecution: true,
                description: rename ? "Rename an existing calendar after checking its ID in the catalog." :
                    "Create an empty calendar in the default account only when explicitly requested.",
                parametersSchema: ChatToolFormatting.schemaObject(required: fields.keys.sorted(), properties: fields)
            ),
            group: group,
            title: {
                let verb = rename ? String(localized: "COMMON_ACTION_RENAME", defaultValue: "Rename") : String(localized: "COMMON_ACTION_ADD", defaultValue: "Add")
                return verb + " · " + String(localized: group.title)
            },
            targetKey: rename ? "calendar_id" : nil,
            summary: { $0.string("name") },
            execute: { try await services.calendarTool.saveContainer($0, rename: rename) }
        )
    }

    private static let querySummary: @Sendable (ChatToolArgumentReader) -> String? = { arguments in
        ChatToolFormatting.joinedSummary(
            ChatToolFormatting.calendarTimeRangeSummary(startRaw: arguments.string("start"), endRaw: arguments.string("end")),
            ChatToolFormatting.namedScopeSummary(
                label: NSLocalizedString("TOOLS_CALENDAR", value: "Calendar", comment: "Tool activity summary label"),
                value: arguments.string("calendar_name")
            ),
            ChatToolFormatting.keywordsSummary(arguments)
        )
    }

    private static func querySchema(limitDescription: String, availability: Bool = false) -> JSONValue {
        var fields: [String: JSONValue] = [
            "start": ChatToolFormatting.temporalDescription(
                ChatToolFormatting.startTimeDescription(defaultsToToday: true),
                acceptsNamedWeekRanges: true
            ),
            "end": ChatToolFormatting.temporalDescription(
                ChatToolFormatting.endTimeDescription,
                acceptsNamedWeekRanges: true
            ),
            "calendar_name": ChatToolFormatting.stringDescription(ChatToolFormatting.exactNameDescription("calendar")),
            "keywords": ChatToolFormatting.keywordsDescription("Optional case-insensitive substring keywords matched against title, location, notes, or calendar name. Multiple values are OR matched."),
            "free_minutes": ChatToolFormatting.integerSchema("Only for availability checks. Return free intervals of at least this length instead of records. Use a precise window up to 31 days without keywords.", maximum: 44640),
            "calendar_id": ChatToolFormatting.stringDescription("Exact calendar id instead of name."),
            "limit": ChatToolFormatting.integerSchema(limitDescription)
        ]
        if !availability { fields.removeValue(forKey: "free_minutes") }
        return ChatToolFormatting.schemaObject(properties: fields.merging(ChatToolFormatting.pagingFields) { field, _ in field })
    }

    private static var calendarListEventsDefinition: ChatToolDefinition {
        ChatToolDefinition(
            id: .calendarListEvents,
            operationKind: .read,
            requiresHighRiskAutoExecution: false,
            generalRuleRequirements: [.dateTime],
            description: ChatToolFormatting.toolDescription(
                purpose: "Read calendar events or find free intervals. Each occurrence has its own event_id. Respect range_truncated and next_offset.",
                useWhen: [
                    "Use for answering, summarizing, comparing, or filtering events.",
                    "Returns event records without rendering event cards in the chat UI."
                ],
                returns: "Events with event_id, local/UTC times, timezone, calendar, location, notes, count, and truncation flags.",
                afterUse: "Answer from the returned data."
            ),
            parametersSchema: querySchema(limitDescription: "Maximum number of events to return. Defaults to 20, maximum 50.", availability: true)
        )
    }

    private static var calendarCreateEventDefinition: ChatToolDefinition {
        ChatToolDefinition(
            id: .calendarCreateEvent,
            operationKind: .write,
            requiresHighRiskAutoExecution: false,
            generalRuleRequirements: [.dateTime],
            description: ChatToolFormatting.toolDescription(
                purpose: "Create a calendar event on the device.",
                useWhen: ["Use only when the user asks to add, create, schedule, or save an event."],
                returns: "Created event id, title, calendar, local/UTC times, timezone, and all-day status. The app also renders an event card.",
                afterUse: "Confirm only on success. Report applied times, repetition and alerts when relevant."
            ),
            parametersSchema: ChatToolFormatting.schemaObject(
                required: ["title", "start", "end"],
                properties: [
                    "title": ChatToolFormatting.stringDescription("Event title."),
                    "start": ChatToolFormatting.temporalDescription(ChatToolFormatting.eventStartDescription),
                    "end": ChatToolFormatting.temporalDescription(ChatToolFormatting.eventEndDescription),
                    "calendar_name": ChatToolFormatting.stringDescription("Optional exact calendar name; omit for the default calendar."),
                    "location": ChatToolFormatting.stringDescription("Optional event location."),
                    "notes": ChatToolFormatting.stringDescription("Optional event notes."),
                    "is_all_day": ChatToolFormatting.boolSchema("Whether this is an all-day event. Defaults to false.")
                ].merging(ChatToolFormatting.scheduleFields(event: true)) { field, _ in field }
            )
        )
    }

    private static var calendarDeleteEventDefinition: ChatToolDefinition {
        ChatToolDefinition(
            id: .calendarDeleteEvent,
            operationKind: .write,
            requiresHighRiskAutoExecution: true,
            description: ChatToolFormatting.toolDescription(
                purpose: "Delete one calendar event from the device.",
                useWhen: ["Use only when the user asks to delete or remove a calendar event."],
                arguments: [
                    "event_id is required. Use the exact event_id returned by a calendar read or create result; never guess or reconstruct it.",
                    "Always first read the matching events. If more than one candidate remains, ask the user which event to delete.",
                    "Set delete_future_events to true only when the user explicitly asks to remove this occurrence and following occurrences of a recurring event. It defaults to false."
                ],
                returns: "Deleted event id, title, calendar, start/end times, and whether future recurring events were deleted.",
                afterUse: "Only confirm the exact scope after success."
            ),
            parametersSchema: ChatToolFormatting.schemaObject(
                required: ["event_id"],
                properties: [
                    "event_id": ChatToolFormatting.stringDescription("Exact event identifier returned by a calendar tool result."),
                    "delete_future_events": ChatToolFormatting.boolSchema("For a recurring event, also delete following occurrences. Defaults to false.")
                ]
            )
        )
    }

    private static var calendarShowEventsDefinition: ChatToolDefinition {
        ChatToolDefinition(
            id: .calendarShowEvents,
            operationKind: .display,
            requiresHighRiskAutoExecution: false,
            generalRuleRequirements: [.dateTime],
            description: ChatToolFormatting.toolDescription(
                purpose: "Display matching calendar events as interactive cards in the chat UI.",
                useWhen: [
                    "Use when the user asks to see, show, display, or browse calendar events in the app.",
                    "One call returns matching event records and renders their cards."
                ],
                returns: "Matching event records including event_id. The app also renders interactive event cards.",
                afterUse: "Keep the final answer brief; do not repeat displayed events unless asked."
            ),
            parametersSchema: querySchema(limitDescription: "Maximum number of events to show. Defaults to 20, maximum 50.")
        )
    }
}
