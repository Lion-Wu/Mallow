//
//  ChatService+StreamReducers.swift
//  Mallow
//
//  Created by OpenAI on 2026.06.14.
//

import Foundation

extension ChatService {
    func handleOpenAICompatibleStreamPayload(
        _ jsonData: Data,
        parsedDictionary dictionary: [String: Any],
        fallbackType: String?
    ) -> Bool {
        if activeStreamRequest?.endpoint.style == .openAIResponses {
            if let sequenceNumber = streamPayloadExtractor.sseSequenceNumber(from: dictionary),
               let lastProcessed = stream.openAIResponses.lastProcessedSSESequenceNumber,
               sequenceNumber <= lastProcessed {
                return true
            }
            collectOpenAIResponsesOutputItems(from: dictionary, fallbackType: fallbackType)
            collectOpenAIToolCalls(from: dictionary, fallbackType: fallbackType)
            let reduction = openAIResponsesStreamItemReducer.reduce(
                jsonData: jsonData,
                fallbackType: fallbackType,
                state: &stream.openAIResponses,
                parsedDictionary: dictionary
            )
            applyOpenAICompatibleStreamActions(reduction.actions)
            return reduction.handled
        }

        let decodedChunk = try? decoder.decode(ChatCompletionChunk.self, from: jsonData)
        collectOpenAIToolCalls(from: dictionary, decodedChunk: decodedChunk, fallbackType: fallbackType)
        let reduction = openAICompatibleStreamReducer.reduce(
            jsonData: jsonData,
            fallbackType: fallbackType,
            state: &stream.openAICompatible,
            parsedDictionary: dictionary,
            decodedChunk: decodedChunk
        )
        applyOpenAICompatibleStreamActions(reduction.actions)
        return reduction.handled
    }

    func flushOpenAIChatCompletionsPendingOutput() {
        guard activeStreamRequest?.endpoint.style == .openAIChatCompletions else { return }
        let actions = openAICompatibleStreamReducer.flushPendingOutput(state: &stream.openAICompatible)
        applyOpenAICompatibleStreamActions(actions)
    }

    func applyOpenAICompatibleStreamActions(_ actions: [OpenAICompatibleStreamAction]) {
        for action in actions {
            switch action {
            case let .delta(piece, marksPrimaryOutput):
                handlePromptToolDelta(piece, marksPrimaryOutput: marksPrimaryOutput)
            case let .segment(segment, marksPrimaryOutput):
                emitSegment(segment, marksPrimaryOutput: marksPrimaryOutput)
            case let .metadata(metadata):
                mergeResponseMetadata(metadata)
            case .finish:
                finishStreamOrRunPendingTools()
            case let .incomplete(message, segments):
                failCurrentStream(with: ChatIncompleteResponseError(
                    message: message,
                    segments: segments,
                    metadata: stream.pendingResponseMetadata
                ))
            case let .fail(message):
                failCurrentStreamWithServerError(message)
            case let .retryableFailure(message, statusCode):
                failCurrentStreamWithServerError(message, statusCode: statusCode)
            }
        }
    }

    func handleAnthropicStreamEvent(_ event: AnthropicStreamEvent) {
        guard !stream.isCancelled else { return }
        stream.anthropicAssistantContentAccumulator.absorb(event)
        collectAnthropicToolCalls(from: event)
        let actions = anthropicStreamReducer.reduce(event, state: &stream.anthropic)
        applyProviderStreamActions(
            actions,
            usePromptToolGate: false,
            includeHTTPStatusOnError: false,
            stopWatchdogOnFinish: true,
            stopWatchdogOnFailure: false
        )
    }

    func handleLMStudioStreamEvent(_ event: LMStudioChatStreamEvent, fallbackType: String? = nil) {
        guard !stream.isCancelled else { return }
        let actions = lmStudioStreamReducer.reduce(event, fallbackType: fallbackType, state: &stream.lmStudio)
        applyProviderStreamActions(
            actions,
            usePromptToolGate: true,
            includeHTTPStatusOnError: true,
            stopWatchdogOnFinish: false,
            stopWatchdogOnFailure: true
        )
    }

    private func applyProviderStreamActions(
        _ actions: [ChatProviderStreamAction],
        usePromptToolGate: Bool,
        includeHTTPStatusOnError: Bool,
        stopWatchdogOnFinish: Bool,
        stopWatchdogOnFailure: Bool
    ) {
        for action in actions {
            switch action {
            case let .delta(piece, marksPrimaryOutput):
                if usePromptToolGate {
                    handlePromptToolDelta(piece, marksPrimaryOutput: marksPrimaryOutput)
                } else {
                    emitDelta(piece, marksPrimaryOutput: marksPrimaryOutput)
                }
            case let .metadata(metadata):
                mergeResponseMetadata(metadata)
            case .finish:
                handlePromptToolFinish()
                if stopWatchdogOnFinish { stopWatchdog() }
            case let .fail(message):
                failCurrentStreamWithServerError(message, statusCode: nil, includeHTTPStatus: includeHTTPStatusOnError)
                if stopWatchdogOnFailure { stopWatchdog() }
            case let .retryableFailure(message, statusCode):
                failCurrentStreamWithServerError(message, statusCode: statusCode, includeHTTPStatus: includeHTTPStatusOnError)
                if stopWatchdogOnFailure { stopWatchdog() }
            }
        }
    }
}
