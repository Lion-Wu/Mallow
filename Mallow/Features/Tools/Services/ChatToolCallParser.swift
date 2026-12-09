//
//  ChatToolCallParser.swift
//  Mallow
//
//  Created by Codex on 2026.06.22.
//

import Foundation

struct ChatToolCallAccumulator: Equatable {
    private var openAIChunks: [String: PartialToolCall] = [:]
    private var openAIResponseChunkAliases: [String: String] = [:]
    private var anthropicChunks: [String: PartialToolCall] = [:]

    mutating func absorbOpenAICompatiblePayload(
        _ dictionary: [String: Any],
        fallbackType: String? = nil,
        provider: ChatProvider?
    ) -> [ChatToolCallEnvelope] {
        absorbChatCompletionsPayload(dictionary, provider: provider)
            + absorbResponsesPayload(dictionary, fallbackType: fallbackType, provider: provider)
    }

    mutating func absorbAnthropicEvent(_ event: AnthropicStreamEvent, provider: ChatProvider?) -> [ChatToolCallEnvelope] {
        guard let type = event.type?.lowercased() else { return [] }
        switch type {
        case "content_block_start":
            guard let block = event.content_block, block.type == "tool_use" else { return [] }
            let id = block.id ?? UUID().uuidString
            let key = anthropicToolCallKey(for: event) ?? id
            let initialArgs = block.inputJSONString ?? ""
            anthropicChunks[key] = PartialToolCall(
                callID: id,
                name: block.name ?? "",
                arguments: initialArgs == "{}" ? "" : initialArgs
            )
            return []
        case "content_block_delta":
            guard let key = anthropicToolCallKey(for: event) ?? anthropicChunks.keys.sorted().last else { return [] }
            anthropicChunks[key, default: PartialToolCall(callID: key, name: "", arguments: "")]
                .arguments += event.delta?.partial_json ?? ""
            return []
        case "content_block_stop":
            guard let key = anthropicToolCallKey(for: event) ?? anthropicChunks.keys.sorted().last,
                  let partial = anthropicChunks.removeValue(forKey: key),
                  !partial.name.isEmpty else { return [] }
            return [partial.envelope(provider: provider)]
        default:
            return []
        }
    }

    mutating func reset() {
        openAIChunks.removeAll()
        openAIResponseChunkAliases.removeAll()
        anthropicChunks.removeAll()
    }

    func inProgressCalls(provider: ChatProvider?) -> [ChatToolCallEnvelope] {
        Self.sortedEnvelopes(from: openAIChunks, provider: provider)
            + Self.sortedEnvelopes(from: anthropicChunks, provider: provider)
    }

    private func anthropicToolCallKey(for event: AnthropicStreamEvent) -> String? {
        event.index.map { "index-\($0)" }
    }

    private static func sortedEnvelopes(
        from chunks: [String: PartialToolCall],
        provider: ChatProvider?
    ) -> [ChatToolCallEnvelope] {
        chunks
            .sorted { $0.key < $1.key }
            .compactMap { $0.value.name.isEmpty ? nil : $0.value.envelope(provider: provider) }
    }

    private mutating func absorbChatCompletionsPayload(_ dictionary: [String: Any], provider: ChatProvider?) -> [ChatToolCallEnvelope] {
        guard let choices = dictionary["choices"] as? [[String: Any]] else { return [] }
        var completed: [ChatToolCallEnvelope] = []
        for choice in choices {
            for containerKey in ["delta", "message"] {
                if let container = choice[containerKey] as? [String: Any],
                   let toolCalls = container["tool_calls"] as? [[String: Any]] {
                    for item in toolCalls {
                        absorbChatCompletionsToolCallItem(item)
                    }
                }
            }
            if (choice["finish_reason"] as? String)?.lowercased() == "tool_calls" {
                completed.append(contentsOf: Self.sortedEnvelopes(from: openAIChunks, provider: provider))
                openAIChunks.removeAll()
            }
        }
        return completed
    }

    private mutating func absorbChatCompletionsToolCallItem(_ item: [String: Any]) {
        let key = toolCallKey(from: item)
        var partial = openAIChunks[key] ?? PartialToolCall(callID: key, name: "", arguments: "")
        if let id = item["id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            partial.callID = id
        }

        let function = item["function"] as? [String: Any]
        if let name = (function?["name"] as? String) ?? (item["name"] as? String) {
            partial.name = mergedFunctionName(existing: partial.name, incoming: name)
        }
        let rawArguments = function != nil ? function?["arguments"] : item["arguments"]
        if let arguments = normalizedArgumentFragment(from: rawArguments) {
            partial.arguments += arguments
        }
        openAIChunks[key] = partial
    }

    private mutating func absorbResponsesPayload(
        _ dictionary: [String: Any],
        fallbackType: String?,
        provider: ChatProvider?
    ) -> [ChatToolCallEnvelope] {
        let eventType = ((dictionary["type"] as? String) ?? fallbackType ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        var completed: [ChatToolCallEnvelope] = []

        switch eventType {
        case "response.output_item.added", "response.output_item.done":
            if let item = dictionary["item"] as? [String: Any], Self.isFunctionCallItem(item) {
                let completes = eventType == "response.output_item.done" && functionCallItemIsComplete(item, terminalEvent: true)
                absorbResponsesFunctionCallItem(item, completes: completes, provider: provider, into: &completed)
            }

        case "response.function_call_arguments.delta":
            let callID = normalizedIdentifier(dictionary["call_id"] as? String)
            let itemID = normalizedIdentifier(dictionary["item_id"] as? String)
            let key = responseToolCallKey(itemID: itemID, callID: callID, fallback: "responses-tool-call")
            openAIChunks[key, default: PartialToolCall(callID: callID ?? key, itemID: itemID, name: dictionary["name"] as? String ?? "", arguments: "")]
                .arguments += (dictionary["delta"] as? String) ?? ""

        case "response.function_call_arguments.done":
            if let item = dictionary["item"] as? [String: Any], Self.isFunctionCallItem(item) {
                absorbResponsesFunctionCallItem(item, completes: true, provider: provider, into: &completed)
                return completed
            }
            let callID = normalizedIdentifier(dictionary["call_id"] as? String)
            let itemID = normalizedIdentifier(dictionary["item_id"] as? String)
            let key = responseToolCallKey(itemID: itemID, callID: callID, fallback: "responses-tool-call")
            var partial = openAIChunks[key] ?? PartialToolCall(callID: callID ?? key, itemID: itemID, name: dictionary["name"] as? String ?? "", arguments: "")
            if let callID { partial.callID = callID }
            if let itemID { partial.itemID = itemID }
            if let arguments = dictionary["arguments"] as? String { partial.arguments = arguments }
            if let name = dictionary["name"] as? String, !name.isEmpty { partial.name = name }
            completeOrStoreResponsesCall(key: key, partial: partial, completes: true, provider: provider, into: &completed)

        default:
            break
        }

        if let response = dictionary["response"] as? [String: Any],
           responseIsComplete(response, eventType: eventType),
           let output = response["output"] as? [[String: Any]] {
            for item in output where Self.isFunctionCallItem(item) {
                absorbResponsesFunctionCallItem(
                    item,
                    completes: functionCallItemIsComplete(item, terminalEvent: true),
                    provider: provider,
                    into: &completed
                )
            }
        }

        return completed
    }

    private mutating func absorbResponsesFunctionCallItem(
        _ item: [String: Any],
        completes: Bool,
        provider: ChatProvider?,
        into completed: inout [ChatToolCallEnvelope]
    ) {
        let callID = normalizedIdentifier(item["call_id"] as? String)
        let itemID = normalizedIdentifier(item["id"] as? String)
        let key = responseToolCallKey(itemID: itemID, callID: callID, fallback: UUID().uuidString)
        var partial = openAIChunks[key] ?? PartialToolCall(callID: callID ?? key, itemID: itemID, name: "", arguments: "")
        if let callID = item["call_id"] as? String, !callID.isEmpty { partial.callID = callID }
        if let itemID { partial.itemID = itemID }
        if let name = item["name"] as? String, !name.isEmpty { partial.name = name }
        if let arguments = normalizedArgumentFragment(from: item["arguments"]), !arguments.isEmpty {
            partial.arguments = arguments
        }
        completeOrStoreResponsesCall(key: key, partial: partial, completes: completes, provider: provider, into: &completed)
    }

    private mutating func completeOrStoreResponsesCall(
        key: String,
        partial: PartialToolCall,
        completes: Bool,
        provider: ChatProvider?,
        into completed: inout [ChatToolCallEnvelope]
    ) {
        if completes, !partial.name.isEmpty {
            completed.append(partial.envelope(provider: provider))
            openAIChunks[key] = nil
            removeResponseAliases(pointingTo: key)
        } else {
            openAIChunks[key] = partial
        }
    }

    private mutating func responseToolCallKey(
        itemID: String?,
        callID: String?,
        fallback: String
    ) -> String {
        let key = itemID.flatMap { openAIResponseChunkAliases[$0] }
            ?? callID.flatMap { openAIResponseChunkAliases[$0] }
            ?? itemID
            ?? callID
            ?? fallback
        let aliases = [itemID, callID].compactMap { $0 }
        for alias in aliases {
            openAIResponseChunkAliases[alias] = key
        }
        mergeResponseChunks(into: key, from: aliases)
        return key
    }

    private mutating func mergeResponseChunks(into key: String, from aliases: [String]) {
        for alias in aliases where alias != key {
            guard let other = openAIChunks.removeValue(forKey: alias) else { continue }
            let base = openAIChunks[key] ?? PartialToolCall(callID: key, name: "", arguments: "")
            openAIChunks[key] = base.merging(other)
        }
    }

    private mutating func removeResponseAliases(pointingTo key: String) {
        openAIResponseChunkAliases = openAIResponseChunkAliases.filter { $0.key != key && $0.value != key }
    }

    private static func isFunctionCallItem(_ item: [String: Any]) -> Bool {
        ((item["type"] as? String) ?? "").lowercased() == "function_call"
    }

    private func normalizedIdentifier(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func responseIsComplete(_ response: [String: Any], eventType: String) -> Bool {
        let status = ((response["status"] as? String) ?? "").lowercased()
        if status == "completed" { return true }
        guard status.isEmpty else { return false }
        return eventType == "response.completed" || eventType == "response.done"
    }

    private func functionCallItemIsComplete(_ item: [String: Any], terminalEvent: Bool) -> Bool {
        let status = ((item["status"] as? String) ?? "").lowercased()
        return status.isEmpty ? terminalEvent : status == "completed"
    }

    private func toolCallKey(from item: [String: Any]) -> String {
        if let index = item["index"] as? Int { return "index-\(index)" }
        if let index = item["index"] as? NSNumber { return "index-\(index.intValue)" }
        if let id = item["id"] as? String, !id.isEmpty { return id }
        if openAIChunks.count == 1, let existing = openAIChunks.keys.first { return existing }
        return UUID().uuidString
    }

    private func mergedFunctionName(existing: String, incoming: String) -> String {
        let incoming = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !incoming.isEmpty else { return existing }
        guard !existing.isEmpty else { return incoming }
        if incoming == existing || existing.hasSuffix(incoming) { return existing }
        if incoming.hasPrefix(existing) { return incoming }
        return existing + incoming
    }

    private func normalizedArgumentFragment(from value: Any?) -> String? {
        guard let value else { return nil }
        if let string = value as? String { return string }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}

private struct PartialToolCall: Equatable {
    var callID: String
    var itemID: String? = nil
    var name: String
    var arguments: String

    func merging(_ other: PartialToolCall) -> PartialToolCall {
        PartialToolCall(
            callID: callID.isEmpty ? other.callID : callID,
            itemID: itemID ?? other.itemID,
            name: name.isEmpty ? other.name : name,
            arguments: mergedArguments(with: other.arguments)
        )
    }

    private func mergedArguments(with otherArguments: String) -> String {
        guard !arguments.isEmpty else { return otherArguments }
        guard !otherArguments.isEmpty else { return arguments }
        if arguments == otherArguments || arguments.hasSuffix(otherArguments) { return arguments }
        if otherArguments.hasSuffix(arguments) { return otherArguments }
        return arguments + otherArguments
    }

    func envelope(provider: ChatProvider?) -> ChatToolCallEnvelope {
        ChatToolCallEnvelope(
            callID: callID,
            itemID: itemID,
            name: name,
            argumentsJSON: arguments.isEmpty ? "{}" : arguments,
            provider: provider
        )
    }
}
