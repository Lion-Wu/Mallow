import Foundation

protocol ChatToolExecuting: Sendable {
    func execute(_ call: ChatToolCallEnvelope, context: ChatToolExecutionContext) async -> ChatToolResultEnvelope
    func prepareTools(settings: ToolUseSettings) async throws -> ChatToolRegistry
}

struct ChatToolExecutor: ChatToolExecuting {
    private let registry: ChatToolRegistry

    init(registry: ChatToolRegistry = .builtIn) {
        self.registry = registry
    }

    func prepareTools(settings: ToolUseSettings) async throws -> ChatToolRegistry {
        try ChatToolCatalog.prepareBuiltIn(settings: settings, registry: registry)
    }

    func execute(_ call: ChatToolCallEnvelope, context: ChatToolExecutionContext) async -> ChatToolResultEnvelope {
        do {
            try Task.checkCancellation()
            guard let registration = context.registry.registration(named: call.name) else {
                throw ChatToolError.unknownTool(call.name)
            }
            let settings = await context.currentSettings()
            guard settings.isEnabled, registration.isEnabled(settings) else { throw ChatToolError.disabled }
            var reader = try ChatToolArgumentReader(argumentsJSON: call.argumentsJSON)
            try ChatToolSchemaValidator.validate(reader.argumentsValue, against: registration.definition.parametersSchema)
            let key = registration.targetKey
            let isWrite = [.action, .write].contains(registration.definition.operationKind)
            let signature = isWrite ? call.name + ":" + reader.argumentsValue.compactJSONString : ""
            if isWrite { try await context.session.checkWrite(signature) }
            if let key {
                let item = try await context.session.item(key: key, id: reader.requiredString(key))
                let capability = key == "calendar_id" || key == "list_id" ? "can_rename" : "writable"
                guard item[capability] != .bool(false) else { throw ChatToolError.unsupported(String(localized: "TOOLS_ACCESS_READ_ONLY", defaultValue: "Read Only")) }
                reader.verifiedItem = item
            }
            let decision = ChatToolAuthorizationPolicy.decision(for: registration.definition, settings: settings)
            var approved = false
            switch decision {
            case .allow: break
            case .ask:
                approved = await context.authorize(ChatToolAuthorizationRequest(
                    id: UUID().uuidString, toolName: call.name, title: registration.title(),
                    operationKind: registration.definition.operationKind,
                    argumentsSummary: try reader.verifiedItem.map {
                        try ChatToolFormatting.itemConfirmation($0, arguments: reader, key: key)
                    } ?? call.argumentsJSON
                ))
                guard approved else {
                    if isWrite { await context.session.recordWrite(signature) }
                    throw ChatToolError.denied(String(localized: "TOOLS_CALL_DENIED", defaultValue: "Tool call was denied by the user."))
                }
            }
            try Task.checkCancellation()
            let current = await context.currentSettings()
            guard current.isEnabled, registration.isEnabled(current) else { throw ChatToolError.disabled }
            if !approved, ChatToolAuthorizationPolicy.decision(for: registration.definition, settings: current) != .allow {
                throw ChatToolError.denied(String(localized: "TOOLS_CALL_DENIED", defaultValue: "Tool call was denied by the user."))
            }
            await context.willExecute()
            try Task.checkCancellation()
            let result = try await registration.execute(reader)
            if result.status == .success {
                if isWrite { await context.session.recordWrite(signature) }
                if registration.group == CalendarToolModule.group || registration.group == RemindersToolModule.group {
                    await context.session.capture(result.payload)
                }
            }
            return ChatToolResultEnvelope(
                callID: call.callID, name: call.name, status: result.status,
                payload: result.payload, summary: result.summary, presentation: result.presentation
            )
        } catch let error as ChatToolError {
            return failureResult(for: call, error: error)
        } catch is CancellationError {
            return failureResult(for: call, error: .failed(String(localized: "COMMON_STATUS_CANCELLED", defaultValue: "Cancelled.")))
        } catch {
            return failureResult(for: call, error: .failed(error.localizedDescription))
        }
    }

    private func failureResult(for call: ChatToolCallEnvelope, error: ChatToolError) -> ChatToolResultEnvelope {
        ChatToolResultEnvelope(
            callID: call.callID, name: call.name, status: error.resultStatus,
            payload: ["error": .string(error.localizedDescription)], summary: error.localizedDescription
        )
    }
}

struct ChatToolExecutionPayload: Equatable, Sendable {
    let payload: [String: JSONValue]
    let summary: String
    var presentation: ChatToolPresentation? = nil
    var status: ChatToolResultStatus = .success
}

// A fresh session belongs to one user request, including all provider continuations.
actor ChatToolSession {
    private var writes = Set<String>()
    private var items: [String: [String: JSONValue]] = [:]

    func checkWrite(_ signature: String) throws {
        guard !writes.contains(signature) else {
            throw ChatToolError.denied(String(localized: "TOOLS_DUPLICATE_ACTION", defaultValue: "This action was already handled."))
        }
    }

    func recordWrite(_ signature: String) { writes.insert(signature) }

    func capture(_ payload: [String: JSONValue]) {
        for (collection, key) in [("calendars", "calendar_id"), ("lists", "list_id")] {
            if case let .array(rows)? = payload[collection] {
                for case let .object(row) in rows { capture(row, key: key) }
            }
        }
        for (collection, key) in [("events", "event_id"), ("reminders", "reminder_id")] {
            if case let .array(rows)? = payload[collection] {
                for case let .object(row) in rows { capture(row, key: key) }
            } else {
                capture(payload, key: key)
            }
        }
    }

    private func capture(_ row: [String: JSONValue], key: String) {
        guard case let .string(id)? = row[key], !id.isEmpty else { return }
        items[key + id] = row["deleted"] == .bool(true) ? nil : row
    }

    func item(key: String, id: String) throws -> [String: JSONValue] {
        guard let item = items[key + id] else { throw ChatToolError.staleItem }
        return item
    }
}

extension ChatToolError {
    static var staleItem: ChatToolError {
        .invalidArguments(String(localized: "TOOLS_READ_AGAIN", defaultValue: "Read the item again before making changes."))
    }
}
