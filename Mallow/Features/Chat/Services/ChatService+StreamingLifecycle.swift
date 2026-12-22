//
//  ChatService+StreamingLifecycle.swift
//  Mallow
//
//  Created by OpenAI on 2026.06.14.
//

import Foundation

extension ChatService {
    /// Builds the request and starts the URLSession stream on the serial state queue.
    func startStreaming(
        endpoint: ChatAPIEndpointCandidate,
        requestBodyData: Data,
        toolRegistry: ChatToolRegistry,
        requestRoundMetadata: ChatRequestRoundMetadata? = nil
    ) {
        let request = requestFactory.makeStreamingRequest(
            endpoint: endpoint,
            requestBodyData: requestBodyData,
            apiKey: configurationProvider.apiKey
        )

        let resolvedMetadata = requestRoundMetadata ?? ChatRequestRoundMetadata(
            requestBody: (try? JSONSerialization.jsonObject(with: requestBodyData)) as? [String: Any],
            fallbackModel: configurationProvider.modelIdentifier
        )
        stream.pendingResponseMetadata.generationRound = ChatGenerationRound(
            id: UUID(), requestStyle: endpoint.style,
            requestedModel: resolvedMetadata.requestedModel,
            requestURL: endpoint.chatURL.absoluteString,
            startedAt: Date(), previousResponseID: resolvedMetadata.previousResponseID,
            requestedThinking: resolvedMetadata.requestedThinking
        )
        deliverResponseMetadata(stream.pendingResponseMetadata)
        let task = session.dataTask(with: request)
        activeStreamRequest = ChatActiveStreamRequest(task: task, endpoint: endpoint, toolRegistry: toolRegistry)

        stream.isToolContinuationStarting = false
        updateLongWaitNotice(nil)
        backgroundExecutionCoordinator?.begin()
        startWatchdog()

        task.resume()
    }

    func resetStreamState(mode: StreamState.ResetMode) {
        switch mode {
        case .full:
            beginNewStreamCallbackEpoch()
            cancelActiveToolExecution()
            Task { await toolAuthorizationCoordinator.cancelAll() }
        case .activeRequestRetry:
            finishGenerationRound(outcome: "error")
            beginStreamCallbackAttempt(invalidatingCurrentAttempt: true)
            activeStreamRequest?.task.cancel()
            activeStreamRequest = nil
            stopWatchdog()
        case .toolContinuation:
            // A tool continuation starts a new stream stage, but the completed stage's
            // queued callbacks (notably its persisted function-call output) remain valid.
            // Failed HTTP retries use the invalidating reset path instead.
            beginStreamCallbackAttempt(invalidatingCurrentAttempt: false)
        }
        stream.reset(mode: mode)
        updateLongWaitNotice(nil)
        backgroundExecutionCoordinator?.end()
    }

    func teardownActiveStream(
        advanceGeneration: Bool = true,
        clearToolLoopContext: Bool = true,
        cancelAuthorizations: Bool = true,
        endBackgroundExecution: Bool = true
    ) {
        updateLongWaitNotice(nil)
        if advanceGeneration { advanceRequestGeneration() }
        activeStreamRequest?.task.cancel()
        activeStreamRequest = nil
        cancelActiveToolExecution()
        stopWatchdog()
        if clearToolLoopContext { activeToolLoopContext = nil }
        if cancelAuthorizations { Task { await toolAuthorizationCoordinator.cancelAll() } }
        if endBackgroundExecution { backgroundExecutionCoordinator?.end() }
    }

    func advanceRequestGeneration() {
        requestGeneration &+= 1
    }

    func cancelActiveToolExecution() {
        activeToolExecutionTask?.cancel()
        activeToolExecutionTask = nil
        activeToolExecutionID = nil
    }

    func beginNewStreamCallbackEpoch() {
        streamCallbackEpoch &+= 1
        streamCallbackAttempt = 1
        invalidatedStreamCallbackAttempts.removeAll(keepingCapacity: true)
    }

    func beginStreamCallbackAttempt(invalidatingCurrentAttempt: Bool) {
        if invalidatingCurrentAttempt, streamCallbackAttempt > 0 {
            invalidatedStreamCallbackAttempts.insert(streamCallbackAttempt)
        }
        streamCallbackAttempt &+= 1
    }

    private func currentStreamCallbackToken() -> ChatStreamCallbackToken {
        ChatStreamCallbackToken(epoch: streamCallbackEpoch, attempt: streamCallbackAttempt)
    }

    private func isValidStreamCallbackToken(_ token: ChatStreamCallbackToken) -> Bool {
        // A single state-queue operation can emit a delta and then invalidate its
        // attempt. Validate only after that operation has finished.
        stateQueue.sync {
            token.epoch == streamCallbackEpoch &&
                !invalidatedStreamCallbackAttempts.contains(token.attempt)
        }
    }

    func deliverOnMainIfValid(_ deliver: @escaping @MainActor (ChatService) -> Void) {
        let token = currentStreamCallbackToken()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isValidStreamCallbackToken(token) else { return }
            deliver(self)
        }
    }

    func deliverResponseMetadata(_ metadata: ChatResponseMetadata) {
        let token = currentStreamCallbackToken()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.isValidStreamCallbackToken(token) {
                self.onResponseMetadata?(metadata)
            } else if let round = metadata.generationRound, round.endedAt != nil,
                      self.stateQueue.sync(execute: { token.epoch == self.streamCallbackEpoch }) {
                // Retrying invalidates text callbacks, not the completed attempt's measurements.
                self.onResponseMetadata?(ChatResponseMetadata(generationRound: round))
            }
        }
    }

    func deliverError(_ error: Error) {
        deliverOnMainIfValid { $0.onError?(error) }
    }

    func isCurrentRequestGeneration(_ generation: UInt64) -> Bool {
        !stream.isCancelled && activeToolLoopContext?.requestGeneration == generation
    }

    func isCurrentRequestGenerationAsync(_ generation: UInt64) async -> Bool {
        await withCheckedContinuation { continuation in
            stateQueue.async { [weak self] in
                continuation.resume(returning: self?.isCurrentRequestGeneration(generation) == true)
            }
        }
    }

    func captureGenerationMetadata(_ dictionary: [String: Any], eventType: String? = nil) {
        guard var round = stream.pendingResponseMetadata.generationRound else { return }
        let previous = round
        round.absorb(dictionary, eventType: eventType)
        let type = (dictionary["type"] as? String) ?? eventType ?? ""
        let delta = dictionary["delta"] as? [String: Any]
        let choices = dictionary["choices"] as? [[String: Any]] ?? []
        let hasToolOutput = type == "response.function_call_arguments.delta"
            || (dictionary["item"] as? [String: Any])?["type"] as? String == "function_call"
            || (dictionary["content_block"] as? [String: Any])?["type"] as? String == "tool_use"
            || delta?["type"] as? String == "input_json_delta"
            || choices.contains { ($0["delta"] as? [String: Any])?["tool_calls"] != nil }
        if hasToolOutput, round.firstOutputAt == nil { round.firstOutputAt = Date() }
        guard round != previous else { return }
        stream.pendingResponseMetadata.generationRound = round
        deliverResponseMetadata(stream.pendingResponseMetadata)
    }

    func markGenerationOutput() {
        guard var round = stream.pendingResponseMetadata.generationRound, round.firstOutputAt == nil else { return }
        round.firstOutputAt = Date()
        stream.pendingResponseMetadata.generationRound = round
        deliverResponseMetadata(stream.pendingResponseMetadata)
    }

    @discardableResult
    func markGenerationRoundEnded(outcome: String) -> Bool {
        guard var round = stream.pendingResponseMetadata.generationRound, round.endedAt == nil else { return false }
        round.endedAt = Date()
        round.outcome = outcome
        stream.pendingResponseMetadata.generationRound = round
        return true
    }

    func finishGenerationRound(outcome: String) {
        guard markGenerationRoundEnded(outcome: outcome) else { return }
        deliverResponseMetadata(stream.pendingResponseMetadata)
    }

    func mergeResponseMetadata(_ update: ChatResponseMetadata) {
        stream.pendingResponseMetadata.merge(update)
        deliverResponseMetadata(stream.pendingResponseMetadata)
    }

    func failCurrentStreamWithServerError(
        _ message: String,
        statusCode: Int? = nil,
        includeHTTPStatus: Bool = true
    ) {
        let resolvedStatusCode = includeHTTPStatus ? (statusCode ?? stream.httpStatusCode) : statusCode
        failCurrentStream(with: ChatNetworkError.serverError(
            statusCode: resolvedStatusCode,
            message: message
        ))
    }

    func failCurrentStream(with error: Error) {
        if let error = error as? URLError, activeStreamRequest != nil {
            connectionReporter(ServerConnectionObservation(
                baseURL: configurationProvider.apiBaseURL, errorCode: error.code
            ))
        }
        finishGenerationRound(outcome: "error")
        stream.isCancelled = true
        teardownActiveStream()
        deliverError(error)
    }

    func emitDelta(_ piece: String, marksPrimaryOutput: Bool = true) {
        guard !stream.isCancelled else { return }
        waitMonitor?.markResponseProgress()
        updateLongWaitNotice(nil)
        if !piece.isEmpty && piece != ChatThinkFence.openLine && piece != ChatThinkFence.closeLine { markGenerationOutput() }
        deliverOnMainIfValid { $0.onDelta?(piece) }
        if marksPrimaryOutput {
            stream.sawAnyPrimaryAssistantToken = true
        }
    }

    func emitSegment(_ segment: AssistantStreamSegment, marksPrimaryOutput: Bool) {
        guard !stream.isCancelled else { return }
        waitMonitor?.markResponseProgress()
        updateLongWaitNotice(nil)
        markGenerationOutput()
        deliverOnMainIfValid { $0.onSegment?(segment) }
        if marksPrimaryOutput {
            stream.sawAnyPrimaryAssistantToken = true
        }
    }

    func emitStreamFinishedOnce() {
        guard !stream.isCancelled else { return }
        finishStreamOrRunPendingTools()
    }

    func finishStreamOrRunPendingTools() {
        guard !stream.isCancelled, !stream.isToolContinuationStarting else { return }
        finishGenerationRound(outcome: "completed")
        recordCurrentOpenAIResponsesOutputItemsIfNeeded()
        if shouldRunToolLoopInsteadOfFinishing() {
            runPendingToolCallsAndContinue()
            return
        }
        guard !stream.isCancelled, !stream.streamFinishedEmitted else { return }
        stream.streamFinishedEmitted = true
        teardownActiveStream(cancelAuthorizations: false)
        deliverOnMainIfValid { $0.onStreamFinished?() }
    }

    func emitToolActivity(_ activity: ChatToolActivity) {
        deliverOnMainIfValid { $0.onToolActivity?(activity) }
    }

    func emitToolActivity(_ activity: ChatToolActivity, requestGeneration: UInt64) {
        stateQueue.async { [weak self] in
            guard let self, self.isCurrentRequestGeneration(requestGeneration) else { return }
            self.emitToolActivity(activity)
        }
    }
}
