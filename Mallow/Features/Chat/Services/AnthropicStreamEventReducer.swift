//
//  AnthropicStreamEventReducer.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation

enum ChatProviderStreamAction: Equatable {
    case delta(String, marksPrimaryOutput: Bool)
    case metadata(ChatResponseMetadata)
    case finish
    case fail(String)
    case retryableFailure(String, statusCode: Int)
}

typealias AnthropicStreamAction = ChatProviderStreamAction
typealias LMStudioStreamAction = ChatProviderStreamAction

enum ChatThinkFence {
    static let openLine = "<think>\n"
    static let closeLine = "\n</think>\n"

    static func openIfNeeded(sentOpen: inout Bool, actions: inout [ChatProviderStreamAction]) {
        guard !sentOpen else { return }
        actions.append(.delta(openLine, marksPrimaryOutput: false))
        sentOpen = true
    }

    static func closeIfNeeded(
        isActive: Bool,
        sentOpen: Bool,
        sentClose: inout Bool,
        actions: inout [ChatProviderStreamAction]
    ) -> Bool {
        guard isActive, sentOpen, !sentClose else { return false }
        actions.append(.delta(closeLine, marksPrimaryOutput: false))
        sentClose = true
        return true
    }
}

struct AnthropicStreamEventState: Equatable {
    var thinkingActive = false
    var sentThinkOpen = false
    var sentThinkClose = false
}

struct AnthropicStreamEventReducer {
    func reduce(
        _ event: AnthropicStreamEvent,
        state: inout AnthropicStreamEventState
    ) -> [AnthropicStreamAction] {
        guard let rawType = event.type?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawType.isEmpty else {
            return []
        }

        var actions: [AnthropicStreamAction] = []
        let metadata = metadata(from: event)
        if metadata.hasAnyValue {
            actions.append(.metadata(metadata))
        }

        switch rawType.lowercased() {
        case "content_block_start":
            reduceContentBlockStart(event, state: &state, actions: &actions)

        case "content_block_delta":
            reduceContentBlockDelta(event, state: &state, actions: &actions)

        case "content_block_stop":
            closeThinkingIfNeeded(state: &state, actions: &actions)

        case "message_stop":
            closeThinkingIfNeeded(state: &state, actions: &actions)
            actions.append(.finish)

        case "error":
            let message = event.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedMessage = (message?.isEmpty == false) ? message! : NSLocalizedString(
                "PROVIDER_ANTHROPIC_ERROR", value: "Anthropic API error",
                comment: "Fallback error shown when Anthropic stream returns an error event without a message"
            )
            if let statusCode = ChatStreamErrorRetryClassifier.statusCode(for: [event.error?.type]) {
                actions.append(.retryableFailure(resolvedMessage, statusCode: statusCode))
            } else {
                actions.append(.fail(resolvedMessage))
            }

        default:
            break
        }

        return actions
    }

    private func metadata(from event: AnthropicStreamEvent) -> ChatResponseMetadata {
        var metadata = ChatResponseMetadata.empty
        if let responseID = event.message?.id,
           !responseID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            metadata.providerResponseID = responseID
        }
        if let stopReason = event.delta?.stop_reason ?? event.message?.stop_reason,
           !stopReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            metadata.finishReason = stopReason
        }
        return metadata
    }

    private func reduceContentBlockStart(
        _ event: AnthropicStreamEvent,
        state: inout AnthropicStreamEventState,
        actions: inout [AnthropicStreamAction]
    ) {
        let blockType = (event.content_block?.type ?? "").lowercased()
        if blockType.contains("thinking") {
            ChatThinkFence.openIfNeeded(sentOpen: &state.sentThinkOpen, actions: &actions)
            state.thinkingActive = true
            if let thinking = event.content_block?.thinking, !thinking.isEmpty {
                actions.append(.delta(thinking, marksPrimaryOutput: false))
            }
        } else if blockType == "text" {
            closeThinkingIfNeeded(state: &state, actions: &actions)
            if let text = event.content_block?.text, !text.isEmpty {
                actions.append(.delta(text, marksPrimaryOutput: true))
            }
        }
    }

    private func reduceContentBlockDelta(
        _ event: AnthropicStreamEvent,
        state: inout AnthropicStreamEventState,
        actions: inout [AnthropicStreamAction]
    ) {
        let deltaType = (event.delta?.type ?? "").lowercased()
        if deltaType.contains("thinking") {
            ChatThinkFence.openIfNeeded(sentOpen: &state.sentThinkOpen, actions: &actions)
            state.thinkingActive = true
            let thinking = event.delta?.thinking ?? event.delta?.text ?? ""
            if !thinking.isEmpty {
                actions.append(.delta(thinking, marksPrimaryOutput: false))
            }
        } else {
            closeThinkingIfNeeded(state: &state, actions: &actions)
            if let text = event.delta?.text, !text.isEmpty {
                actions.append(.delta(text, marksPrimaryOutput: true))
            }
        }
    }

    private func closeThinkingIfNeeded(
        state: inout AnthropicStreamEventState,
        actions: inout [AnthropicStreamAction]
    ) {
        if ChatThinkFence.closeIfNeeded(
            isActive: state.thinkingActive,
            sentOpen: state.sentThinkOpen,
            sentClose: &state.sentThinkClose,
            actions: &actions
        ) {
            state.thinkingActive = false
        }
    }
}
