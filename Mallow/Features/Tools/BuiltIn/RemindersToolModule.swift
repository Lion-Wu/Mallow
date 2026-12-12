import Foundation

extension ChatToolID {
    static let remindersListReminders = ChatToolID(rawValue: "reminders_list_reminders")
    static let remindersCreateReminder = ChatToolID(rawValue: "reminders_create_reminder")
    static let remindersDeleteReminder = ChatToolID(rawValue: "reminders_delete_reminder")
    static let remindersShowReminders = ChatToolID(rawValue: "reminders_show_reminders")
    static let remindersListLists = ChatToolID(rawValue: "reminders_list_lists")
    static let remindersUpdateReminder = ChatToolID(rawValue: "reminders_update_reminder")
}

enum RemindersToolModule {
    static let group = ChatToolGroup(id: "reminders", title: LocalizedStringResource("TOOLS_REMINDERS", defaultValue: "Reminders"), icon: "checklist")

    static func registrations(services: ChatToolServices) -> [ChatToolRegistration] {
        [
            containerAction(rename: false, services: services),
            containerAction(rename: true, services: services),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .remindersListLists, operationKind: .read, requiresHighRiskAutoExecution: false,
                    description: "Discover all reminder lists, including empty ones, account, default, stable IDs and write access. Use before choosing a destination if uncertain.",
                    parametersSchema: ChatToolFormatting.emptyObjectSchema
                ),
                group: group,
                title: { String(localized: "TOOLS_REMINDERS", defaultValue: "Reminders") },
                execute: { _ in try await services.remindersTool.containers() }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .remindersUpdateReminder, operationKind: .write, requiresHighRiskAutoExecution: true,
                    generalRuleRequirements: [.dateTime],
                    description: "Edit, reschedule, move, complete or reopen an existing reminder. Omitted fields stay unchanged. Use is_completed for completion. Never delete a completed task unless requested. Read the exact target first. Empty notes clears the field. Return the saved record.",
                    parametersSchema: ChatToolFormatting.editSchema(from: remindersCreateReminderDefinition.parametersSchema, event: false)
                ),
                group: group,
                title: { String(localized: "TOOLS_EDIT_REMINDER", defaultValue: "Edit Reminder") },
                targetKey: "reminder_id",
                execute: { try await services.remindersTool.updateReminder(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: remindersListRemindersDefinition,
                group: group,
                title: { NSLocalizedString("TOOLS_REMINDERS_LISTING", value: "Listing Reminders", comment: "Tool activity title") },
                summary: querySummary,
                execute: { try await services.remindersTool.listReminders(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: remindersCreateReminderDefinition,
                group: group,
                title: { NSLocalizedString("TOOLS_REMINDERS_CREATING", value: "Creating Reminder", comment: "Tool activity title") },
                summary: { arguments in
                    ChatToolFormatting.joinedSummary(
                        ChatToolFormatting.quotedTitleSummary(arguments.string("title")),
                        ChatToolFormatting.dueDateTimeSummary(arguments.string("due")),
                        ChatToolFormatting.namedScopeSummary(
                            label: NSLocalizedString("TOOLS_REMINDER_LIST", value: "List", comment: "Tool activity summary label"),
                            value: arguments.string("list_name")
                        ),
                        ChatToolFormatting.prioritySummary(arguments.number("priority"))
                    )
                },
                execute: { try await services.remindersTool.createReminder(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: remindersDeleteReminderDefinition,
                group: group,
                title: { NSLocalizedString("TOOLS_REMINDERS_DELETING", value: "Deleting Reminder", comment: "Tool activity title") },
                targetKey: "reminder_id",
                execute: { try await services.remindersTool.deleteReminder(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: remindersShowRemindersDefinition,
                group: group,
                title: { NSLocalizedString("TOOLS_REMINDERS_SHOWING", value: "Showing Reminders", comment: "Tool activity title") },
                summary: querySummary,
                execute: { try await services.remindersTool.showReminders(arguments: $0) }
            ),
        ]
    }

    private static func containerAction(rename: Bool, services: ChatToolServices) -> ChatToolRegistration {
        var fields = ["name": ChatToolFormatting.stringDescription("New reminder list name.")]
        if rename { fields["list_id"] = ChatToolFormatting.stringDescription("Exact ID from this turn's catalog.") }
        return ChatToolRegistration(
            definition: ChatToolDefinition(
                id: ChatToolID(rawValue: rename ? "reminders_rename_list" : "reminders_create_list"),
                operationKind: .write, requiresHighRiskAutoExecution: true,
                description: rename ? "Rename an existing reminder list after checking its ID in the catalog." :
                    "Create an empty reminder list in the default account only when explicitly requested.",
                parametersSchema: ChatToolFormatting.schemaObject(required: fields.keys.sorted(), properties: fields)
            ),
            group: group,
            title: {
                let verb = rename ? String(localized: "COMMON_ACTION_RENAME", defaultValue: "Rename") : String(localized: "COMMON_ACTION_ADD", defaultValue: "Add")
                return verb + " · " + String(localized: group.title)
            },
            targetKey: rename ? "list_id" : nil,
            summary: { $0.string("name") },
            execute: { try await services.remindersTool.saveContainer($0, rename: rename) }
        )
    }

    private static let querySummary: @Sendable (ChatToolArgumentReader) -> String? = { arguments in
        ChatToolFormatting.joinedSummary(
            ChatToolFormatting.reminderStatusSummary(arguments.string("status")),
            ChatToolFormatting.dueTimeRangeSummary(startRaw: arguments.string("start"), endRaw: arguments.string("end")),
            ChatToolFormatting.namedScopeSummary(
                label: NSLocalizedString("TOOLS_REMINDER_LIST", value: "List", comment: "Tool activity summary label"),
                value: arguments.string("list_name")
            ),
            ChatToolFormatting.keywordsSummary(arguments)
        )
    }

    private static func querySchema(limitDescription: String) -> JSONValue {
        ChatToolFormatting.schemaObject(properties: [
            "status": ChatToolFormatting.enumSchema(
                "Reminder status filter. Defaults to incomplete.",
                values: ["incomplete", "completed", "all"]
            ),
            "start": ChatToolFormatting.temporalDescription(
                ChatToolFormatting.startTimeDescription(defaultsToToday: false),
                acceptsNamedWeekRanges: true
            ),
            "end": ChatToolFormatting.temporalDescription(
                ChatToolFormatting.endTimeDescription,
                acceptsNamedWeekRanges: true
            ),
            "list_name": ChatToolFormatting.stringDescription(ChatToolFormatting.exactNameDescription("reminder list")),
            "keywords": ChatToolFormatting.keywordsDescription("Optional case-insensitive substring keywords matched against title, notes, or list name. Multiple values are OR matched."),
            "list_id": ChatToolFormatting.stringDescription("Exact list id instead of name."),
            "date_field": ChatToolFormatting.enumSchema("Filter and sort by due (default) or actual completion date. For completion history set status=completed.", values: ["due", "completed"]),
            "unscheduled": ChatToolFormatting.boolSchema("Only reminders without a due date. Do not combine with a due range."),
            "limit": ChatToolFormatting.integerSchema(limitDescription)
        ].merging(ChatToolFormatting.pagingFields) { field, _ in field })
    }

    private static var remindersListRemindersDefinition: ChatToolDefinition {
        ChatToolDefinition(
            id: .remindersListReminders,
            operationKind: .read,
            requiresHighRiskAutoExecution: false,
            generalRuleRequirements: [.dateTime],
            description: ChatToolFormatting.toolDescription(
                purpose: "Read reminders, optionally filtered by due-time range.",
                useWhen: [
                    "Use for answering, summarizing, filtering, or checking reminders.",
                    "Returns reminder records without rendering reminder cards in the chat UI."
                ],
                arguments: [ChatToolFormatting.reminderRangeArgument],
                returns: "Reminders with reminder_id, list, status, due time, priority, notes, timezone, count, and truncation flag.",
                afterUse: "Answer from the returned data."
            ),
            parametersSchema: querySchema(limitDescription: "Maximum number of reminders to return. Defaults to 20, maximum 50.")
        )
    }

    private static var remindersCreateReminderDefinition: ChatToolDefinition {
        ChatToolDefinition(
            id: .remindersCreateReminder,
            operationKind: .write,
            requiresHighRiskAutoExecution: false,
            generalRuleRequirements: [.dateTime],
            description: ChatToolFormatting.toolDescription(
                purpose: "Create a reminder. For a timed notification set due and alert_minutes=[0] unless the user requests another alert. For a date without time keep due date-only.",
                useWhen: ["Use only when the user asks to add, create, save, or remind them about a task."],
                returns: "Created reminder id, title, list, due time, timezone, and priority. The app also renders a reminder card.",
                afterUse: "Confirm only on success. Report applied times, repetition and alerts when relevant."
            ),
            parametersSchema: ChatToolFormatting.schemaObject(
                required: ["title"],
                properties: [
                    "title": ChatToolFormatting.stringDescription("Reminder title."),
                    "notes": ChatToolFormatting.stringDescription("Optional notes."),
                    "due": ChatToolFormatting.temporalDescription(ChatToolFormatting.dueTimeDescription),
                    "list_name": ChatToolFormatting.stringDescription("Optional exact reminder list name; omit for the default list."),
                    "priority": ChatToolFormatting.integerSchema("Priority: 0 none, 1 high, 5 medium, 9 low.", minimum: 0, maximum: 9)
                ].merging(ChatToolFormatting.scheduleFields(event: false)) { field, _ in field }
            )
        )
    }

    private static var remindersDeleteReminderDefinition: ChatToolDefinition {
        ChatToolDefinition(
            id: .remindersDeleteReminder,
            operationKind: .write,
            requiresHighRiskAutoExecution: true,
            description: ChatToolFormatting.toolDescription(
                purpose: "Delete one reminder from the device.",
                useWhen: ["Use only when the user asks to delete or remove a reminder."],
                arguments: [
                    "reminder_id is required. Use the exact reminder_id returned by a reminder read or create result; never guess or reconstruct it.",
                    "Always first read the matching reminders. If more than one candidate remains, ask the user which reminder to delete."
                ],
                returns: "Deleted reminder id, title, list, due time, and completion status.",
                afterUse: "Only confirm the exact scope after success."
            ),
            parametersSchema: ChatToolFormatting.schemaObject(
                required: ["reminder_id"],
                properties: [
                    "reminder_id": ChatToolFormatting.stringDescription("Exact reminder identifier returned by a reminder tool result.")
                ]
            )
        )
    }

    private static var remindersShowRemindersDefinition: ChatToolDefinition {
        ChatToolDefinition(
            id: .remindersShowReminders,
            operationKind: .display,
            requiresHighRiskAutoExecution: false,
            generalRuleRequirements: [.dateTime],
            description: ChatToolFormatting.toolDescription(
                purpose: "Display matching reminders as interactive cards in the chat UI.",
                useWhen: [
                    "Use when the user asks to see, show, display, or browse reminders in the app.",
                    "One call returns matching reminder records and renders their cards."
                ],
                arguments: [ChatToolFormatting.reminderRangeArgument],
                returns: "Matching reminder records including reminder_id. The app also renders interactive reminder cards.",
                afterUse: "Keep the final answer brief; do not repeat displayed reminders unless asked."
            ),
            parametersSchema: querySchema(limitDescription: "Maximum number of reminders to show. Defaults to 20, maximum 50.")
        )
    }
}
