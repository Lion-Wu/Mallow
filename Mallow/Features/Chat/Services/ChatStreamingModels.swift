//
//  ChatModel.swift
//  Mallow
//
//  Created by Lion Wu on 2024/1/8.
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Streaming Chunk Models

struct ChatCompletionChunk: Decodable {
    var id: String?
    var object: String?
    var created: Int?
    var model: String?
    var choices: [Choice]?
}

struct Choice: Decodable {
    var index: Int?
    var finish_reason: String?
    var delta: Delta?
}

struct ChatResponseMetadata: Sendable, Equatable {
    var generationRound: ChatGenerationRound?
    var providerResponseID: String?
    var continuationSeed: ChatContinuationSeed?
    var requestUsedPreviousResponseID: Bool?
    var requestPreviousResponseID: String?
    var finishReason: String?

    static let empty = ChatResponseMetadata()

    var hasAnyValue: Bool {
        generationRound != nil ||
        providerResponseID != nil ||
        continuationSeed != nil ||
        requestUsedPreviousResponseID != nil ||
        requestPreviousResponseID != nil ||
        finishReason != nil
    }

    mutating func merge(_ update: ChatResponseMetadata) {
        if let generationRound = update.generationRound { self.generationRound = generationRound }
        if let seed = update.continuationSeed { continuationSeed = seed }
        if let providerResponseID = Self.nonEmpty(update.providerResponseID) {
            self.providerResponseID = providerResponseID
        }
        if let requestUsedPreviousResponseID = update.requestUsedPreviousResponseID {
            self.requestUsedPreviousResponseID = requestUsedPreviousResponseID
            if !requestUsedPreviousResponseID {
                self.requestPreviousResponseID = nil
            }
        }
        if update.requestUsedPreviousResponseID != false,
           let requestPreviousResponseID = Self.nonEmpty(update.requestPreviousResponseID) {
            self.requestPreviousResponseID = requestPreviousResponseID
            if update.requestUsedPreviousResponseID == nil {
                self.requestUsedPreviousResponseID = true
            }
        }
        if let finishReason = Self.nonEmpty(update.finishReason) {
            self.finishReason = finishReason
        }
    }

    static func extract(from dictionary: [String: Any], style: ChatRequestStyle) -> ChatResponseMetadata {
        var metadata = ChatResponseMetadata.empty
        switch style {
        case .openAIResponses, .openAIChatCompletions:
            let response = dictionary["response"] as? [String: Any]
            metadata.providerResponseID = firstNonEmpty([
                dictionary["id"] as? String,
                dictionary["response_id"] as? String,
                response?["id"] as? String
            ])
            metadata.finishReason = firstNonEmpty([
                (dictionary["choices"] as? [[String: Any]])?.first?["finish_reason"] as? String,
                response?["status"] as? String
            ])
        case .anthropicMessages:
            let message = dictionary["message"] as? [String: Any]
            metadata.providerResponseID = firstNonEmpty([
                dictionary["id"] as? String,
                message?["id"] as? String
            ])
            metadata.finishReason = firstNonEmpty([
                dictionary["stop_reason"] as? String,
                message?["stop_reason"] as? String
            ])
        case .lmStudioRESTV1:
            let result = dictionary["result"] as? [String: Any]
            let response = dictionary["response"] as? [String: Any]
            metadata.providerResponseID = firstNonEmpty([
                dictionary["response_id"] as? String,
                result?["response_id"] as? String,
                response?["response_id"] as? String
            ])
        }
        return metadata
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    private static func firstNonEmpty(_ values: [String?]) -> String? {
        values.compactMap(nonEmpty).first
    }
}

/// Statistics belong to one HTTP generation, including tool-call generations.
/// Provider fields are stored once; normalized values are read-only projections.
struct ChatGenerationRound: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let requestStyle: ChatRequestStyle
    let requestedModel: String
    let requestURL: String
    let startedAt: Date
    let previousResponseID: String?
    // Nil means unavailable; an empty dictionary means no thinking override was sent.
    var requestedThinking: [String: JSONValue]?
    var firstOutputAt: Date?
    var endedAt: Date?
    var outcome: String?
    var hasFinalUsage = false
    var providerFields: [String: JSONValue] = [:]
    var toolCallIDs: [String] = []

    static let thinkingParameterKeys: Set<String> = ["reasoning", "reasoning_effort", "thinking", "output_config"]

    var reportedThinking: [String: JSONValue] {
        providerFields.filter { Self.thinkingParameterKeys.contains($0.key) }
    }

    var providerResponseID: String? { string("id") ?? string("response_id") }
    var providerModel: String? { string("model") }
    var finishReason: String? {
        if let reason = string("finish_reason") ?? string("stop_reason") { return reason }
        guard let status = string("status"), ["completed", "incomplete", "failed", "cancelled"].contains(status) else { return nil }
        return status
    }
    var outputTokens: Int? {
        guard hasFinalUsage else { return nil }
        return integer("usage", "output_tokens") ?? integer("usage", "completion_tokens")
            ?? integer("stats", "total_output_tokens") ?? integer("timings", "predicted_n")
    }
    var inputTokens: Int? {
        guard hasFinalUsage else { return nil }
        return integer("usage", "input_tokens") ?? integer("usage", "prompt_tokens")
            ?? integer("stats", "input_tokens") ?? integer("timings", "prompt_n")
    }
    var reasoningTokens: Int? {
        guard hasFinalUsage else { return nil }
        return integer("usage", "output_tokens_details", "reasoning_tokens")
            ?? integer("usage", "output_tokens_details", "thinking_tokens")
            ?? integer("usage", "completion_tokens_details", "reasoning_tokens")
            ?? integer("stats", "reasoning_output_tokens")
    }
    var totalTokens: Int? { hasFinalUsage ? integer("usage", "total_tokens") : nil }
    var cachedTokens: Int? {
        guard hasFinalUsage else { return nil }
        return integer("usage", "input_tokens_details", "cached_tokens")
            ?? integer("usage", "prompt_tokens_details", "cached_tokens")
            ?? integer("usage", "cache_read_input_tokens") ?? integer("timings", "cache_n")
    }
    var cacheWriteTokens: Int? {
        guard hasFinalUsage else { return nil }
        return integer("usage", "input_tokens_details", "cache_write_tokens")
            ?? integer("usage", "prompt_tokens_details", "cache_write_tokens")
            ?? integer("usage", "cache_creation_input_tokens")
    }
    var reportedCost: Double? { hasFinalUsage ? number("usage", "cost") : nil }
    var providerTokensPerSecond: Double? {
        guard hasFinalUsage else { return nil }
        return number("stats", "tokens_per_second") ?? number("timings", "predicted_per_second")
    }
    var localTokensPerSecond: Double? {
        guard let outputTokens, outputTokens > 0 else { return nil }
        // Without a confirmed zero reasoning count, output tokens can include work before the first visible output.
        if reasoningTokens == 0, outputTokens > 1,
           let firstOutputAt,
           let endedAt {
            let outputDuration = endedAt.timeIntervalSince(firstOutputAt)
            if outputDuration > 0 {
                return Double(outputTokens) / outputDuration
            }
        }
        guard let duration = localDuration, duration > 0 else { return nil }
        return Double(outputTokens) / duration
    }
    var providerTimeToFirstToken: Double? {
        number("stats", "time_to_first_token_seconds") ?? number("timings", "time_to_first_token_seconds")
    }
    var localTimeToFirstOutput: TimeInterval? { firstOutputAt.map { $0.timeIntervalSince(startedAt) } }
    var localDuration: TimeInterval? { endedAt.map { $0.timeIntervalSince(startedAt) } }
    var providerCreatedAt: Date? { (number("created_at") ?? number("created")).map(Date.init(timeIntervalSince1970:)) }
    var providerCompletedAt: Date? { number("completed_at").map(Date.init(timeIntervalSince1970:)) }

    private static let absorbedFieldKeys: [String] = [
        "id", "response_id", "model", "provider", "created", "created_at", "completed_at",
        "status", "finish_reason", "native_finish_reason", "stop_reason", "stop_sequence",
        "usage", "stats", "timings", "service_tier", "system_fingerprint", "tool_usage",
        "incomplete_details", "error"
    ] + thinkingParameterKeys.sorted()

    private static let topLevelUsageKeys = ["usage", "stats", "timings"]

    mutating func absorb(_ dictionary: [String: Any], eventType: String? = nil) {
        let type = (dictionary["type"] as? String) ?? eventType ?? ""
        let payload = (dictionary["response"] as? [String: Any])
            ?? (dictionary["result"] as? [String: Any])
            ?? (dictionary["message"] as? [String: Any]) ?? dictionary
        for key in Self.absorbedFieldKeys {
            if let value = payload[key] {
                providerFields[key] = Self.merging(providerFields[key], JSONValue.normalized(value))
            }
        }
        for key in Self.topLevelUsageKeys where payload[key] == nil {
            if let value = dictionary[key] {
                providerFields[key] = Self.merging(providerFields[key], JSONValue.normalized(value))
            }
        }
        if requestStyle == .lmStudioRESTV1,
           let model = payload["model_instance_id"] as? String,
           !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            providerFields["model"] = .string(model)
        }
        if let choice = (dictionary["choices"] as? [[String: Any]])?.first {
            for key in ["finish_reason", "native_finish_reason"] {
                if let value = choice[key] as? String { providerFields[key] = .string(value) }
            }
            if let delta = choice["delta"] as? [String: Any], let calls = delta["tool_calls"] as? [[String: Any]] {
                for call in calls { recordToolCallID(call["id"] as? String) }
            }
        }
        if let delta = dictionary["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String {
            providerFields["stop_reason"] = .string(reason)
        }
        if let item = dictionary["item"] as? [String: Any], item["type"] as? String == "function_call" {
            recordToolCallID(item["call_id"] as? String)
        }
        if let block = dictionary["content_block"] as? [String: Any], block["type"] as? String == "tool_use" {
            recordToolCallID(block["id"] as? String)
        }
        let containsUsage = payload["usage"] is [String: Any] || payload["stats"] is [String: Any]
            || payload["timings"] is [String: Any]
            || dictionary["usage"] is [String: Any] || dictionary["stats"] is [String: Any]
            || dictionary["timings"] is [String: Any]
        switch requestStyle {
        case .anthropicMessages:
            if containsUsage && ((type == "message_delta" || type == "message_stop" || type.isEmpty) && finishReason != nil || type == "message") { hasFinalUsage = true }
        case .openAIResponses:
            if containsUsage && (["response.completed", "response.done", "response.incomplete", "response.failed"].contains(type)
                || type.isEmpty && ["completed", "incomplete", "failed"].contains(string("status") ?? "")) { hasFinalUsage = true }
        case .openAIChatCompletions:
            let usageOnly = (dictionary["choices"] as? [[String: Any]])?.isEmpty ?? true
            if containsUsage && (finishReason != nil || usageOnly || dictionary["object"] as? String == "chat.completion") { hasFinalUsage = true }
        case .lmStudioRESTV1:
            if containsUsage && (["chat.end", "response.completed"].contains(type) || type.isEmpty) { hasFinalUsage = true }
        }
    }

    private mutating func recordToolCallID(_ id: String?) {
        guard let id, !id.isEmpty, !toolCallIDs.contains(id) else { return }
        toolCallIDs.append(id)
    }

    private static func merging(_ previous: JSONValue?, _ update: JSONValue) -> JSONValue {
        guard case var .object(object) = previous, case let .object(changes) = update else { return update }
        for (key, value) in changes { object[key] = merging(object[key], value) }
        return .object(object)
    }

    private func value(_ path: [String]) -> JSONValue? {
        var current: JSONValue = .object(providerFields)
        for key in path {
            guard case let .object(object) = current, let next = object[key] else { return nil }
            current = next
        }
        return current
    }
    private func string(_ key: String) -> String? {
        guard case let .string(value) = providerFields[key], !value.isEmpty else { return nil }
        return value
    }
    private func number(_ path: String...) -> Double? {
        guard case let .number(value) = value(path), value.isFinite, value >= 0 else { return nil }
        return value
    }
    private func integer(_ path: String...) -> Int? {
        guard case let .number(value) = value(path), value.isFinite, value >= 0,
              value < Double(Int.max), value.rounded(.towardZero) == value else { return nil }
        return Int(value)
    }
}

/// Decodes reasoning fields produced by LM Studio v0.3.23 and later.
struct ReasoningValue: Codable {
    let text: String

    init(from decoder: Decoder) throws {
        if let single = try? String(from: decoder) {
            self.text = single
            return
        }
        if let value = try? JSONValue(from: decoder) {
            self.text = value.flattenedText(preferredKeys: ["content", "text"])
            return
        }
        self.text = ""
    }
}

struct Delta: Decodable {
    var role: String?
    var content: String?
    var reasoning: ReasoningValue?
    var reasoning_content: String?
    var reasoning_details: [JSONValue]?

    private enum CodingKeys: String, CodingKey {
        case role
        case content
        case reasoning
        case reasoning_content
        case reasoning_details
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try? container.decodeIfPresent(String.self, forKey: .role)
        reasoning = try? container.decodeIfPresent(ReasoningValue.self, forKey: .reasoning)
        reasoning_content = try? container.decodeIfPresent(String.self, forKey: .reasoning_content)
        reasoning_details = try? container.decodeIfPresent([JSONValue].self, forKey: .reasoning_details)

        if let text = try? container.decodeIfPresent(String.self, forKey: .content) {
            content = text
            return
        }
        if let loose = try? container.decodeIfPresent(JSONValue.self, forKey: .content) {
            let flattened = loose.flattenedText(preferredKeys: ["text", "content", "value", "delta"])
            content = flattened.isEmpty ? nil : flattened
            return
        }
        content = nil
    }
}

enum ChatNetworkError: Error {
    case invalidURL
    case invalidRequestHistory
    case unsupportedImageInput
    case modelInformationUnavailable
    case serverError(statusCode: Int?, message: String)
    case timeout(String)
    case emptyResponse
}

struct ChatIncompleteResponseError: LocalizedError, Sendable {
    let message: String
    let segments: [AssistantStreamSegment]
    let metadata: ChatResponseMetadata

    var errorDescription: String? { message }
}

extension ChatNetworkError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return NSLocalizedString("NETWORK_INVALID_API_URL", value: "Invalid API URL", comment: "Shown when the configured chat API URL is invalid")
        case .invalidRequestHistory:
            return NSLocalizedString(
                "CHAT_BRANCH_REQUEST_FAILED", value: "Unable to build a request from the selected conversation branch.",
                comment: "Shown when a chat branch does not end with the intended user message"
            )
        case .unsupportedImageInput:
            return NSLocalizedString(
                "MODEL_IMAGE_INPUT_UNSUPPORTED", value: "The selected model does not support image input.",
                comment: "Shown when retry settings cannot preserve the request's image inputs"
            )
        case .modelInformationUnavailable:
            return NSLocalizedString(
                "MODEL_INFO_NOT_READY", value: "Model information is not ready. Wait for loading to finish, or fetch models again in Settings.",
                comment: "Shown when sending is blocked until model metadata is available"
            )
        case .serverError(_, let message):
            return message
        case .timeout(let message):
            return message
        case .emptyResponse:
            return NSLocalizedString(
                "PROVIDER_EMPTY_RESPONSE", value: "Server returned an empty response",
                comment: "Shown when the request completes without any assistant output"
            )
        }
    }
}
