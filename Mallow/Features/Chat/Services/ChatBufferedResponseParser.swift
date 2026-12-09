//
//  ChatBufferedResponseParser.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

struct ChatBufferedResponseParseResult {
    let text: String?
    let errorMessage: String?
    let metadata: ChatResponseMetadata
}

struct ChatBufferedResponseParser: Sendable {
    private let textExtractor: ChatResponseTextExtractor

    init(textExtractor: ChatResponseTextExtractor = ChatResponseTextExtractor()) {
        self.textExtractor = textExtractor
    }

    func parse(_ data: Data, style: ChatRequestStyle) -> ChatBufferedResponseParseResult {
        guard !data.isEmpty,
              let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let first = raw.first, first == "{" || first == "[",
              let dictionary = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else {
            return .empty
        }
        let metadata = ChatResponseMetadata.extract(from: dictionary, style: style)

        if let errorObject = dictionary["error"] as? [String: Any],
           let message = errorObject["message"] as? String {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return ChatBufferedResponseParseResult(text: nil, errorMessage: trimmed, metadata: metadata)
            }
        }
        if let directMessage = dictionary["message"] as? String {
            let trimmed = directMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, dictionary["output"] == nil, dictionary["choices"] == nil {
                return ChatBufferedResponseParseResult(text: nil, errorMessage: trimmed, metadata: metadata)
            }
        }

        let recoveredText: String? = switch style {
        case .lmStudioRESTV1:
            textExtractor.extractLMStudioAssistantText(from: dictionary)
        case .openAIResponses, .openAIChatCompletions:
            textExtractor.extractOpenAIAssistantText(from: dictionary)
        case .anthropicMessages:
            textExtractor.extractAnthropicAssistantText(from: dictionary)
        }

        if let text = recoveredText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return ChatBufferedResponseParseResult(text: text, errorMessage: nil, metadata: metadata)
        }

        return ChatBufferedResponseParseResult(text: nil, errorMessage: nil, metadata: metadata)
    }
}

private extension ChatBufferedResponseParseResult {
    static var empty: ChatBufferedResponseParseResult {
        ChatBufferedResponseParseResult(text: nil, errorMessage: nil, metadata: .empty)
    }
}
