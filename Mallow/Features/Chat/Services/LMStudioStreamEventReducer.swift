//
//  LMStudioStreamEventReducer.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation

struct LMStudioStreamEventState: Equatable {
    var sawAnyPrimaryAssistantToken = false
    var sawAnyReasoningToken = false
    var newFormatActive = false
    var sentThinkOpen = false
    var sentThinkClose = false
    var pendingStreamErrorMessage: String?
}

struct LMStudioStreamEventReducer {
    func reduce(
        _ event: LMStudioChatStreamEvent,
        fallbackType: String?,
        state: inout LMStudioStreamEventState
    ) -> [LMStudioStreamAction] {
        let resolvedType = event.type ?? fallbackType
        guard let rawType = resolvedType?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawType.isEmpty else {
            return []
        }

        var actions: [LMStudioStreamAction] = []
        let metadata = metadata(from: event)
        if metadata.hasAnyValue {
            actions.append(.metadata(metadata))
        }

        switch rawType.lowercased() {
        case "reasoning.start":
            state.newFormatActive = true
            ChatThinkFence.openIfNeeded(sentOpen: &state.sentThinkOpen, actions: &actions)

        case "reasoning.delta":
            state.newFormatActive = true
            ChatThinkFence.openIfNeeded(sentOpen: &state.sentThinkOpen, actions: &actions)
            if let content = event.content, !content.isEmpty {
                state.sawAnyReasoningToken = true
                actions.append(.delta(content, marksPrimaryOutput: false))
            }

        case "tool_call.failure":
            let message = toolFailureMessage(from: event)
            if !message.isEmpty {
                state.pendingStreamErrorMessage = message
            }

        case "message", "message.delta", "response.output_text.delta", "response.content":
            closeThinkIfNeeded(state: &state, actions: &actions)
            if let chunk = primaryDeltaChunk(from: event) {
                state.sawAnyPrimaryAssistantToken = true
                actions.append(.delta(chunk, marksPrimaryOutput: true))
            }

        case "chat.end", "response.completed":
            if !state.sawAnyReasoningToken {
                let reasoningText = completedReasoningText(from: event)
                if !reasoningText.isEmpty {
                    state.newFormatActive = true
                    ChatThinkFence.openIfNeeded(sentOpen: &state.sentThinkOpen, actions: &actions)
                    state.sawAnyReasoningToken = true
                    actions.append(.delta(reasoningText, marksPrimaryOutput: false))
                }
            }
            closeThinkIfNeeded(state: &state, actions: &actions)
            if !state.sawAnyPrimaryAssistantToken {
                let fullText = completedFullText(from: event)
                if !fullText.isEmpty {
                    state.sawAnyPrimaryAssistantToken = true
                    actions.append(.delta(fullText, marksPrimaryOutput: true))
                }
            }
            if !state.sawAnyPrimaryAssistantToken {
                if let pending = state.pendingStreamErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !pending.isEmpty {
                    actions.append(.fail(pending))
                    return actions
                }
                if state.sawAnyReasoningToken {
                    actions.append(.finish)
                }
                return actions
            }
            actions.append(.finish)

        case "chat.error", "error":
            let message = event.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedMessage = message.flatMap { $0.isEmpty ? nil : $0 }
                ?? NSLocalizedString("PROVIDER_LM_STUDIO_STREAM_ERROR", value: "LM Studio stream error.", comment: "Fallback error shown for an LM Studio error event")
            if let statusCode = event.error?.retryableStatusCode {
                actions.append(.retryableFailure(resolvedMessage, statusCode: statusCode))
            } else {
                actions.append(.fail(resolvedMessage))
            }

        default:
            break
        }

        return actions
    }

    private func metadata(from event: LMStudioChatStreamEvent) -> ChatResponseMetadata {
        var metadata = ChatResponseMetadata.empty
        if let responseID = event.response_id ?? event.result?.response_id ?? event.response?.response_id,
           !responseID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            metadata.providerResponseID = responseID
        }
        return metadata
    }

    private func primaryDeltaChunk(from event: LMStudioChatStreamEvent) -> String? {
        [
            event.content,
            event.delta,
            event.text,
            event.output_text,
            event.response?.output_text,
            event.response?.text,
            event.response?.content
        ]
            .compactMap { $0 }
            // Preserve whitespace-only deltas (for example a standalone " " token),
            // otherwise streamed output can lose spacing between words.
            .first(where: { !$0.isEmpty })
    }

    private func completedFullText(from event: LMStudioChatStreamEvent) -> String {
        [
            event.result?.primaryMessageText,
            event.response?.primaryMessageText,
            event.output_text,
            event.content,
            event.text,
            event.delta
        ]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
    }

    private func completedReasoningText(from event: LMStudioChatStreamEvent) -> String {
        [event.result?.reasoningText, event.response?.reasoningText]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
    }

    private func toolFailureMessage(from event: LMStudioChatStreamEvent) -> String {
        if let reason = event.reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            return reason
        }
        if let toolName = event.metadata?.tool_name?.trimmingCharacters(in: .whitespacesAndNewlines), !toolName.isEmpty {
            return String.localizedStringWithFormat(
                NSLocalizedString("TOOLS_CALL_FAILED_DETAIL", value: "Tool call failed: %@", comment: "LM Studio tool-call failure with tool name"),
                toolName
            )
        }
        return NSLocalizedString(
            "TOOLS_CALL_FAILED", value: "Tool call failed.",
            comment: "Fallback error shown when LM Studio reports a tool-call failure without details"
        )
    }

    private func closeThinkIfNeeded(
        state: inout LMStudioStreamEventState,
        actions: inout [LMStudioStreamAction]
    ) {
        _ = ChatThinkFence.closeIfNeeded(
            isActive: state.newFormatActive,
            sentOpen: state.sentThinkOpen,
            sentClose: &state.sentThinkClose,
            actions: &actions
        )
    }
}
