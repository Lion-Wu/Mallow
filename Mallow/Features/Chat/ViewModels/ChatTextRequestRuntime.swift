//
//  ChatTextRequestRuntime.swift
//  Mallow
//
//  Created by Codex on 2026.06.14.
//

import Foundation

struct ChatTextRequestTerminalCompletion {
    let errorText: String
    let interruptedMessage: ChatMessage?
    let pendingParentMessageID: UUID?
    let errorMessage: ChatMessage
}

@MainActor
final class ChatTextRequestRuntime {
    let streamingSession: ChatStreamingSessionCoordinator
    let activity = ChatRequestActivityController()
    let retry = ChatStreamRetryCoordinator()
    var telemetry = ChatAssistantStreamTelemetryCoordinator()

    var streamingAssistantMessageID: UUID?
    var streamingAssistantFingerprint: ContentFingerprint?

    init(
        configuration: ChatServiceConfiguration,
        service: ChatStreamingService?,
        serviceFactory: @escaping (ChatServiceConfiguration) -> ChatStreamingService
    ) {
        self.streamingSession = ChatStreamingSessionCoordinator(
            configuration: configuration,
            service: service,
            serviceFactory: serviceFactory
        )
    }

    var configuration: ChatServiceConfiguration { streamingSession.configuration }
    var sending: Bool { activity.sending }
    var hasActiveTextRequest: Bool { activity.hasActiveTextRequest }

    var currentAssistantMessageID: UUID? {
        get { activity.currentAssistantMessageID }
        set { activity.currentAssistantMessageID = newValue }
    }

    var interruptedAssistantMessageID: UUID? {
        get { activity.interruptedAssistantMessageID }
        set { activity.interruptedAssistantMessageID = newValue }
    }

    var pendingAssistantParentMessageID: UUID? {
        get { activity.pendingAssistantParentMessageID }
        set { activity.pendingAssistantParentMessageID = newValue }
    }

    func bindStreamingHandlers(_ handlers: ChatStreamingHandlers) {
        var wrapped = handlers
        let downstreamMetadata = handlers.onResponseMetadata
        wrapped.onResponseMetadata = { [weak self] metadata in
            self?.telemetry.mergeServerMetadata(metadata)
            downstreamMetadata(metadata)
        }
        streamingSession.bindHandlers(wrapped)
    }

    func bindActivityState(_ onChange: @escaping (_ isLoading: Bool, _ isPriming: Bool) -> Void) {
        activity.onPublishedStateChange = onChange
        activity.publishCurrentState()
    }

    func bindRetryState(_ onChange: @escaping (ChatStreamRetryState) -> Void) {
        retry.onStateChange = onChange
        retry.publishCurrentState()
    }

    func markActive(pendingParentMessageID: UUID?) {
        activity.markActive(pendingParentMessageID: pendingParentMessageID)
    }

    func recordStreamStart(using messages: [ChatMessage], includeImagesInUserContent: Bool) {
        telemetry.recordStreamStart(
            using: messages,
            configuration: configuration,
            includeImagesInUserContent: includeImagesInUserContent
        )
    }

    func applyStreamMetadata(to message: ChatMessage) {
        telemetry.applyStreamMetadata(to: message, fallbackConfiguration: configuration)
    }

    @discardableResult
    func finalizeActiveAssistantMessage(
        in session: ChatSession,
        reason: String,
        finishedAt: Date,
        errorDescription: String? = nil
    ) -> ChatMessage? {
        let message = (currentAssistantMessageID ?? interruptedAssistantMessageID).flatMap { id in
            session.messages.first { $0.id == id }
        }
        let finalized = telemetry.finalizeActiveAssistantMessage(
            message,
            reason: reason,
            finishedAt: finishedAt,
            errorDescription: errorDescription,
            fallbackConfiguration: configuration
        )
        if streamingAssistantMessageID == finalized?.id {
            streamingAssistantMessageID = nil
            streamingAssistantFingerprint = nil
        }
        return finalized
    }

    func completeAfterError(
        _ error: Error,
        in session: ChatSession,
        now: Date = Date()
    ) -> ChatTextRequestTerminalCompletion {
        let activeTelemetry = telemetry.activeTelemetry
        let errorText = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)

        activity.markInactive()
        retry.reset()

        let errorMessage = telemetry.makeErrorMessage(
            errorText: errorText,
            fallbackErrorDescription: error.localizedDescription,
            createdAt: now,
            telemetry: activeTelemetry,
            fallbackConfiguration: configuration,
            session: session
        )
        let interrupted = finalizeActiveAssistantMessage(
            in: session,
            reason: "error",
            finishedAt: now,
            errorDescription: error.localizedDescription
        )
        if interrupted != nil { errorMessage.generationRounds = [] }
        interruptedAssistantMessageID = interrupted?.id
        currentAssistantMessageID = nil
        telemetry.resetStreamingPersistenceState()

        let pendingParentID = pendingAssistantParentMessageID
        pendingAssistantParentMessageID = nil

        return ChatTextRequestTerminalCompletion(
            errorText: errorText,
            interruptedMessage: interrupted,
            pendingParentMessageID: pendingParentID,
            errorMessage: errorMessage
        )
    }

    @discardableResult
    func completeSuccessfully(
        in session: ChatSession,
        finishedAt: Date = Date()
    ) -> ChatMessage? {
        let completedMessage = finalizeActiveAssistantMessage(
            in: session,
            reason: "completed",
            finishedAt: finishedAt
        )
        telemetry.resetStreamingPersistenceState()
        activity.markInactive()
        retry.reset()
        activity.clearAssistantTracking()
        return completedMessage
    }

    func cancelCurrentRequest(
        in session: ChatSession,
        finishedAt: Date = Date()
    ) -> ChatTextRequestTerminalCompletion {
        let activeTelemetry = telemetry.activeTelemetry
        let messageBeforeCancel = (currentAssistantMessageID ?? interruptedAssistantMessageID).flatMap { id in
            session.messages.first { $0.id == id }
        }
        let finishReason = (messageBeforeCancel?.hasAssistantOutput ?? false) ? "stopped" : "cancelled"
        let displayText = ChatAssistantStreamTelemetryCoordinator.interruptionDisplayText(for: finishReason)
        let pendingParentID = pendingAssistantParentMessageID

        retry.cancelScheduledRetry()
        streamingSession.cancelStreaming()

        let errorMessage = telemetry.makeErrorMessage(
            errorText: displayText,
            fallbackErrorDescription: displayText,
            createdAt: finishedAt,
            telemetry: activeTelemetry,
            fallbackConfiguration: configuration,
            session: session
        )
        errorMessage.finishReason = finishReason
        errorMessage.finishReasonSource = ChatStreamMetricValueSource.local.rawValue

        let interrupted = finalizeActiveAssistantMessage(
            in: session,
            reason: finishReason,
            finishedAt: finishedAt,
            errorDescription: displayText
        )
        if interrupted != nil { errorMessage.generationRounds = [] }
        activity.clearAssistantTracking()
        telemetry.resetStreamingPersistenceState()
        activity.markInactive()
        retry.reset()

        return ChatTextRequestTerminalCompletion(
            errorText: displayText,
            interruptedMessage: interrupted,
            pendingParentMessageID: pendingParentID,
            errorMessage: errorMessage
        )
    }

    func prepareForBranchRestart(
        in session: ChatSession,
        reason: String,
        finishedAt: Date = Date()
    ) {
        retry.reset()
        streamingSession.cancelStreaming()
        finalizeActiveAssistantMessage(in: session, reason: reason, finishedAt: finishedAt)
        activity.clearAssistantTracking()
    }
}
