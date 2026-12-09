//
//  ChatStreamingSessionCoordinator.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation

enum ChatStreamingConfigurationUpdate: Equatable {
    case unchanged
    case deferred
    case applied

    var didApply: Bool {
        self == .applied
    }
}

@MainActor
struct ChatStreamingHandlers {
    var onDelta: (String) -> Void = { _ in }
    var onSegment: (AssistantStreamSegment) -> Void = { _ in }
    var onOpenAIResponsesConversationItems: ([JSONValue]) -> Void = { _ in }
    var onError: (Error) -> Void = { _ in }
    var onResponseMetadata: (ChatResponseMetadata) -> Void = { _ in }
    var onToolActivity: (ChatToolActivity) -> Void = { _ in }
    var onLongWaitNotice: (ChatStreamLongWaitNotice?) -> Void = { _ in }
    var onStreamFinished: () -> Void = {}
}

@MainActor
final class ChatStreamingSessionCoordinator {
    typealias ServiceFactory = (ChatServiceConfiguration) -> ChatStreamingService

    private var service: ChatStreamingService?
    private var serviceGeneration: UInt64 = 0
    private let serviceFactory: ServiceFactory
    private(set) var configuration: ChatServiceConfiguration
    private var deferredConfiguration: ChatServiceConfiguration?
    private var handlers = ChatStreamingHandlers()

    init(
        configuration: ChatServiceConfiguration,
        service: ChatStreamingService?,
        serviceFactory: @escaping ServiceFactory
    ) {
        self.configuration = configuration
        self.serviceFactory = serviceFactory
        self.service = service
    }

    func bindHandlers(_ handlers: ChatStreamingHandlers) {
        self.handlers = handlers
        if let service {
            bind(service)
        }
    }

    func updateConfiguration(
        _ newConfiguration: ChatServiceConfiguration,
        isActiveTextRequest: Bool
    ) -> ChatStreamingConfigurationUpdate {
        guard newConfiguration != configuration else {
            deferredConfiguration = nil
            return .unchanged
        }

        if isActiveTextRequest {
            deferredConfiguration = newConfiguration
            return .deferred
        }

        applyConfiguration(newConfiguration)
        return .applied
    }

    func applyDeferredConfigurationIfIdle(isActiveTextRequest: Bool) -> ChatStreamingConfigurationUpdate {
        guard !isActiveTextRequest, let deferred = deferredConfiguration else { return .unchanged }
        guard deferred != configuration else {
            deferredConfiguration = nil
            return .unchanged
        }

        applyConfiguration(deferred)
        return .applied
    }

    func fetchStreamedData(
        messages: [ChatMessage],
        developerPrompt: String?,
        includeImagesInUserContent: Bool
    ) {
        let service = ensureService()
        service.fetchStreamedData(
            messages: messages,
            developerPrompt: developerPrompt,
            includeImagesInUserContent: includeImagesInUserContent
        )
    }

    /// Applies the latest settings after the previous transport has ended and before
    /// a replacement request is constructed.
    func prepareConfigurationForRetry(_ newConfiguration: ChatServiceConfiguration) {
        _ = updateConfiguration(newConfiguration, isActiveTextRequest: false)
    }

    func cancelActiveStreamForManualRetry() -> Bool {
        service?.cancelActiveStreamForManualRetry() == true
    }

    func cancelStreaming() {
        service?.cancelStreaming()
    }

    func resolveToolAuthorization(requestID: String, allowed: Bool) {
        service?.resolveToolAuthorization(requestID: requestID, allowed: allowed)
    }

    private func applyConfiguration(_ newConfiguration: ChatServiceConfiguration) {
        deferredConfiguration = nil
        configuration = newConfiguration
        // Configuration edits are metadata changes until a request actually starts.
        // Dropping the idle service here avoids rebuilding URLSession/queues for every
        // cached conversation whenever a setting changes.
        service = nil
        serviceGeneration &+= 1
    }

    private func ensureService() -> ChatStreamingService {
        if let service {
            return service
        }

        let service = serviceFactory(configuration)
        self.service = service
        bind(service)
        return service
    }

    private func bind(_ service: ChatStreamingService) {
        serviceGeneration &+= 1
        let generation = serviceGeneration
        service.onDelta = { [weak self] in guard self?.serviceGeneration == generation else { return }; self?.handlers.onDelta($0) }
        service.onSegment = { [weak self] in guard self?.serviceGeneration == generation else { return }; self?.handlers.onSegment($0) }
        service.onOpenAIResponsesConversationItems = { [weak self] in guard self?.serviceGeneration == generation else { return }; self?.handlers.onOpenAIResponsesConversationItems($0) }
        service.onError = { [weak self] in guard self?.serviceGeneration == generation else { return }; self?.handlers.onError($0) }
        service.onResponseMetadata = { [weak self] in guard self?.serviceGeneration == generation else { return }; self?.handlers.onResponseMetadata($0) }
        service.onToolActivity = { [weak self] in guard self?.serviceGeneration == generation else { return }; self?.handlers.onToolActivity($0) }
        service.onLongWaitNotice = { [weak self] in guard self?.serviceGeneration == generation else { return }; self?.handlers.onLongWaitNotice($0) }
        service.onStreamFinished = { [weak self] in guard self?.serviceGeneration == generation else { return }; self?.handlers.onStreamFinished() }
    }
}
