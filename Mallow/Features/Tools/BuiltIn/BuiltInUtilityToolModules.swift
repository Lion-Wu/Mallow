import Foundation

extension ChatToolID {
    static let locationCurrent = ChatToolID(rawValue: "location_get_current_location")
    static let motionDevice = ChatToolID(rawValue: "motion_get_device_motion")
    static let deviceContext = ChatToolID(rawValue: "device_get_context")
    static let clipboardGetText = ChatToolID(rawValue: "clipboard_get_text")
    static let clipboardSetText = ChatToolID(rawValue: "clipboard_set_text")
    static let systemOpenURL = ChatToolID(rawValue: "system_open_url")
    static let systemGetTime = ChatToolID(rawValue: "system_get_time")
    static let javaScriptRun = ChatToolID(rawValue: "javascript_run")
}

enum BuiltInUtilityToolModules {
    private static let locationGroup = ChatToolGroup(id: "location", title: LocalizedStringResource("TOOLS_LOCATION", defaultValue: "Location"), icon: "location")
    private static let motionGroup = ChatToolGroup(id: "motion", title: LocalizedStringResource("TOOLS_MOTION", defaultValue: "Motion"), icon: "gyroscope")
    private static let deviceGroup = ChatToolGroup(id: "deviceContext", title: LocalizedStringResource("TOOLS_DEVICE_CONTEXT", defaultValue: "Device Context"), icon: "desktopcomputer")
    private static let clipboardGroup = ChatToolGroup(id: "clipboard", title: LocalizedStringResource("TOOLS_CLIPBOARD", defaultValue: "Clipboard"), icon: "doc.on.clipboard")
    private static let urlGroup = ChatToolGroup(id: "urlActions", title: LocalizedStringResource("TOOLS_URL_ACTIONS", defaultValue: "URL Actions"), icon: "arrow.up.forward.app")
    private static let timeGroup = ChatToolGroup(id: "time", title: LocalizedStringResource("TOOLS_TIME", defaultValue: "Time"), icon: "clock")
    private static let javaScriptGroup = ChatToolGroup(id: "javaScriptRuntime", title: LocalizedStringResource("TOOLS_JAVASCRIPT_RUNTIME", defaultValue: "JavaScript Runtime"), icon: "curlybraces")

    static func registrations(services: ChatToolServices) -> [ChatToolRegistration] {
        [
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .locationCurrent,
                    operationKind: .read,
                    requiresHighRiskAutoExecution: true,
                    description: ChatToolFormatting.toolDescription(
                        purpose: "Read the device's current foreground location.",
                        useWhen: [
                            "Use when current coordinates, city/address, or location context is needed. This tool does not search for nearby businesses or places.",
                            "May require location permission."
                        ],
                        returns: "Latitude, longitude, accuracy, timestamp/timezone, and a system-resolved place with formatted address, country, province/state, city, district/county, street, postal code, and nearby place names when available.",
                        afterUse: "Use only the needed precision."
                    ),
                    parametersSchema: ChatToolFormatting.emptyObjectSchema
                ),
                group: locationGroup,
                title: { NSLocalizedString("TOOLS_LOCATION_READING", value: "Getting Location", comment: "Tool activity title") },
                execute: { try await services.locationTool.currentLocation(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .motionDevice,
                    operationKind: .read,
                    requiresHighRiskAutoExecution: false,
                    description: ChatToolFormatting.toolDescription(
                        purpose: "Read a short device-motion snapshot.",
                        useWhen: [
                            "Use for device orientation, rotation, gravity direction, or a short motion-state snapshot.",
                            "Keep samples brief."
                        ],
                        returns: "Attitude, rotation rate, gravity, and sample duration.",
                        afterUse: "Treat it as a short sample, not a recording."
                    ),
                    parametersSchema: ChatToolFormatting.schemaObject(properties: [
                        "duration_seconds": ChatToolFormatting.numberSchema("Snapshot duration in seconds. Default 1.0, max 3.0.", minimum: 0.2, maximum: 3.0)
                    ])
                ),
                group: motionGroup,
                title: { NSLocalizedString("TOOLS_MOTION_READING", value: "Reading Motion", comment: "Tool activity title") },
                summary: { arguments in
                    arguments.number("duration_seconds").map {
                        String(format: NSLocalizedString("TOOLS_MOTION_SNAPSHOT_DURATION", value: "%.1fs snapshot", comment: "Tool activity summary"), $0)
                    }
                },
                execute: { try await services.motionTool.deviceMotion(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .deviceContext,
                    operationKind: .read,
                    requiresHighRiskAutoExecution: false,
                    description: ChatToolFormatting.toolDescription(
                        purpose: "Read local device context.",
                        useWhen: [
                            "Use when platform, OS, locale, timezone, battery, or power state affects the answer.",
                            "Do not use for unrelated personal data."
                        ],
                        returns: "Platform, OS version, locale, timezone, low-power state, and device/battery metadata when available.",
                        afterUse: "Use only relevant fields."
                    ),
                    parametersSchema: ChatToolFormatting.emptyObjectSchema
                ),
                group: deviceGroup,
                title: { NSLocalizedString("DEVICE_CHECKING", value: "Checking Device", comment: "Tool activity title") },
                execute: { try await services.deviceTool.deviceContext(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .clipboardGetText,
                    operationKind: .read,
                    requiresHighRiskAutoExecution: true,
                    description: ChatToolFormatting.toolDescription(
                        purpose: "Read current clipboard plain text.",
                        useWhen: [
                            "Use only when the user asks to inspect, use, summarize, transform, or paste clipboard text.",
                            "Treat clipboard text as sensitive."
                        ],
                        returns: "Up to 10000 clipboard characters plus a truncated flag.",
                        afterUse: "Reveal only what the request needs."
                    ),
                    parametersSchema: ChatToolFormatting.emptyObjectSchema
                ),
                group: clipboardGroup,
                title: { NSLocalizedString("TOOLS_CLIPBOARD_READING", value: "Reading Clipboard", comment: "Tool activity title") },
                execute: { try await services.clipboardTool.getText(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .clipboardSetText,
                    operationKind: .write,
                    requiresHighRiskAutoExecution: true,
                    description: ChatToolFormatting.toolDescription(
                        purpose: "Set the system clipboard to plain text.",
                        useWhen: ["Use only when the user asks to copy, replace, or put text on the clipboard."],
                        returns: "Success status and character count.",
                        afterUse: "Briefly confirm update."
                    ),
                    parametersSchema: ChatToolFormatting.schemaObject(
                        required: ["text"],
                        properties: [
                            "text": ChatToolFormatting.stringDescription("Plain text to place on the clipboard. Max 10000 characters.")
                        ]
                    )
                ),
                group: clipboardGroup,
                title: { NSLocalizedString("TOOLS_CLIPBOARD_WRITING", value: "Writing Clipboard", comment: "Tool activity title") },
                summary: { arguments in
                    arguments.string("text").map {
                        String(format: NSLocalizedString("TEXT_CHARACTER_COUNT", value: "Character count: %d", comment: "Tool activity summary"), $0.count)
                    }
                },
                execute: { try await services.clipboardTool.setText(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .systemOpenURL,
                    operationKind: .action,
                    requiresHighRiskAutoExecution: true,
                    description: ChatToolFormatting.toolDescription(
                        purpose: "Open a URL using the system handler.",
                        useWhen: ["Use only when the user asks to open, navigate, email, or map."],
                        returns: "Whether the system accepted the open request.",
                        afterUse: "Briefly confirm destination or failure."
                    ),
                    parametersSchema: ChatToolFormatting.schemaObject(
                        required: ["url"],
                        properties: [
                            "url": ChatToolFormatting.stringDescription("URL to open. Allowed schemes: http, https, mailto, maps.")
                        ]
                    )
                ),
                group: urlGroup,
                title: { NSLocalizedString("TOOLS_URL_OPENING", value: "Opening Link", comment: "Tool activity title") },
                summary: { arguments in
                    guard let rawURL = arguments.string("url") else { return nil }
                    if let url = URL(string: rawURL), let host = url.host, !host.isEmpty {
                        return host
                    }
                    return rawURL
                },
                execute: { try await services.systemActionTool.openURL(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .systemGetTime,
                    operationKind: .read,
                    requiresHighRiskAutoExecution: false,
                    description: ChatToolFormatting.toolDescription(
                        purpose: "Read current device-local and UTC time.",
                        useWhen: [
                            "Use when the user asks for the current date, time, timezone, or a calculation requires an exact current timestamp.",
                            "Refresh in later turns before relying on current-time assumptions."
                        ],
                        returns: "Local/UTC ISO time, local date and clock fields, locale, timezone, and UTC offset.",
                        afterUse: "Use for the next calculation or answer."
                    ),
                    parametersSchema: ChatToolFormatting.emptyObjectSchema
                ),
                group: timeGroup,
                title: { NSLocalizedString("TOOLS_TIME_READING", value: "Reading Current Time", comment: "Tool activity title") },
                execute: { try await services.systemActionTool.currentTime(arguments: $0) }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .javaScriptRun,
                    operationKind: .compute,
                    requiresHighRiskAutoExecution: true,
                    description: ChatToolFormatting.toolDescription(
                        purpose: "Run synchronous JavaScript in an isolated system web-content process.",
                        useWhen: [
                            "Use for calculations, statistics, data transforms, validation, algorithms, or other self-contained computation.",
                            "It cannot read device data or perform device actions. Network, filesystem, native-object, and device APIs are unavailable."
                        ],
                        arguments: [
                            "Standard JavaScript syntax, loops, user-defined functions, and Math are supported. Helpers: sum(values), product(values), mean(values), median(values), stdev(values) for population standard deviation, percentile(values, percent) with percent from 0 to 100, inclusive range(start, end, step?), and round(value, digits?).",
                            "Use console.log/info/warn/error or print(...) for terminal-style output. A final expression is also reported when it can be represented directly.",
                            "code is limited to 256,000 characters; input is limited to a 4,000,000-byte JSON object."
                        ],
                        returns: "Terminal output plus a bounded final value when available, its type, and whether either was truncated.",
                        afterUse: "Use the result; retry with corrected code only if needed."
                    ),
                    parametersSchema: ChatToolFormatting.schemaObject(
                        required: ["code"],
                        properties: [
                            "code": ChatToolFormatting.stringDescription("Synchronous JavaScript source code. Standard statements, loops, functions, arrays/objects, Math, and the documented calculation helpers are supported. Network, filesystem, device/native APIs, dynamic code generation, and asynchronous completion are unavailable. Timeout: 60 seconds."),
                            "input": .object([
                                "type": .string("object"),
                                "description": .string("Optional JSON object available as input.field."),
                                "additionalProperties": .bool(true)
                            ])
                        ]
                    )
                ),
                group: javaScriptGroup,
                title: { NSLocalizedString("TOOLS_CODE_RUNNING", value: "Running Code", comment: "Tool activity title") },
                summary: { arguments in
                    arguments.string("code").map {
                        String(format: NSLocalizedString("TOOLS_JAVASCRIPT_CHARACTER_COUNT", value: "JavaScript · character count: %d", comment: "Tool activity summary"), $0.count)
                    }
                },
                execute: { try await services.javaScriptRuntimeTool.run(arguments: $0) }
            ),
        ]
    }
}
