//
//  ChatResponseTextExtractor.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

struct ChatResponseTextExtractor: Sendable {
    func extractLMStudioAssistantText(from dictionary: [String: Any]) -> String? {
        let containers = [
            dictionary,
            dictionary["result"] as? [String: Any],
            dictionary["response"] as? [String: Any]
        ].compactMap { $0 }
        for container in containers {
            if let output = container["output"] as? [[String: Any]],
               let text = extractLMStudioOutputText(output) {
                return text
            }
        }
        return nil
    }

    func extractOpenAIAssistantText(from dictionary: [String: Any]) -> String? {
        if let output = dictionary["output"] as? [[String: Any]],
           let text = extractOpenAIResponseOutputText(output) {
            return text
        }

        if let response = dictionary["response"] as? [String: Any] {
            if let output = response["output"] as? [[String: Any]],
               let text = extractOpenAIResponseOutputText(output) {
                return text
            }
            if let text = nonEmptyFlattened(response["output_text"]) {
                return text
            }
        }

        if let item = dictionary["item"] as? [String: Any] {
            let itemType = ((item["type"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if itemType == "reasoning" || itemType.contains("tool") {
                return nil
            }
            if let text = nonEmptyFlattened(item["content"]) ?? nonEmptyFlattened(item["text"]) {
                return text
            }
        }

        if let choices = dictionary["choices"] as? [[String: Any]] {
            for choice in choices {
                if let message = choice["message"] as? [String: Any],
                   let text = nonEmptyFlattened(message["content"]) {
                    return text
                }
                if let delta = choice["delta"] as? [String: Any],
                   let text = nonEmptyFlattened(delta["content"]) {
                    return text
                }
            }
        }

        if let text = nonEmptyFlattened(dictionary["output_text"]) {
            return text
        }

        if let textValue = dictionary["text"],
           !isOpenAITextConfiguration(textValue),
           let text = nonEmptyFlattened(textValue) {
            return text
        }

        if let text = nonEmptyFlattened(dictionary["content"]) {
            return text
        }

        if let message = dictionary["message"] as? [String: Any],
           let text = nonEmptyFlattened(message["content"]) {
            return text
        }

        return nil
    }

    private func isOpenAITextConfiguration(_ value: Any) -> Bool {
        guard let dictionary = value as? [String: Any] else { return false }
        return dictionary["format"] != nil &&
            dictionary["text"] == nil &&
            dictionary["content"] == nil
    }

    func extractOpenAIResponseOutputText(_ output: [[String: Any]]) -> String? {
        for item in output {
            let itemType = ((item["type"] as? String) ?? "").lowercased()

            if itemType == "message" || itemType.isEmpty {
                if let content = item["content"] as? [[String: Any]] {
                    let merged = content.compactMap { part -> String? in
                        let partType = ((part["type"] as? String) ?? "").lowercased()
                        guard partType == "output_text" || partType == "text" || partType == "refusal" || partType.isEmpty else {
                            return nil
                        }
                        return firstNonEmptyString(in: part, keys: ["text", "refusal", "content"])
                    }
                        .joined()
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !merged.isEmpty {
                        return merged
                    }
                }

                if let text = nonEmptyFlattened(item["content"]) {
                    return text
                }
            }

            if itemType == "output_text" || itemType == "text" || itemType == "refusal" {
                if let text = firstNonEmptyTrimmedString(in: item, keys: ["text", "refusal"]) {
                    return text
                }
                if let text = nonEmptyFlattened(item["content"]) {
                    return text
                }
            }
        }
        return nil
    }

    func extractAnthropicAssistantText(from dictionary: [String: Any]) -> String? {
        let containers = [
            dictionary,
            dictionary["message"] as? [String: Any]
        ].compactMap { $0 }
        for container in containers {
            guard let content = container["content"] as? [[String: Any]] else { continue }
            let merged = content
                .compactMap { part -> String? in
                    let partType = ((part["type"] as? String) ?? "").lowercased()
                    guard partType == "text" || partType.isEmpty else { return nil }
                    return firstNonEmptyString(in: part, keys: ["text", "content"])
                }
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !merged.isEmpty {
                return merged
            }
        }
        return nil
    }

    func flattenedText(from value: Any) -> String {
        JSONValue.normalized(value).flattenedText(preferredKeys: ["text", "content"])
    }

    private func nonEmptyFlattened(_ value: Any?) -> String? {
        guard let value else { return nil }
        let text = flattenedText(from: value).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func firstNonEmptyString(in dictionary: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let text = dictionary[key] as? String, !text.isEmpty {
                return text
            }
        }
        return nil
    }

    private func firstNonEmptyTrimmedString(in dictionary: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let text = dictionary[key] as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
        }
        return nil
    }

    private func extractLMStudioOutputText(_ output: [[String: Any]]) -> String? {
        for item in output {
            let type = ((item["type"] as? String) ?? "").lowercased()
            if type == "reasoning" || type == "tool_call" || type == "invalid_tool_call" {
                continue
            }
            if let text = nonEmptyFlattened(item["content"]) {
                return text
            }
            if let text = item["text"] as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
            if let text = nonEmptyFlattened(item["message"]) {
                return text
            }
        }
        return nil
    }
}
