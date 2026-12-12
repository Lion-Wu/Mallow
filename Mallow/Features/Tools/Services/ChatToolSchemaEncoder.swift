//
//  ChatToolSchemaEncoder.swift
//  Mallow
//
//  Created by Codex on 2026.06.22.
//

import Foundation

enum ChatToolSchemaEncoder {
    static func applyToolSchemas(
        to requestBody: inout [String: Any],
        endpoint: ChatAPIEndpointCandidate,
        definitions: [ChatToolDefinition],
        previousResponseID: String? = nil
    ) {
        guard !definitions.isEmpty else { return }
        applyGeneralToolInstructions(
            to: &requestBody,
            endpoint: endpoint,
            definitions: definitions
        )

        switch endpoint.toolCallingTransport {
        case .openAIResponsesAPI:
            removeOpenAIResponsesJSONMode(from: &requestBody)
            requestBody["tools"] = definitions.map(openAIResponsesTool)
            requestBody["tool_choice"] = "auto"

        case .openAIChatCompletionsAPI:
            requestBody.removeValue(forKey: "response_format")
            requestBody["tools"] = definitions.map(openAIChatCompletionsTool)
            requestBody["tool_choice"] = "auto"
            requestBody["parallel_tool_calls"] = false

        case .anthropicMessagesAPI:
            requestBody["tools"] = definitions.map(anthropicTool)

        case .promptProtocol:
            guard !ChatRequestBodyProviderEncoder.isPreviousResponseContinuation(
                previousResponseID: previousResponseID,
                endpoint: endpoint
            ) else {
                return
            }
            ChatPromptToolProtocol.applyPromptProtocol(
                to: &requestBody,
                definitions: definitions
            )
        }
    }

    private static func removeOpenAIResponsesJSONMode(from requestBody: inout [String: Any]) {
        guard var text = requestBody["text"] as? [String: Any] else { return }
        text.removeValue(forKey: "format")
        if text.isEmpty {
            requestBody.removeValue(forKey: "text")
        } else {
            requestBody["text"] = text
        }
    }

    private static func applyGeneralToolInstructions(
        to requestBody: inout [String: Any],
        endpoint: ChatAPIEndpointCandidate,
        definitions: [ChatToolDefinition]
    ) {
        let instruction = ChatToolDefinitions.generalModelInstructions(for: definitions)
        switch endpoint.toolCallingTransport {
        case .openAIResponsesAPI:
            requestBody["instructions"] = appending(instruction, to: requestBody["instructions"] as? String)

        case .openAIChatCompletionsAPI:
            var messages = requestBody["messages"] as? [[String: Any]] ?? []
            if let developerIndex = messages.firstIndex(where: {
                (($0["role"] as? String) ?? "").lowercased() == "developer"
            }) {
                messages[developerIndex]["content"] = appending(
                    instruction,
                    to: messages[developerIndex]["content"] as? String
                )
            } else {
                messages.insert(["role": "developer", "content": instruction], at: 0)
            }
            requestBody["messages"] = messages

        case .anthropicMessagesAPI:
            requestBody["system"] = appending(instruction, to: requestBody["system"] as? String)

        case .promptProtocol:
            break
        }
    }

    private static func appending(_ instruction: String, to existing: String?) -> String {
        let trimmed = existing?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.contains(instruction) else { return trimmed }
        return trimmed.isEmpty ? instruction : "\(trimmed)\n\n\(instruction)"
    }

    private static func openAIResponsesTool(_ definition: ChatToolDefinition) -> [String: Any] {
        var tool: [String: Any] = [
            "type": "function",
            "name": definition.name,
            "description": definition.description,
            "parameters": definition.parametersSchema.jsonObject
        ]
        // Responses can normalize optional properties to required. Omission is significant for edits.
        if case let .object(schema) = definition.parametersSchema,
           case let .object(fields)? = schema["properties"] {
            let requiredCount: Int
            if case let .array(required)? = schema["required"] { requiredCount = required.count }
            else { requiredCount = 0 }
            if fields.count > requiredCount { tool["strict"] = false }
        }
        return tool
    }

    private static func openAIChatCompletionsTool(_ definition: ChatToolDefinition) -> [String: Any] {
        [
            "type": "function",
            "function": [
                "name": definition.name,
                "description": definition.description,
                "parameters": definition.parametersSchema.jsonObject
            ]
        ]
    }

    private static func anthropicTool(_ definition: ChatToolDefinition) -> [String: Any] {
        [
            "name": definition.name,
            "description": definition.description,
            "input_schema": definition.parametersSchema.jsonObject
        ]
    }
}
