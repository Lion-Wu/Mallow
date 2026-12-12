//
//  ChatToolTypes.swift
//  Mallow
//
//  Created by Codex on 2026.06.22.
//

import Foundation

struct ChatToolID: RawRepresentable, Hashable, Codable, Sendable {
    let rawValue: String

    init(rawValue: String) { self.rawValue = rawValue }

    init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

enum ChatToolOperationKind: String, Codable, Sendable {
    case read
    case write
    case display
    case action
    case compute
}

enum ChatToolGeneralRule: Hashable, Sendable {
    case dateTime
}

struct ChatToolDefinition: Equatable, Sendable {
    let id: ChatToolID
    var name: String { id.rawValue }
    let operationKind: ChatToolOperationKind
    let requiresHighRiskAutoExecution: Bool
    var generalRuleRequirements: Set<ChatToolGeneralRule> = []
    let description: String
    let parametersSchema: JSONValue
}

struct ChatToolCallEnvelope: Equatable, Sendable {
    let callID: String
    var itemID: String? = nil
    let name: String
    let argumentsJSON: String
    let provider: ChatProvider?
}

enum ChatToolResultStatus: String, Codable, Sendable {
    case success
    case denied
    case unsupported
    case invalidArguments = "invalid_arguments"
    case failed
}

struct ChatToolResultEnvelope: Equatable, Sendable {
    let callID: String
    let name: String
    let status: ChatToolResultStatus
    let payload: [String: JSONValue]
    let summary: String
    var presentation: ChatToolPresentation? = nil

    var outputJSONString: String {
        let object: [String: JSONValue] = [
            "tool": .string(name),
            "status": .string(status.rawValue),
            "summary": .string(summary),
            "data": .object(payload)
        ]
        return JSONValue.object(object).compactJSONString
    }
}

enum ChatToolActivityPhase: String, Codable, Sendable {
    case generating
    case requested
    case authorizing
    case running
    case processing
    case succeeded
    case failed
    case denied
    case unsupported
}

extension ChatToolActivityPhase {
    var isPersistentToolTracePhase: Bool {
        switch self {
        case .succeeded, .failed, .denied, .unsupported:
            return true
        case .generating, .requested, .authorizing, .running, .processing:
            return false
        }
    }
}

struct ChatToolActivity: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let toolName: String
    var title: String
    var phase: ChatToolActivityPhase
    var summary: String? = nil
    var authorizationRequest: ChatToolAuthorizationRequest? = nil
    var presentation: ChatToolPresentation? = nil
    var modelRequestPayload: [String: JSONValue]? = nil
    var resultPayload: [String: JSONValue]? = nil
}

struct ChatToolAuthorizationRequest: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let toolName: String
    let title: String
    let operationKind: ChatToolOperationKind
    let argumentsSummary: String
}

struct ChatToolPresentation: Codable, Equatable, Sendable {
    var title: String
    var subtitle: String?
    var items: [ChatToolPresentationItem]
    var kind: ChatToolPresentationKind
}

enum ChatToolPresentationKind: String, Codable, Equatable, Sendable {
    case calendar
    case reminders
    case table
    case barChart
}

struct ChatToolPresentationItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var subtitle: String?
    var detail: String?
    var metadata: [String: String]
}

enum ChatToolActivityScope: String, Codable, Sendable {
    case thinking
    case body
}

struct ChatAssistantSegmentAnchor: Codable, Equatable, Sendable {
    let segmentIndex: Int
    let characterOffset: Int

    init(segmentIndex: Int, characterOffset: Int) {
        self.segmentIndex = max(0, segmentIndex)
        self.characterOffset = max(0, characterOffset)
    }
}

struct ChatToolActivityPlacement: Identifiable, Codable, Equatable, Sendable {
    var id: String { activity.id }
    var activity: ChatToolActivity
    let scope: ChatToolActivityScope
    let offset: Int
    let assistantSegmentAnchor: ChatAssistantSegmentAnchor?

    init(
        activity: ChatToolActivity,
        scope: ChatToolActivityScope,
        offset: Int,
        assistantSegmentAnchor: ChatAssistantSegmentAnchor? = nil
    ) {
        self.activity = activity
        self.scope = scope
        self.offset = max(0, offset)
        self.assistantSegmentAnchor = assistantSegmentAnchor
    }
}

enum ChatToolError: LocalizedError, Equatable {
    case disabled
    case unknownTool(String)
    case invalidArguments(String)
    case denied(String)
    case unsupported(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .disabled:
            return NSLocalizedString("TOOLS_USE_DISABLED", value: "Tool use is disabled.", comment: "Tool-use error")
        case let .unknownTool(name):
            return String(format: NSLocalizedString("TOOLS_UNKNOWN_TOOL", value: "Unknown tool: %@", comment: "Tool-use error"), name)
        case let .invalidArguments(message),
             let .denied(message),
             let .unsupported(message),
             let .failed(message):
            return message
        }
    }

    var resultStatus: ChatToolResultStatus {
        switch self {
        case .disabled, .unknownTool, .failed:
            return .failed
        case .invalidArguments:
            return .invalidArguments
        case .denied:
            return .denied
        case .unsupported:
            return .unsupported
        }
    }
}

extension JSONValue {
    static func normalized(_ value: Any) -> JSONValue {
        switch value {
        case let value as String:
            return .string(value)
        case let value as NSNumber:
            return CFGetTypeID(value) == CFBooleanGetTypeID()
                ? .bool(value.boolValue)
                : .number(value.doubleValue)
        case let value as Bool:
            return .bool(value)
        case let value as Int:
            return .number(Double(value))
        case let value as Double:
            return .number(value)
        case let value as Float:
            return .number(Double(value))
        case let value as [String: Any]:
            return .object(value.mapValues(Self.normalized))
        case let value as [Any]:
            return .array(value.map(Self.normalized))
        case _ as NSNull:
            return .null
        default:
            return .string(String(describing: value))
        }
    }

    var jsonObject: Any {
        switch self {
        case let .string(value):
            return value
        case let .number(value):
            return value
        case let .bool(value):
            return value
        case let .object(value):
            return value.mapValues { $0.jsonObject }
        case let .array(value):
            return value.map { $0.jsonObject }
        case .null:
            return NSNull()
        }
    }

    var compactJSONString: String {
        let object = jsonObject
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }
}
