//
//  ChatService+PromptTools.swift
//  Mallow
//
//  Created by Codex on 2026.06.23.
//

import Foundation

extension ChatService {
    func shouldGatePromptTools() -> Bool {
        guard configurationProvider.toolUseSettings.isEnabled,
              let endpoint = activeStreamRequest?.endpoint,
              endpoint.toolCallingTransport == .promptProtocol else {
            return false
        }
        return activeStreamRequest?.toolRegistry.definitions.isEmpty == false
    }

    func handlePromptToolDelta(_ piece: String, marksPrimaryOutput: Bool) {
        guard shouldGatePromptTools() else {
            emitDelta(piece, marksPrimaryOutput: marksPrimaryOutput)
            return
        }

        guard marksPrimaryOutput else {
            if shouldSuppressPromptToolThinkOpen(piece) { return }
            if isPromptToolThinkClose(piece) {
                stream.promptToolPendingThinkClose = piece
                return
            }
            emitDelta(piece, marksPrimaryOutput: false)
            return
        }

        if stream.promptToolStreamDecision == .normalAnswer {
            emitDelta(piece, marksPrimaryOutput: true)
            return
        }

        stream.promptToolBufferedDeltas.append(.init(piece: piece, marksPrimaryOutput: true))
        stream.promptToolPrimaryText += piece
        updatePromptToolDecision()

        if stream.promptToolStreamDecision == .normalAnswer {
            emitPromptToolThinkCloseBeforeAnswerIfNeeded()
            flushPromptToolBufferedDeltas()
        } else if stream.promptToolStreamDecision == .toolCall {
            emitPromptToolPreviewActivity()
        }
    }

    func handlePromptToolFinish() {
        guard shouldGatePromptTools() else {
            emitStreamFinishedOnce()
            stopWatchdog()
            return
        }

        if shouldRunToolLoopInsteadOfFinishing() {
            resetPromptToolGate(preservingOpenThinking: stream.promptToolKeepsThinkOpen)
            runPendingToolCallsAndContinue()
            return
        }

        let calls = ChatPromptToolProtocol.parseToolCalls(
            from: stream.promptToolPrimaryText,
            provider: activeStreamRequest?.endpoint.provider
        )
        if !calls.isEmpty {
            runPromptToolCallsIfAllowed(calls)
            return
        }

        emitPromptToolThinkCloseBeforeAnswerIfNeeded()
        flushPromptToolBufferedDeltas()
        emitStreamFinishedOnce()
        stopWatchdog()
    }

    func resetPromptToolGate(preservingOpenThinking: Bool = false) {
        stream.promptToolBufferedDeltas.removeAll(keepingCapacity: true)
        stream.promptToolPrimaryText = ""
        stream.promptToolStreamDecision = .undecided
        stream.promptToolPendingThinkClose = nil
        stream.promptToolPreviewActivityID = nil
        if !preservingOpenThinking {
            stream.promptToolKeepsThinkOpen = false
        }
    }

    private func updatePromptToolDecision() {
        guard stream.promptToolStreamDecision == .undecided else { return }
        let probe = stream.promptToolPrimaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !probe.isEmpty else { return }

        if ChatPromptToolProtocol.isDefiniteToolCallStart(probe) {
            stream.promptToolStreamDecision = .toolCall
            if stream.promptToolPendingThinkClose != nil {
                stream.promptToolKeepsThinkOpen = true
                stream.promptToolPendingThinkClose = nil
            }
            return
        }
        if ChatPromptToolProtocol.canStillBecomeToolCallStart(probe) { return }
        stream.promptToolStreamDecision = .normalAnswer
    }

    private func flushPromptToolBufferedDeltas() {
        let deltas = stream.promptToolBufferedDeltas
        resetPromptToolGate(preservingOpenThinking: stream.promptToolKeepsThinkOpen)
        for delta in deltas {
            emitDelta(delta.piece, marksPrimaryOutput: delta.marksPrimaryOutput)
        }
    }

    private func runPromptToolCallsIfAllowed(_ calls: [ChatToolCallEnvelope]) {
        appendPendingToolCalls(callsForPromptToolExecution(calls))
        resetPromptToolGate(preservingOpenThinking: stream.promptToolKeepsThinkOpen)
        guard shouldRunToolLoopInsteadOfFinishing() else {
            emitStreamFinishedOnce()
            stopWatchdog()
            return
        }
        runPendingToolCallsAndContinue()
    }

    private func emitPromptToolPreviewActivity() {
        let activityID = stream.promptToolPreviewActivityID ?? "prompt-tool-\(UUID().uuidString)"
        stream.promptToolPreviewActivityID = activityID
        let call = ChatPromptToolProtocol.parseToolCalls(
            from: stream.promptToolPrimaryText,
            provider: activeStreamRequest?.endpoint.provider
        ).first
        let toolName = call?.name ?? "tool_call"
        let title = call.map { activeStreamRequest?.toolRegistry.title(for: $0.name) ?? $0.name }
            ?? NSLocalizedString("TOOLS_GENERATING_CALL", value: "Generating Tool Call", comment: "Tool activity title")
        let summary: String? = if let call {
            activeStreamRequest?.toolRegistry.summary(for: call)
        } else {
            promptToolPreviewSummary()
        }
        emitToolActivity(.init(
            id: activityID,
            toolName: toolName,
            title: title,
            phase: .generating,
            summary: summary,
            modelRequestPayload: ["partial_tool_call": .string(stream.promptToolPrimaryText)]
        ))
    }

    private func callsForPromptToolExecution(_ calls: [ChatToolCallEnvelope]) -> [ChatToolCallEnvelope] {
        guard let previewID = stream.promptToolPreviewActivityID, let first = calls.first else { return calls }
        var output = calls
        output[0] = ChatToolCallEnvelope(
            callID: previewID,
            name: first.name,
            argumentsJSON: first.argumentsJSON,
            provider: first.provider
        )
        return output
    }

    private func promptToolPreviewSummary() -> String {
        let text = stream.promptToolPrimaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count > 420 ? "...\(text.suffix(420))" : text
    }

    private func shouldSuppressPromptToolThinkOpen(_ piece: String) -> Bool {
        stream.promptToolKeepsThinkOpen && piece.trimmingCharacters(in: .whitespacesAndNewlines) == "<think>"
    }

    private func isPromptToolThinkClose(_ piece: String) -> Bool {
        piece.trimmingCharacters(in: .whitespacesAndNewlines) == "</think>"
    }

    private func emitPromptToolThinkCloseBeforeAnswerIfNeeded() {
        guard stream.promptToolKeepsThinkOpen || stream.promptToolPendingThinkClose != nil else { return }
        let close = stream.promptToolPendingThinkClose ?? ChatThinkFence.closeLine
        stream.promptToolKeepsThinkOpen = false
        stream.promptToolPendingThinkClose = nil
        emitDelta(close, marksPrimaryOutput: false)
    }
}
