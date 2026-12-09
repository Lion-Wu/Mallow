//
//  LMStudioStreamingModels.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation

/// LM Studio REST API stream event model (`/api/v1/chat`).
struct LMStudioChatStreamEvent: Decodable {
    let type: String?
    let content: String?
    let delta: String?
    let text: String?
    let output_text: String?
    let tool: String?
    let output: String?
    let reason: String?
    let metadata: LMStudioChatStreamToolFailureMetadata?
    let response_id: String?
    let error: LMStudioChatStreamErrorPayload?
    let result: LMStudioChatStreamResult?
    let response: LMStudioChatStreamCompletedResponse?

    private enum CodingKeys: String, CodingKey {
        case type, content, delta, text, output_text, tool, output, reason, metadata, response_id, error, result, response
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        type = Self.decodeLooseText(from: container, forKey: .type)
        content = Self.decodeLooseText(from: container, forKey: .content)
        delta = Self.decodeLooseText(from: container, forKey: .delta)
        text = Self.decodeLooseText(from: container, forKey: .text)
        output_text = Self.decodeLooseText(from: container, forKey: .output_text)
        tool = Self.decodeLooseText(from: container, forKey: .tool)
        output = Self.decodeLooseText(from: container, forKey: .output)
        reason = Self.decodeLooseText(from: container, forKey: .reason)
        response_id = Self.decodeLooseText(from: container, forKey: .response_id)

        metadata = try? container.decodeIfPresent(LMStudioChatStreamToolFailureMetadata.self, forKey: .metadata)
        error = try? container.decodeIfPresent(LMStudioChatStreamErrorPayload.self, forKey: .error)
        result = try? container.decodeIfPresent(LMStudioChatStreamResult.self, forKey: .result)
        response = try? container.decodeIfPresent(LMStudioChatStreamCompletedResponse.self, forKey: .response)
    }

    private static func decodeLooseText(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> String? {
        if let direct = try? container.decodeIfPresent(String.self, forKey: key) {
            return direct
        }
        if let fallback = try? container.decodeIfPresent(JSONValue.self, forKey: key) {
            let flattened = fallback.flattenedText(preferredKeys: ["content", "text", "delta", "output_text", "message", "value"])
            return flattened.isEmpty ? nil : flattened
        }
        return nil
    }
}

struct LMStudioChatStreamErrorPayload: Decodable {
    let type: String?
    let message: String?
    let code: String?
    let param: String?

    private enum CodingKeys: String, CodingKey {
        case type, message, code, param
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try? container.decodeIfPresent(String.self, forKey: .type)
        message = try? container.decodeIfPresent(String.self, forKey: .message)
        param = try? container.decodeIfPresent(String.self, forKey: .param)
        if let text = try? container.decodeIfPresent(String.self, forKey: .code) {
            code = text
        } else if let number = try? container.decodeIfPresent(Int.self, forKey: .code) {
            code = String(number)
        } else {
            code = nil
        }
    }

    var retryableStatusCode: Int? {
        if let code,
           let statusCode = Int(code.trimmingCharacters(in: .whitespacesAndNewlines)),
           NetworkRetryability.shouldRetry(statusCode: statusCode) {
            return statusCode
        }
        return ChatStreamErrorRetryClassifier.statusCode(for: [code, type])
    }
}

struct LMStudioChatStreamToolFailureMetadata: Decodable {
    let type: String?
    let tool_name: String?
}

struct LMStudioChatStreamResult: Decodable {
    let output: [LMStudioChatStreamOutputItem]?
    let response_id: String?
    let model_instance_id: String?

    var primaryMessageText: String { output?.primaryMessageText ?? "" }
    var reasoningText: String { output?.reasoningText ?? "" }
}

struct LMStudioChatStreamCompletedResponse: Decodable {
    let output: [LMStudioChatStreamOutputItem]?
    let output_text: String?
    let content: String?
    let text: String?
    let response_id: String?

    var primaryMessageText: String {
        for candidate in [output_text, text, content] {
            if let candidate, !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return candidate
            }
        }
        return output?.primaryMessageText ?? ""
    }

    var reasoningText: String { output?.reasoningText ?? "" }
}

private extension Array where Element == LMStudioChatStreamOutputItem {
    var primaryMessageText: String {
        for item in self {
            let normalizedType = item.normalizedType
            if normalizedType == "reasoning" || normalizedType == "tool_call" || normalizedType == "invalid_tool_call" {
                continue
            }
            let text = item.contentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                return text
            }
        }
        return ""
    }

    var reasoningText: String {
        filter { $0.normalizedType == "reasoning" }
            .map(\.contentText)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct LMStudioChatStreamOutputItem: Decodable {
    let type: String?
    let contentText: String

    var normalizedType: String {
        type?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
    }

    private enum CodingKeys: String, CodingKey {
        case type, content, text, value, message
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type)

        if let directText = try? container.decode(String.self, forKey: .content) {
            contentText = directText
            return
        }
        if let singlePart = try? container.decode(LMStudioChatStreamOutputContent.self, forKey: .content),
           let text = singlePart.primaryText {
            contentText = text
            return
        }
        if let parts = try? container.decode([LMStudioChatStreamOutputContent].self, forKey: .content) {
            contentText = parts.compactMap(\.primaryText).joined()
            return
        }
        if let fallback = try? container.decode(JSONValue.self, forKey: .content) {
            contentText = fallback.flattenedText(preferredKeys: ["text", "content"])
            return
        }
        if let directText = try? container.decode(String.self, forKey: .text) {
            contentText = directText
            return
        }
        if let directValue = try? container.decode(String.self, forKey: .value) {
            contentText = directValue
            return
        }
        if let fallback = try? container.decode(JSONValue.self, forKey: .message) {
            contentText = fallback.flattenedText(preferredKeys: ["text", "content"])
            return
        }

        contentText = ""
    }
}

struct LMStudioChatStreamOutputContent: Decodable {
    let type: String?
    let text: String?
    let content: String?
    let value: String?

    var primaryText: String? {
        [text, content, value]
            .compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
