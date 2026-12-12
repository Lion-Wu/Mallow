import Foundation

extension ChatToolID {
    static let locationSearch = ChatToolID(rawValue: "location_search_places")
    static let locationRoute = ChatToolID(rawValue: "location_route")
    static let composeEmail = ChatToolID(rawValue: "system_compose_email")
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

    private static var coordinateSchema: JSONValue {
        ChatToolFormatting.schemaObject(required: ["latitude", "longitude"], properties: [
            "latitude": ChatToolFormatting.numberSchema("Latitude.", minimum: -90, maximum: 90),
            "longitude": ChatToolFormatting.numberSchema("Longitude.", minimum: -180, maximum: 180)
        ])
    }

    static func registrations(services: ChatToolServices) -> [ChatToolRegistration] {
        var tools = [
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
                    id: .locationSearch, operationKind: .read, requiresHighRiskAutoExecution: true,
                    description: "Find places or geocode an address with Apple Maps. For nearby searches provide a center from an authorized location result. Results include coordinates, address and optional distance. Do not guess a match.",
                    parametersSchema: ChatToolFormatting.schemaObject(required: ["query"], properties: [
                        "query": ChatToolFormatting.stringDescription("Place, category, business or address with city if known."),
                        "center": coordinateSchema,
                        "radius_m": ChatToolFormatting.integerSchema("Optional search bias in meters around center.", minimum: 100, maximum: 100_000),
                        "limit": ChatToolFormatting.integerSchema("Maximum results. Default 5.", maximum: 20)
                    ])
                ),
                group: locationGroup,
                title: { String(localized: "TOOLS_PLACES", defaultValue: "Search Places") },
                summary: { $0.string("query") },
                execute: { try await MapsTool.search($0) }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .locationRoute, operationKind: .read, requiresHighRiskAutoExecution: true,
                    description: "Measure straight-line distance or estimate driving/walking routes via Apple Maps. Use resolved coordinates. Returns meters and, for routes, estimated seconds and a Maps link. Does not open navigation.",
                    parametersSchema: ChatToolFormatting.schemaObject(required: ["from", "to", "mode"], properties: [
                        "from": coordinateSchema, "to": coordinateSchema,
                        "mode": ChatToolFormatting.enumSchema("Requested transport.", values: ["driving", "walking", "straight"])
                    ])
                ),
                group: locationGroup,
                title: { String(localized: "TOOLS_ROUTE", defaultValue: "Route") },
                summary: { $0.string("mode") },
                execute: { try await MapsTool.route($0) }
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
                        returns: "Attitude in radians, rotation in rad/s, gravity and user acceleration in g, sample count and peak acceleration.",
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
                        returns: "Platform, OS, locale, timezone, low power, thermal state, active processors, and device, display and battery data where available.",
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
                        purpose: "Inspect clipboard types, read text or recognize text in an image locally.",
                        useWhen: [
                            "Use only when the user asks to inspect, use, summarize, transform, or paste clipboard text.",
                            "Treat clipboard text as sensitive."
                        ],
                        returns: "Up to 10000 clipboard characters plus a truncated flag.",
                        afterUse: "Reveal only what the request needs."
                    ),
                    parametersSchema: ChatToolFormatting.schemaObject(properties: [
                        "offset": ChatToolFormatting.integerSchema("Text character offset for the next page.", minimum: 0, maximum: 10_000_000),
                        "version": ChatToolFormatting.integerSchema("Required on subsequent pages. Use returned clipboard version.", minimum: 0, maximum: 9_000_000_000),
                        "mode": ChatToolFormatting.enumSchema("Default text. Use formats for types only or image_text for local OCR of a copied image.", values: ["text", "formats", "image_text"])
                    ])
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
                        purpose: "Copy plain text, a link or rich text to the clipboard.",
                        useWhen: ["Use only when the user asks to copy, replace, or put text on the clipboard."],
                        returns: "Success status and character count.",
                        afterUse: "Briefly confirm update."
                    ),
                    parametersSchema: ChatToolFormatting.schemaObject(
                        required: ["text"],
                        properties: [
                            "text": ChatToolFormatting.stringDescription("Text to place on the clipboard. Max 10000 characters."),
                            "format": ChatToolFormatting.enumSchema("Default text. Use url only for HTTP(S) links, markdown for rich text.", values: ["text", "url", "markdown"])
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
                        useWhen: ["Use only when the user asks to open a link or navigate. For mail prefer the draft action. Opening a link never confirms a downstream action."],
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
                    id: .composeEmail, operationKind: .action, requiresHighRiskAutoExecution: true,
                    description: "Open one draft in the mail app for user review. Never sends mail. Only use on explicit request with a known recipient.",
                    parametersSchema: ChatToolFormatting.schemaObject(required: ["recipient"], properties: [
                        "recipient": ChatToolFormatting.stringDescription("One email address."),
                        "subject": ChatToolFormatting.stringDescription("Subject line."),
                        "body": ChatToolFormatting.stringDescription("Plain text draft.")
                    ])
                ),
                group: urlGroup,
                title: { String(localized: "TOOLS_EMAIL", defaultValue: "Draft Email") },
                summary: { $0.string("recipient") },
                execute: { args in
                    let url = try DefaultSystemActionTool.mailURL(args)
                    return try await services.systemActionTool.openURL(arguments: .init(fields: ["url": .string(url.absoluteString)]))
                }
            ),
            ChatToolRegistration(
                definition: ChatToolDefinition(
                    id: .systemGetTime,
                    operationKind: .read,
                    requiresHighRiskAutoExecution: false,
                    description: ChatToolFormatting.toolDescription(
                        purpose: "Read current time or convert an instant, add days, and return local and UTC time in the selected zone.",
                        useWhen: [
                            "Use when the user asks for the current date, time, timezone, or a calculation requires an exact current timestamp.",
                            "Refresh in later turns before relying on current-time assumptions."
                        ],
                        returns: "Local/UTC ISO time, local date and clock fields, locale, timezone, and UTC offset.",
                        afterUse: "Use for the next calculation or answer."
                    ),
                    parametersSchema: ChatToolFormatting.schemaObject(properties: [
                        "timezone": ChatToolFormatting.stringDescription("IANA destination time zone. Omit for device local."),
                        "instant": ChatToolFormatting.stringDescription("ISO timestamp with UTC offset to convert. Omit for now."),
                        "days": ChatToolFormatting.integerSchema("Calendar days to add, negative to subtract.", minimum: -10000, maximum: 10000),
                        "weekdays_only": ChatToolFormatting.boolSchema("Count Monday through Friday only, without holiday adjustments.")
                    ])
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
                            "Use synchronous strict-mode JavaScript. Declare locals with const or let. Read the optional input object as input. Loops, functions, and Math are supported. Helpers: sum(values), product(values), mean(values), median(values), stdev(values) for population standard deviation, percentile(values, percent) with percent from 0 to 100, inclusive range(start, end, step?), and round(value, digits?).",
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
                            "display": ChatToolFormatting.enumSchema("Optional chat visualization for a complete final array of 1–50 flat objects with identical keys. table: up to 8 columns. bar: exactly {label: unique string, value: number} per row.", values: ["table", "bar"]),
                            "title": ChatToolFormatting.stringDescription("Optional chart or table title with units."),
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
        #if !os(iOS) && !os(visionOS)
        tools.removeAll { $0.definition.id == .motionDevice }
        #else
        if !CoreMotionTool.isAvailable { tools.removeAll { $0.definition.id == .motionDevice } }
        #endif
        return tools
    }
}
