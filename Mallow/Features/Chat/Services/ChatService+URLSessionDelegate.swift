//
//  ChatService+URLSessionDelegate.swift
//  Mallow
//
//  Created by OpenAI on 2026.06.14.
//

import Foundation

extension ChatService {
    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let activeRequest = activeStreamRequest, dataTask === activeRequest.task else {
            completionHandler(.cancel)
            return
        }
        waitMonitor?.markConnectionEstablished()
        if let http = response as? HTTPURLResponse {
            connectionReporter(ServerConnectionObservation(baseURL: configurationProvider.apiBaseURL))
            stream.httpStatusCode = http.statusCode
            let mimeType = http.mimeType?.lowercased()
            stream.isNonSSEJSONResponse = (200...299).contains(http.statusCode)
                && (mimeType == "application/json" || mimeType?.hasSuffix("+json") == true)
            if var round = stream.pendingResponseMetadata.generationRound {
                round.providerFields["http_status"] = .number(Double(http.statusCode))
                let metricHeaders = ["x-request-id", "request-id", "openai-processing-ms", "x-processing-ms", "server-timing"]
                var headers: [String: JSONValue] = [:]
                for (key, value) in http.allHeaderFields {
                    let name = String(describing: key).lowercased()
                    if metricHeaders.contains(name) || name.hasPrefix("x-ratelimit-") {
                        headers[name] = .string(String(describing: value))
                    }
                }
                if !headers.isEmpty { round.providerFields["response_headers"] = .object(headers) }
                stream.pendingResponseMetadata.generationRound = round
                deliverResponseMetadata(stream.pendingResponseMetadata)
            }
            if !(200...299).contains(http.statusCode) {
                stream.errorResponseData.removeAll(keepingCapacity: true)
            }
        }
        completionHandler(.allow)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData _: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend _: Int64
    ) {
        guard let activeRequest = activeStreamRequest, task === activeRequest.task, totalBytesSent > 0 else { return }
        waitMonitor?.markConnectionEstablished()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let activeRequest = activeStreamRequest, dataTask === activeRequest.task, !stream.isCancelled else { return }
        let activeEndpoint = activeRequest.endpoint
        waitMonitor?.markConnectionEstablished()

        if let status = stream.httpStatusCode, !(200...299).contains(status) {
            if stream.errorResponseData.count < errorBodyCaptureLimit {
                stream.errorResponseData.append(data.prefix(errorBodyCaptureLimit - stream.errorResponseData.count))
            }
            return
        }

        if !stream.isConfirmedSSEStream && stream.successResponseData.count < successBodyCaptureLimit {
            stream.successResponseData.append(data.prefix(successBodyCaptureLimit - stream.successResponseData.count))
        }

        if stream.isNonSSEJSONResponse {
            return
        }

        guard case let .frames(frames) = stream.sseParser.append(data) else {
            failCurrentStream(with: ChatNetworkError.serverError(
                statusCode: nil,
                message: NSLocalizedString("PROVIDER_STREAM_PAYLOAD_TOO_LARGE", value: "Stream payload exceeded safety limit", comment: "Shown when streamed SSE data exceeds the configured memory safety cap")
            ))
            return
        }

        if !frames.isEmpty, !stream.isConfirmedSSEStream {
            stream.isConfirmedSSEStream = true
            stream.successResponseData.removeAll(keepingCapacity: false)
        }

        for frame in frames {
            guard !stream.isCancelled, activeStreamRequest?.task === activeRequest.task else { return }
            if frame.isDone {
                guard !stream.isToolContinuationStarting else { return }
                stream.sseParser.clearPendingEventType()
                flushOpenAIChatCompletionsPendingOutput()
                if shouldGatePromptTools() {
                    handlePromptToolFinish()
                    return
                }
                if shouldRunToolLoopInsteadOfFinishing() {
                    runPendingToolCallsAndContinue()
                    return
                }
                guard !stream.isCancelled else { return }
                if stream.lmStudio.newFormatActive && stream.lmStudio.sentThinkOpen && !stream.lmStudio.sentThinkClose {
                    emitDelta(ChatThinkFence.closeLine, marksPrimaryOutput: false)
                    stream.lmStudio.sentThinkClose = true
                }
                if stream.hasAnyPrimaryAssistantToken {
                    emitStreamFinishedOnce()
                    stopWatchdog()
                }
                return
            }

            guard let jsonData = frame.jsonData else { continue }
            let dictionary = (try? JSONSerialization.jsonObject(with: jsonData)) as? [String: Any]
            if let dictionary {
                let sequence = streamPayloadExtractor.sseSequenceNumber(from: dictionary)
                let previous = stream.openAIResponses.lastProcessedSSESequenceNumber
                if activeEndpoint.style == .openAIResponses, let sequence, let previous, sequence <= previous {
                    // The reducer also ignores replayed events; their metadata must not regress the round.
                } else {
                    captureGenerationMetadata(dictionary, eventType: frame.eventType)
                }
            }

            switch activeEndpoint.style {
            case .openAIResponses, .openAIChatCompletions:
                if let dictionary, handleOpenAICompatibleStreamPayload(
                    jsonData,
                    parsedDictionary: dictionary,
                    fallbackType: frame.eventType
                ) {
                    stream.sseParser.clearPendingEventType()
                }

            case .anthropicMessages:
                if let anthropicEvent = try? decoder.decode(AnthropicStreamEvent.self, from: jsonData),
                   anthropicEvent.type != nil {
                    stream.sseParser.clearPendingEventType()
                    handleAnthropicStreamEvent(anthropicEvent)
                }

            case .lmStudioRESTV1:
                if let lmStudioEvent = try? decoder.decode(LMStudioChatStreamEvent.self, from: jsonData) {
                    handleLMStudioStreamEvent(lmStudioEvent, fallbackType: frame.eventType)
                    stream.sseParser.clearPendingEventType()
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let activeRequest = activeStreamRequest, task === activeRequest.task else { return }
        stopWatchdog()
        let activeStyle = activeRequest.endpoint.style
        let completedCleanly = error == nil && stream.httpStatusCode.map { (200...299).contains($0) } != false
        if activeStyle == .openAIChatCompletions, completedCleanly {
            flushOpenAIChatCompletionsPendingOutput()
        }
        let decision = ChatStreamCompletionRecovery.decide(
            isCancelled: stream.isCancelled,
            httpStatusCode: stream.httpStatusCode,
            error: error,
            errorResponseData: stream.errorResponseData,
            successResponseData: stream.successResponseData,
            sawAnyPrimaryAssistantToken: stream.hasAnyPrimaryAssistantToken,
            hasPendingToolCalls: shouldRunToolLoopInsteadOfFinishing(),
            activeStyle: activeStyle,
            pendingLMStudioStreamErrorMessage: stream.lmStudio.pendingStreamErrorMessage,
            bufferedResponseParser: bufferedResponseParser,
            streamPayloadExtractor: streamPayloadExtractor
        )

        let responseData = stream.errorResponseData.isEmpty ? stream.successResponseData : stream.errorResponseData
        if let dictionary = (try? JSONSerialization.jsonObject(with: responseData)) as? [String: Any] {
            captureGenerationMetadata(dictionary)
        }
        if let metadata = decision.metadata {
            mergeResponseMetadata(metadata)
        }

        switch decision.outcome {
        case .ignore:
            activeStreamRequest = nil
            backgroundExecutionCoordinator?.end()
            return
        case let .recoveredText(text):
            if shouldRunRecoveredPromptToolCall(text) { return }
            emitRecoveredText(text, style: activeStyle)
            backgroundExecutionCoordinator?.end()
        case let .serverError(statusCode, message):
            if retryLMStudioRequestWithoutPreviousResponseIDIfNeeded(statusCode: statusCode, message: message) { return }
            failCurrentStream(with: ChatNetworkError.serverError(statusCode: statusCode, message: message))
        case let .networkError(error):
            failCurrentStream(with: error)
        case .emptyResponse:
            failCurrentStream(with: ChatNetworkError.emptyResponse)
        }
    }

    @MainActor
    func cancelActiveStreamForManualRetry() -> Bool {
        let metadata: ChatResponseMetadata? = stateQueue.sync {
            guard activeStreamRequest != nil else { return nil }
            markGenerationRoundEnded(outcome: "stopped")
            let snapshot = stream.pendingResponseMetadata
            stream.isCancelled = true
            beginStreamCallbackAttempt(invalidatingCurrentAttempt: true)
            teardownActiveStream()
            return snapshot
        }
        guard let metadata else { return false }
        onResponseMetadata?(metadata)
        return true
    }

    private func emitRecoveredText(_ text: String, style: ChatRequestStyle) {
        switch style {
        case .openAIResponses:
            emitSegment(.text(id: nil, text: text), marksPrimaryOutput: true)
            emitStreamFinishedOnce()
        case .openAIChatCompletions:
            let actions = openAICompatibleStreamReducer.reduceRecoveredOutputText(text, state: &stream.openAICompatible)
            applyOpenAICompatibleStreamActions(actions)
        case .anthropicMessages, .lmStudioRESTV1:
            emitDelta(text)
            emitStreamFinishedOnce()
        }
    }

    private func shouldRunRecoveredPromptToolCall(_ text: String) -> Bool {
        guard shouldGatePromptTools() else { return false }
        let calls = ChatPromptToolProtocol.parseToolCalls(
            from: text,
            provider: activeStreamRequest?.endpoint.provider
        )
        guard !calls.isEmpty else { return false }
        resetPromptToolGate()
        appendPendingToolCalls(calls)
        guard shouldRunToolLoopInsteadOfFinishing() else {
            emitStreamFinishedOnce()
            return true
        }
        runPendingToolCallsAndContinue()
        return true
    }

    static func isLMStudioMissingPreviousResponseError(statusCode: Int?, message: String) -> Bool {
        guard statusCode == 400 else { return false }
        let normalized = message.lowercased()
        if normalized.contains("previous_response_not_found") {
            return true
        }
        guard normalized.contains("previous_response_id") else { return false }
        return normalized.contains("could not find stored response") ||
            normalized.contains("automatically deleted") ||
            normalized.contains("invalid_value")
    }

    private func retryLMStudioRequestWithoutPreviousResponseIDIfNeeded(
        statusCode: Int?,
        message: String
    ) -> Bool {
        guard Self.isLMStudioMissingPreviousResponseError(statusCode: statusCode, message: message),
              var context = activeToolLoopContext,
              context.previousResponseID != nil,
              !context.didRetryWithoutPreviousResponseID,
              context.endpoint.style == .lmStudioRESTV1 else {
            return false
        }

        context.previousResponseID = nil
        context.didRetryWithoutPreviousResponseID = true
        do {
            let body = try requestBodyBuilder.buildRequestBodyData(
                model: context.model,
                messagePayload: context.currentPayload.messages,
                developerPrompt: context.developerPrompt,
                endpoint: context.endpoint,
                apiAdvancedSettings: configurationProvider.apiAdvancedSettings,
                toolUseSettings: configurationProvider.toolUseSettings,
                toolDefinitions: context.toolRegistry.definitions,
                previousResponseID: nil,
                thinkingCapability: configurationProvider.thinkingCapability,
                thinkingOption: configurationProvider.thinkingOption
            )
            let continuationSeed = stream.pendingResponseMetadata.continuationSeed
            resetStreamState(mode: .activeRequestRetry)
            activeToolLoopContext = context
            stream.isCancelled = false
            mergeResponseMetadata(ChatResponseMetadata(
                continuationSeed: continuationSeed,
                requestUsedPreviousResponseID: false
            ))
            startStreaming(endpoint: context.endpoint, requestBodyData: body, toolRegistry: context.toolRegistry)
            return true
        } catch {
            return false
        }
    }
}
