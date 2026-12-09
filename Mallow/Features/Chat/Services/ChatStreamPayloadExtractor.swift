//
//  ChatStreamPayloadExtractor.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation

struct ChatStreamPayloadExtractor: Sendable {
    private let textExtractor: ChatResponseTextExtractor

    init(textExtractor: ChatResponseTextExtractor = ChatResponseTextExtractor()) {
        self.textExtractor = textExtractor
    }

    func sseSequenceNumber(from dictionary: [String: Any]) -> Int? {
        if let number = dictionary["sequence_number"] as? NSNumber {
            return number.intValue
        }
        if let number = dictionary["sequence_number"] as? Int {
            return number
        }
        if let raw = dictionary["sequence_number"] as? String {
            return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    func sseItemID(from dictionary: [String: Any]) -> String? {
        nonEmptyTrimmed(dictionary["item_id"] as? String)
            ?? nonEmptyTrimmed((dictionary["item"] as? [String: Any])?["id"] as? String)
    }

    func sseItemType(from dictionary: [String: Any]) -> String? {
        normalizedType((dictionary["item"] as? [String: Any])?["type"] as? String)
    }

    func ssePartType(from dictionary: [String: Any]) -> String? {
        normalizedType((dictionary["part"] as? [String: Any])?["type"] as? String)
    }

    func openAICompatibleStreamDeltaText(from dictionary: [String: Any]) -> String? {
        func extract(_ value: Any?) -> String? {
            guard let value else { return nil }
            let text = textExtractor.flattenedText(from: value)
            return text.isEmpty ? nil : text
        }

        let itemCandidate: [String: Any]? = {
            guard let item = dictionary["item"] as? [String: Any] else { return nil }
            let itemType = ((item["type"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return (itemType == "reasoning" || itemType.contains("tool")) ? nil : item
        }()

        let part = dictionary["part"] as? [String: Any]
        let directCandidates: [Any?] = [
            dictionary["delta"],
            dictionary["text"],
            dictionary["output_text"],
            dictionary["content"],
            itemCandidate?["text"],
            itemCandidate?["output_text"],
            itemCandidate?["content"],
            part?["text"],
            part?["content"]
        ]
        for candidate in directCandidates {
            if let text = extract(candidate) {
                return text
            }
        }

        if let choices = dictionary["choices"] as? [[String: Any]] {
            for choice in choices {
                let candidates: [Any?] = [
                    (choice["delta"] as? [String: Any])?["content"],
                    (choice["message"] as? [String: Any])?["content"],
                    choice["text"],
                    choice["content"]
                ]
                for candidate in candidates {
                    if let text = extract(candidate) {
                        return text
                    }
                }
            }
        }

        if let response = dictionary["response"] as? [String: Any] {
            if let text = extract(response["output_text"]) ?? extract(response["text"]) {
                return text
            }
            if let output = response["output"] as? [[String: Any]],
               let text = textExtractor.extractOpenAIResponseOutputText(output) {
                return text
            }
        }
        return nil
    }

    func openAICompatibleStreamErrorMessage(from dictionary: [String: Any]) -> String? {
        nestedErrorMessage(from: dictionary) ?? nonEmptyTrimmed(dictionary["message"] as? String)
    }

    func sseStreamErrorMessage(from dictionary: [String: Any]) -> String? {
        if let message = nestedErrorMessage(from: dictionary) {
            return message
        }
        if let type = dictionary["type"] as? String,
           type.lowercased().contains("error") {
            return nonEmptyTrimmed(dictionary["message"] as? String)
        }
        return nil
    }

    func sseStreamErrorMessage(from rawBodyData: Data) -> String? {
        guard !rawBodyData.isEmpty else { return nil }
        var parser = ChatSSEStreamParser(maxBufferedBytes: max(rawBodyData.count + 1, 512 * 1024))
        var input = rawBodyData
        if input.last != 0x0A { input.append(0x0A) }
        guard case let .frames(frames) = parser.append(input) else { return nil }
        for frame in frames {
            guard !frame.isDone,
                  let payloadData = frame.jsonData,
                  let dictionary = (try? JSONSerialization.jsonObject(with: payloadData, options: [])) as? [String: Any],
                  let message = sseStreamErrorMessage(from: dictionary) else {
                continue
            }
            return message
        }
        return nil
    }

    private func nestedErrorMessage(from dictionary: [String: Any]) -> String? {
        let errorObject = (dictionary["error"] as? [String: Any])
            ?? ((dictionary["response"] as? [String: Any])?["error"] as? [String: Any])
        return nonEmptyTrimmed(errorObject?["message"] as? String)
    }

    private func nonEmptyTrimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private func normalizedType(_ value: String?) -> String? {
        nonEmptyTrimmed(value)?.lowercased()
    }
}

enum ChatStreamErrorRetryClassifier {
    static func statusCode(from dictionary: [String: Any]) -> Int? {
        let response = dictionary["response"] as? [String: Any]
        let error = (dictionary["error"] as? [String: Any])
            ?? (response?["error"] as? [String: Any])
        let metadata = error?["metadata"] as? [String: Any]
        for rawCode in [error?["code"], dictionary["code"], response?["code"]] {
            if let statusCode = retryableHTTPStatus(from: rawCode) {
                return statusCode
            }
        }
        return statusCode(for: [
            error?["code"] as? String,
            error?["type"] as? String,
            error?["error_type"] as? String,
            metadata?["error_type"] as? String,
            dictionary["type"] as? String,
            dictionary["code"] as? String,
            dictionary["error_type"] as? String,
            response?["error_type"] as? String
        ])
    }

    private static func retryableHTTPStatus(from rawValue: Any?) -> Int? {
        let statusCode: Int?
        if let value = rawValue as? Int {
            statusCode = value
        } else if let value = rawValue as? NSNumber,
                  CFGetTypeID(value) != CFBooleanGetTypeID(),
                  value.doubleValue.isFinite,
                  value.doubleValue.rounded(.towardZero) == value.doubleValue {
            statusCode = value.intValue
        } else if let value = rawValue as? String {
            statusCode = Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            statusCode = nil
        }
        guard let statusCode,
              NetworkRetryability.shouldRetry(statusCode: statusCode) else {
            return nil
        }
        return statusCode
    }

    static func statusCode(for rawTypes: [String?]) -> Int? {
        let types = Set(rawTypes.compactMap { rawType -> String? in
            guard let rawType else { return nil }
            let normalized = rawType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return normalized.isEmpty ? nil : normalized
        })

        if !types.isDisjoint(with: ["rate_limit_exceeded", "rate_limit", "rate_limit_error", "too_many_requests"]) {
            return 429
        }
        if types.contains("overloaded_error") {
            return 529
        }
        if !types.isDisjoint(with: ["server", "server_error", "api_error", "internal_error"]) {
            return 500
        }
        if !types.isDisjoint(with: ["timeout", "request_timeout", "provider_overloaded", "provider_unavailable", "overloaded", "service_unavailable"]) {
            return 503
        }
        return nil
    }
}
