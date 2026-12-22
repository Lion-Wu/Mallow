//
//  ChatViewModel.swift
//  Mallow
//
//  Created by Lion Wu on 2024/1/18.
//

import Combine
import Foundation

enum ChatRequestFailure: Sendable {
    case validation(String)
    case stream(String)
}

enum ChatBranchRestartIntent: Equatable, Sendable {
    case regenerate(messageID: UUID)
    case retry(errorMessageID: UUID)

    var messageID: UUID {
        switch self {
        case .regenerate(let messageID): messageID
        case .retry(let errorMessageID): errorMessageID
        }
    }
}

struct ChatBranchRestartConfirmation: Equatable, Sendable {
    let intent: ChatBranchRestartIntent
    let userMessageID: UUID
    let canContinueTextOnly: Bool
}

enum ChatBranchRestartRequestResult: Equatable, Sendable {
    case started
    case requiresUnsupportedImageConfirmation(ChatBranchRestartConfirmation)
    case unavailable
}

@MainActor
final class ChatComposerTextState: ObservableObject {
    private struct Snapshot: Equatable {
        var text: String = ""
        var externalRevision: UInt64 = 0
    }

    @Published private var snapshot = Snapshot()

    var text: String { snapshot.text }
    var externalRevision: UInt64 { snapshot.externalRevision }

    func updateFromEditor(_ text: String) {
        guard snapshot.text != text else { return }
        snapshot = Snapshot(text: text, externalRevision: snapshot.externalRevision)
    }

    func replaceText(_ text: String) {
        guard snapshot.text != text else { return }
        snapshot = Snapshot(text: text, externalRevision: snapshot.externalRevision &+ 1)
    }
}

@MainActor
final class ChatViewModel: ObservableObject {
    struct MessageContentUpdate: Sendable {
        let messageID: UUID
        let fingerprint: ContentFingerprint
    }

    private struct StreamAttemptRetryCheckpoint {
        let messageID: UUID?
        let content: String
        let assistantSegments: [ChatAssistantSegment]
        let openAIResponsesConversationItems: [JSONValue]
        let toolActivityPlacements: [ChatToolActivityPlacement]
        let characterCount: Int
        let activeToolActivities: [ChatToolActivity]
        let messageToolActivityPlacements: [ChatToolActivityPlacement]
        let telemetry: ChatAssistantStreamTelemetryRetryCheckpoint
    }

    private struct BranchRestartContext {
        let intent: ChatBranchRestartIntent
        let targetUserMessage: ChatMessage
        let requestMessages: [ChatMessage]
        let reason: String
    }

    private enum AssistantStreamUpdate {
        case delta(String)
        case segment(AssistantStreamSegment)
    }

    // MARK: - Published State
    let composerTextState = ChatComposerTextState()
    var userMessage: String {
        get { composerTextState.text }
        set { composerTextState.replaceText(newValue) }
    }
    @Published var pendingImageAttachments: [ChatImageAttachment] = []
    @Published var queuedDraftCoordinator = ChatQueuedDraftCoordinator()
    @Published var isLoading: Bool = false
    @Published var isPriming: Bool = false
    @Published private(set) var isRetrying: Bool = false
    @Published private(set) var retryAttempt: Int = 0
    @Published private(set) var retryLastError: String? = nil
    @Published private(set) var longWaitNotice: ChatStreamLongWaitNotice?
    @Published private(set) var isToolContinuationLoading: Bool = false
    @Published private(set) var toolActivities: [ChatToolActivity] = []
    @Published private(set) var messageToolActivityPlacements: [UUID: [ChatToolActivityPlacement]] = [:]
    @Published var chatSession: ChatSession

    var messageToolActivities: [UUID: [ChatToolActivity]] {
        messageToolActivityPlacements.mapValues { $0.map(\.activity) }
    }

    @Published var editingBaseMessageID: UUID? = nil
    var isEditing: Bool { editingBaseMessageID != nil }
    var isEditingQueuedDraft: Bool { queuedDraftCoordinator.isEditing }
    var isEditingComposerDraft: Bool { isEditing || isEditingQueuedDraft }
    var queuedDrafts: [QueuedChatDraft] { queuedDraftCoordinator.drafts }
    var pendingUnsupportedImageQueuedDraftID: UUID? { queuedDraftCoordinator.pendingUnsupportedImageDraftID }

    // MARK: - Dependencies & State
    let textRequestRuntime: ChatTextRequestRuntime
    private var chatConfiguration: ChatServiceConfiguration { textRequestRuntime.configuration }
    private let runtimeConfigurationResolver: ChatRuntimeConfigurationResolver
    private let settingsManager: SettingsManager
    private var modelCatalogSubscription: AnyCancellable?
    private let reachability: ServerReachabilityMonitor
    let audioManager: GlobalAudioManager
    private weak var sessionPersistence: (any ChatSessionPersisting)?

    private var branchMessagesCache: [ChatMessage] = []
    private var branchMessagesCacheCount = -1
    private var messageLookupCache: [UUID: ChatMessage] = [:]
    private var messageLookupCacheCount = -1

    var sending: Bool { textRequestRuntime.sending }
    var hasActiveTextRequest: Bool { textRequestRuntime.hasActiveTextRequest }

    let realtimeNarrationCoordinator: ChatRealtimeNarrationCoordinator
    private(set) var streamingAssistantMessageID: UUID? {
        get { textRequestRuntime.streamingAssistantMessageID }
        set {
            guard textRequestRuntime.streamingAssistantMessageID != newValue else { return }
            objectWillChange.send()
            textRequestRuntime.streamingAssistantMessageID = newValue
        }
    }
    var queuedDraftAutostartTask: Task<Void, Never>?
    private var streamAttemptRetryCheckpoint: StreamAttemptRetryCheckpoint?

    // Emits content fingerprint updates (e.g., streaming deltas) to drive targeted UI refreshes.
    let messageContentDidChange = PassthroughSubject<MessageContentUpdate, Never>()
    /// Emits when messages are appended or their presentation-relevant structure changes.
    /// This deliberately does not mean that the selected conversation branch changed.
    let messageStructureDidChange = PassthroughSubject<Void, Never>()
    /// Emits only when the active branch selection/topology changes.
    let branchDidChange = PassthroughSubject<Void, Never>()
    /// Distinguishes rejected drafts from failed streams so voice mode selects the correct recovery flow.
    let requestDidFail = PassthroughSubject<ChatRequestFailure, Never>()

    // MARK: - Init
    init(
        chatSession: ChatSession,
        settingsManager: SettingsManager,
        reachability: ServerReachabilityMonitor,
        audioManager: GlobalAudioManager,
        chatService: ChatStreamingService? = nil,
        chatServiceFactory: ((ChatServiceConfiguration) -> ChatStreamingService)? = nil,
        sessionPersistence: (any ChatSessionPersisting)? = nil
    ) {
        self.chatSession = chatSession
        self.settingsManager = settingsManager
        let resolvedRuntimeConfiguration = ChatRuntimeConfigurationResolver(settingsManager: settingsManager)
        self.runtimeConfigurationResolver = resolvedRuntimeConfiguration
        let initialChatConfiguration = resolvedRuntimeConfiguration.currentConfiguration()
        let resolvedChatServiceFactory = chatServiceFactory ?? { configuration in
            ChatService(configurationProvider: configuration, connectionReporter: { observation in
                DispatchQueue.main.async {
                    reachability.record(observation, for: .chat)
                }
            })
        }
        self.textRequestRuntime = ChatTextRequestRuntime(
            configuration: initialChatConfiguration,
            service: chatService,
            serviceFactory: resolvedChatServiceFactory
        )
        self.reachability = reachability
        self.audioManager = audioManager
        self.realtimeNarrationCoordinator = ChatRealtimeNarrationCoordinator(audioManager: audioManager)
        self.sessionPersistence = sessionPersistence

        textRequestRuntime.bindActivityState { [weak self] isLoading, isPriming in
            guard let self else { return }
            if self.isLoading != isLoading { self.isLoading = isLoading }
            if self.isPriming != isPriming { self.isPriming = isPriming }
        }
        textRequestRuntime.bindRetryState { [weak self] state in
            guard let self else { return }
            if self.isRetrying != state.isRetrying { self.isRetrying = state.isRetrying }
            if self.retryAttempt != state.retryAttempt { self.retryAttempt = state.retryAttempt }
            if self.retryLastError != state.retryLastError { self.retryLastError = state.retryLastError }
        }
        ensureMessageTreeInitializedIfNeeded()
        bindStreamingSession()
        modelCatalogSubscription = settingsManager.$readyChatModelCatalog
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
                self?.scheduleQueuedDraftAutostartIfNeeded()
            }
    }

    deinit {
        queuedDraftAutostartTask?.cancel()
    }

    func didApplyStoredMessageChanges() {
        invalidateAllCaches()
        let messageIDs = Set(chatSession.messages.map(\.id))
        messageToolActivityPlacements = messageToolActivityPlacements.filter { messageIDs.contains($0.key) }
        messageStructureDidChange.send(())
        branchDidChange.send(())
    }

    // MARK: - Public API for the realtime overlay
    func prepareRealtimeTTSForNextAssistant() {
        realtimeNarrationCoordinator.prepareNextAssistant()
    }

    var hasPendingImageAttachments: Bool { !pendingImageAttachments.isEmpty }
    var isModelReady: Bool { settingsManager.isChatModelReady }

    @discardableResult
    func ensureModelReadyForSending() -> Bool {
        guard isModelReady else {
            requestDidFail.send(.validation(ChatNetworkError.modelInformationUnavailable.localizedDescription))
            return false
        }
        return true
    }

    func removePendingImageAttachment(id: UUID) { pendingImageAttachments.removeAll { $0.id == id } }

    func currentModelSupportsImageInput() -> Bool { runtimeConfigurationResolver.supportsImageInput(fallbackModelIdentifier: chatConfiguration.modelIdentifier) }

    func currentModelThinkingCapability() -> ModelThinkingCapability? { runtimeConfigurationResolver.thinkingCapability(fallbackModelIdentifier: chatConfiguration.modelIdentifier) }

    func currentThinkingOption() -> ModelThinkingOption? { runtimeConfigurationResolver.selectedThinkingOption(fallbackModelIdentifier: chatConfiguration.modelIdentifier) }

    func setCurrentThinkingOption(_ option: ModelThinkingOption) {
        runtimeConfigurationResolver.setSelectedThinkingOption(
            option,
            fallbackModelIdentifier: chatConfiguration.modelIdentifier
        )
        syncChatConfigurationFromSettingsIfNeeded()
        objectWillChange.send()
    }

    func activeBranchContainsImageInputs(includePending: Bool = true) -> Bool {
        if includePending && !pendingImageAttachments.isEmpty { return true }
        return activeBranchMessages().contains(where: \.hasImageAttachments)
    }

    func shouldWarnAboutUnsupportedImageInputBeforeSending() -> Bool {
        guard !currentModelSupportsImageInput() else { return false }
        let hasDraft = !userMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImageAttachments.isEmpty
        return hasDraft && activeBranchContainsImageInputs(includePending: true)
    }

    // MARK: - Chat service wiring

    private func bindStreamingSession() {
        textRequestRuntime.bindStreamingHandlers(ChatStreamingHandlers(
            onDelta: { [weak self] piece in
                guard let self else { return }
                self.handleAssistantStreamUpdate(.delta(piece))
                self.realtimeNarrationCoordinator.appendDelta(piece)
            },
            onSegment: { [weak self] segment in
                self?.handleAssistantStreamUpdate(.segment(segment))
            },
            onOpenAIResponsesConversationItems: { [weak self] items in
                self?.handleOpenAIResponsesConversationItems(items)
            },
            onError: { [weak self] error in
                self?.handleChatServiceError(error)
            },
            onResponseMetadata: { [weak self] metadata in
                self?.handleResponseMetadata(metadata)
            },
            onToolActivity: { [weak self] activity in
                self?.handleToolActivity(activity)
            },
            onLongWaitNotice: { [weak self] notice in
                self?.longWaitNotice = notice
            },
            onStreamFinished: { [weak self] in
                self?.handleChatStreamFinished()
            }
        ))
    }

    private func handleResponseMetadata(_ metadata: ChatResponseMetadata) {
        if metadata.requestUsedPreviousResponseID != nil,
           let userMessage = activeBranchMessages().last(where: \.isUser),
           ChatAssistantStreamTelemetryCoordinator.applyRequestTransportMetadata(metadata, to: userMessage) {
            persistSession(reason: .throttled)
        }
        if let id = textRequestRuntime.currentAssistantMessageID, let message = messageLookup()[id] {
            textRequestRuntime.telemetry.applyGenerationRounds(to: message)
            persistSession(reason: .throttled)
        }
    }

    private func handleChatServiceError(_ error: Error) {
        guard hasActiveTextRequest || isToolContinuationLoading else { return }
        longWaitNotice = nil
        let now = Date()
        let errorText = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        isToolContinuationLoading = false

        if let incomplete = error as? ChatIncompleteResponseError {
            restoreIncompleteResponse(incomplete)
            completeChatServiceError(incomplete, now: now)
            return
        }

        if textRequestRuntime.retry.shouldAutoRetry(after: error) {
            scheduleAutoRetry(after: error, errorText: errorText)
            return
        }

        completeChatServiceError(error, now: now)
    }

    private func restoreIncompleteResponse(_ error: ChatIncompleteResponseError) {
        rollbackStreamAttemptRetryCheckpointIfNeeded()
        if error.metadata.hasAnyValue {
            textRequestRuntime.telemetry.mergeServerMetadata(error.metadata)
            handleResponseMetadata(error.metadata)
        }
        for segment in error.segments {
            handleAssistantStreamUpdate(.segment(segment))
        }
    }

    private func completeChatServiceError(_ error: Error, now: Date = Date()) {
        streamAttemptRetryCheckpoint = nil
        let completion = textRequestRuntime.completeAfterError(error, in: chatSession, now: now)

        if !completion.errorText.isEmpty {
            requestDidFail.send(.stream(completion.errorText))
        }
        clearProcessingToolActivitiesFromMessages()
        clearTerminalToolActivitiesAfterDelay()
        attachTerminalErrorMessage(from: completion)

        // A failed text attempt does not complete the narration. Keep its segmenter,
        // playback cursor, and play/pause intent until retry, completion, or cancellation.
        applyDeferredChatConfigurationIfNeeded()
        scheduleQueuedDraftAutostartIfNeeded()
    }

    private func attachTerminalErrorMessage(from completion: ChatTextRequestTerminalCompletion) {
        let err = completion.errorMessage
        if let interrupted = completion.interruptedMessage {
            err.parentMessage = interrupted
            interrupted.activeChildMessageID = err.id
        } else if let parentID = completion.pendingParentMessageID,
                  let parent = messageLookup()[parentID] {
            err.parentMessage = parent
            parent.activeChildMessageID = err.id
        }
        chatSession.messages.append(err)
        chatSession.registerMessageActivity(err)
        invalidateAllCaches()
        messageStructureDidChange.send(())
        persistSession(reason: .immediate)
    }

    private func handleChatStreamFinished() {
        longWaitNotice = nil
        isToolContinuationLoading = false
        streamAttemptRetryCheckpoint = nil
        textRequestRuntime.completeSuccessfully(in: chatSession, finishedAt: Date())
        clearProcessingToolActivitiesFromMessages()
        clearToolActivities()

        persistSession(reason: .immediate)
        realtimeNarrationCoordinator.finishActiveStream(flushingBufferedText: true)

        applyDeferredChatConfigurationIfNeeded()
        scheduleQueuedDraftAutostartIfNeeded()
    }

    private func handleToolActivity(_ activity: ChatToolActivity) {
        longWaitNotice = nil
        if activity.phase == .generating {
            textRequestRuntime.retry.clearStateAfterProgressIfNeeded()
        } else if activity.phase == .requested {
            textRequestRuntime.retry.reset()
        }
        if activity.phase == .processing {
            isToolContinuationLoading = true
            return
        }

        let message = ensureAssistantMessageForToolActivity()
        toolActivities.upsert(activity)
        guard let message else { return }

        var placements = messageToolActivityPlacements[message.id] ?? []
        if let index = placements.firstIndex(where: { $0.id == activity.id }) {
            placements[index].activity = activity
        } else {
            placements.append(makeToolActivityPlacement(activity, in: message))
        }
        messageToolActivityPlacements[message.id] = placements

        let persistentPlacements = placements.filter { $0.activity.phase.isPersistentToolTracePhase }
        if message.toolActivityPlacements != persistentPlacements {
            message.toolActivityPlacements = persistentPlacements
            persistSession(reason: .throttled)
        }
        if activity.phase.isPersistentToolTracePhase {
            captureStreamAttemptRetryCheckpoint()
        }
        let fingerprint = ContentFingerprint.make(message.renderFingerprintSource)
        chatSession.refreshSidebarPreviewIfLatest(message)
        messageContentDidChange.send(.init(messageID: message.id, fingerprint: fingerprint))
    }

    private func handleOpenAIResponsesConversationItems(_ items: [JSONValue]) {
        guard canAcceptAssistantDelta,
              let message = ensureAssistantMessageForToolActivity(),
              message.openAIResponsesConversationItems != items else {
            return
        }
        message.openAIResponsesConversationItems = items
        captureStreamAttemptRetryCheckpoint()
        persistSession(reason: .immediate)
    }

    func resolveToolAuthorization(requestID: String, allowed: Bool) {
        textRequestRuntime.streamingSession.resolveToolAuthorization(requestID: requestID, allowed: allowed)
    }

    func clearToolActivities() {
        isToolContinuationLoading = false
        toolActivities.removeAll()
    }

    private func captureStreamAttemptRetryCheckpoint() {
        let messageID = textRequestRuntime.currentAssistantMessageID ?? streamingAssistantMessageID
        let message = messageID.flatMap { messageLookup()[$0] }
        streamAttemptRetryCheckpoint = StreamAttemptRetryCheckpoint(
            messageID: message?.id,
            content: message?.content ?? "",
            assistantSegments: message?.assistantSegments ?? [],
            openAIResponsesConversationItems: message?.openAIResponsesConversationItems ?? [],
            toolActivityPlacements: message?.toolActivityPlacements ?? [],
            characterCount: message?.characterCount ?? 0,
            activeToolActivities: toolActivities,
            messageToolActivityPlacements: message.flatMap { messageToolActivityPlacements[$0.id] } ?? [],
            telemetry: textRequestRuntime.telemetry.makeRetryCheckpoint()
        )
    }

    private func rollbackStreamAttemptRetryCheckpointIfNeeded() {
        guard let checkpoint = streamAttemptRetryCheckpoint else { return }
        textRequestRuntime.telemetry.restoreRetryCheckpoint(checkpoint.telemetry)
        let messageID = checkpoint.messageID ?? textRequestRuntime.currentAssistantMessageID ?? streamingAssistantMessageID
        var didChange = toolActivities != checkpoint.activeToolActivities
        toolActivities = checkpoint.activeToolActivities

        guard let messageID, let message = messageLookup()[messageID] else { return }

        if messageToolActivityPlacements[messageID] != checkpoint.messageToolActivityPlacements {
            messageToolActivityPlacements[messageID] = checkpoint.messageToolActivityPlacements.isEmpty
                ? nil
                : checkpoint.messageToolActivityPlacements
            didChange = true
        }

        didChange = didChange ||
            message.content != checkpoint.content ||
            message.assistantSegments != checkpoint.assistantSegments ||
            message.openAIResponsesConversationItems != checkpoint.openAIResponsesConversationItems ||
            message.toolActivityPlacements != checkpoint.toolActivityPlacements ||
            message.characterCount != checkpoint.characterCount
        guard didChange else { return }

        message.content = checkpoint.content
        message.assistantSegments = checkpoint.assistantSegments
        message.openAIResponsesConversationItems = checkpoint.openAIResponsesConversationItems
        message.toolActivityPlacements = checkpoint.toolActivityPlacements
        let fingerprint = ContentFingerprint.make(message.renderFingerprintSource)
        if streamingAssistantMessageID == message.id {
            textRequestRuntime.streamingAssistantFingerprint = fingerprint
        }
        chatSession.refreshSidebarPreviewIfLatest(message)
        messageContentDidChange.send(.init(messageID: message.id, fingerprint: fingerprint))
        persistSession(reason: .immediate)
    }

    @discardableResult
    private func clearProcessingToolActivitiesFromMessages() -> Bool {
        var changedMessageIDs = Set<UUID>()

        if toolActivities.contains(where: { !$0.phase.isPersistentToolTracePhase }) {
            toolActivities.removeAll { !$0.phase.isPersistentToolTracePhase }
        }

        for messageID in Array(messageToolActivityPlacements.keys) {
            let placements = messageToolActivityPlacements[messageID] ?? []
            let filtered = placements.filter { $0.activity.phase.isPersistentToolTracePhase }
            guard filtered.count != placements.count else { continue }
            messageToolActivityPlacements[messageID] = filtered.isEmpty ? nil : filtered
            changedMessageIDs.insert(messageID)
        }

        guard !changedMessageIDs.isEmpty else { return false }
        let lookup = messageLookup()
        for messageID in changedMessageIDs {
            guard let message = lookup[messageID] else { continue }
            let fingerprint = ContentFingerprint.make(message.renderFingerprintSource)
            chatSession.refreshSidebarPreviewIfLatest(message)
            messageContentDidChange.send(.init(messageID: message.id, fingerprint: fingerprint))
        }
        return true
    }

    private func makeToolActivityPlacement(_ activity: ChatToolActivity, in message: ChatMessage) -> ChatToolActivityPlacement {
        let assistantSegments = message.assistantSegments
        if !assistantSegments.isEmpty {
            return ChatToolActivityPlacementResolver.placement(for: activity, assistantSegments: assistantSegments)
        }
        let parts = message.content.extractThinkParts()
        return ChatToolActivityPlacementResolver.placement(for: activity, bodyText: parts.body, reasoningText: parts.think)
    }

    private func clearTerminalToolActivitiesAfterDelay() {
        guard !toolActivities.isEmpty else { return }
        let snapshot = toolActivities
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard let self, self.toolActivities == snapshot else { return }
            self.toolActivities.removeAll()
        }
    }

    private func ensureStreamingAssistantMessage(
        initialContent: String,
        now: Date
    ) -> (message: ChatMessage, didCreate: Bool) {
        if let id = textRequestRuntime.currentAssistantMessageID, let existing = messageLookup()[id] {
            return (existing, false)
        }

        let message = ChatMessage(
            content: initialContent,
            isUser: false,
            isActive: true,
            createdAt: now,
            session: chatSession
        )
        let parent: ChatMessage?
        if let parentID = textRequestRuntime.pendingAssistantParentMessageID,
           let resolved = messageLookup()[parentID] {
            parent = resolved
            textRequestRuntime.pendingAssistantParentMessageID = nil
        } else {
            parent = activeBranchMessages().last
        }

        if let parent {
            message.parentMessage = parent
            parent.activeChildMessageID = message.id
        } else {
            chatSession.activeRootMessageID = message.id
        }
        chatSession.messages.append(message)
        chatSession.registerMessageActivity(message)
        invalidateAllCaches()
        messageStructureDidChange.send(())
        textRequestRuntime.currentAssistantMessageID = message.id
        return (message, true)
    }

    private func ensureAssistantMessageForToolActivity() -> ChatMessage? {
        if let id = textRequestRuntime.currentAssistantMessageID, let existing = messageLookup()[id] {
            return existing
        }
        guard isPriming || isLoading || sending else { return nil }

        let (message, didCreate) = ensureStreamingAssistantMessage(initialContent: "", now: Date())
        if didCreate {
            streamingAssistantMessageID = message.id
            textRequestRuntime.streamingAssistantFingerprint = ContentFingerprint.make("")
            textRequestRuntime.applyStreamMetadata(to: message)
            textRequestRuntime.telemetry.resetStreamingPersistenceState()
            persistSession(reason: .immediate)
        }
        return message
    }

    private func handleAssistantStreamUpdate(_ update: AssistantStreamUpdate) {
        guard canAcceptAssistantDelta else { return }
        if longWaitNotice != nil { longWaitNotice = nil }
        if isToolContinuationLoading { isToolContinuationLoading = false }
        clearProcessingToolActivitiesFromMessages()
        textRequestRuntime.retry.clearStateAfterProgressIfNeeded()

        let initialContent: String
        switch update {
        case let .delta(piece): initialContent = piece
        case .segment: initialContent = ""
        }

        let (message, didCreate) = ensureStreamingAssistantMessage(initialContent: initialContent, now: Date())
        let previousFingerprint = (streamingAssistantMessageID == message.id)
            ? textRequestRuntime.streamingAssistantFingerprint
            : nil

        let fingerprint: ContentFingerprint
        let addedCharacterCount: Int

        switch update {
        case let .delta(piece):
            if !didCreate, !piece.isEmpty {
                message.content += piece
            }
            fingerprint = didCreate
                ? ContentFingerprint.make(piece)
                : (previousFingerprint?.appending(piece) ?? ContentFingerprint.make(message.content))
            addedCharacterCount = piece.count

        case let .segment(segment):
            message.appendAssistantSegment(segment)
            let baseFingerprint = didCreate
                ? ContentFingerprint.make("")
                : (previousFingerprint ?? ContentFingerprint.make(message.content))
            let segmentComponent: String
            switch segment {
            case let .reasoning(id, text):
                segmentComponent = "\u{1D}reasoning:\(id ?? ""):\(text)"
                addedCharacterCount = text.count
            case let .text(id, text):
                segmentComponent = "\u{1D}text:\(id ?? ""):\(text)"
                addedCharacterCount = text.count
                if !text.isEmpty {
                    realtimeNarrationCoordinator.appendDelta(text)
                }
            case .tool:
                segmentComponent = ""
                addedCharacterCount = 0
            }
            fingerprint = baseFingerprint.appending(segmentComponent)
        }

        streamingAssistantMessageID = message.id
        textRequestRuntime.streamingAssistantFingerprint = fingerprint
        textRequestRuntime.applyStreamMetadata(to: message)
        textRequestRuntime.activity.markAssistantDeltaStarted()

        // Keep the persisted sidebar projection in the same transaction as the
        // streamed message content. The UI event remains after persistence.
        chatSession.refreshSidebarPreviewIfLatest(message)
        if didCreate {
            textRequestRuntime.telemetry.resetStreamingPersistenceState()
            persistSession(reason: .immediate)
        } else if textRequestRuntime.telemetry.shouldForceImmediatePersist(afterAppending: addedCharacterCount) {
            persistSession(reason: .immediate)
        } else {
            // Preserve streamed content durability across app suspends/crashes without
            // reintroducing per-token synchronous writes.
            persistSession(reason: .throttled)
        }
        messageContentDidChange.send(.init(messageID: message.id, fingerprint: fingerprint))
    }

    private var canAcceptAssistantDelta: Bool {
        isPriming ||
        isLoading ||
        sending ||
        isToolContinuationLoading ||
        textRequestRuntime.currentAssistantMessageID != nil ||
        streamingAssistantMessageID != nil
    }

    /// Updates the configuration used by future requests.
    /// Active streams keep the snapshot they started with; settings edits are applied after they finish.
    func updateChatConfiguration(_ configuration: ChatServiceConfiguration) {
        let update = textRequestRuntime.streamingSession.updateConfiguration(
            configuration,
            isActiveTextRequest: hasActiveTextRequest
        )
        guard update.didApply else { return }

        objectWillChange.send()
        scheduleQueuedDraftAutostartIfNeeded()
    }

    func syncChatConfigurationFromSettingsIfNeeded() {
        updateChatConfiguration(runtimeConfigurationResolver.currentConfiguration())
    }

    private func applyDeferredChatConfigurationIfNeeded() {
        let update = textRequestRuntime.streamingSession.applyDeferredConfigurationIfIdle(
            isActiveTextRequest: hasActiveTextRequest
        )
        if update.didApply {
            objectWillChange.send()
        }
    }

    // MARK: - Persistence & Branch Cache

    func persistSession(reason: SessionPersistReason = .throttled) {
        sessionPersistence?.ensureSessionTracked(chatSession)
        sessionPersistence?.persist(session: chatSession, reason: reason)
    }

    func invalidateBranchMessagesCache() {
        branchMessagesCache = []
        branchMessagesCacheCount = -1
    }

    func invalidateAllCaches() {
        invalidateBranchMessagesCache()
        messageLookupCache = [:]
        messageLookupCacheCount = -1
    }

    func messageLookup() -> [UUID: ChatMessage] {
        let count = chatSession.messages.count
        if count == messageLookupCacheCount && !messageLookupCache.isEmpty {
            return messageLookupCache
        }
        let lookup = ChatMessageBranchResolver.messageLookup(in: chatSession)
        messageLookupCache = lookup
        messageLookupCacheCount = count
        return lookup
    }

    func activeBranchMessages() -> [ChatMessage] {
        let count = chatSession.messages.count
        if count == branchMessagesCacheCount && !branchMessagesCache.isEmpty {
            return branchMessagesCache
        }
        let resolution = ChatMessageBranchResolver.activeBranchMessages(
            in: chatSession,
            repairRootSelection: true
        )
        branchMessagesCache = resolution.messages
        branchMessagesCacheCount = count
        if resolution.didMutate {
            messageLookupCache = [:]
            messageLookupCacheCount = -1
            if resolution.didMutateBranch {
                invalidateBranchMessagesCache()
            }
            persistSession(reason: .immediate)
        }
        return resolution.messages
    }

    private func requestMessages(through message: ChatMessage) -> [ChatMessage]? {
        guard let messages = ChatMessageBranchResolver.messagesThrough(message, in: chatSession),
              messages.last?.id == message.id else {
            return nil
        }
        return messages
    }

    /// Exposes the cached active branch chain for UI rendering.
    func orderedMessagesCached() -> [ChatMessage] { activeBranchMessages() }

    func ensureMessageTreeInitializedIfNeeded() {
        guard !chatSession.messages.isEmpty, !sending else { return }

        let repair = ChatMessageBranchResolver.repairMessageTree(in: chatSession)
        var didMutate = repair.didMutate
        if finalizeDanglingActiveAssistantMessagesIfNeeded() {
            didMutate = true
        }
        guard didMutate else { return }

        if repair.didMutateBranch {
            invalidateBranchMessagesCache()
            branchDidChange.send(())
        }
        messageLookupCache = [:]
        messageLookupCacheCount = -1
        persistSession(reason: .immediate)
    }

    @discardableResult
    private func finalizeDanglingActiveAssistantMessagesIfNeeded(now: Date = Date()) -> Bool {
        guard !sending else { return false }
        var finalizedMessages: [ChatMessage] = []

        for message in chatSession.messages where !message.isUser && message.isActive {
            if textRequestRuntime.telemetry.finalizeDanglingActiveAssistantMessage(message, now: now) {
                finalizedMessages.append(message)
            }
        }

        if !finalizedMessages.isEmpty {
            appendInterruptionErrors(for: finalizedMessages, now: now)
            textRequestRuntime.activity.markInactive()
            invalidateAllCaches()
            messageStructureDidChange.send(())
            persistSession(reason: .immediate)
        }
        return !finalizedMessages.isEmpty
    }

    private func appendInterruptionErrors(for messages: [ChatMessage], now: Date) {
        for message in messages where message.finishReason == "cancelled" || message.finishReason == "stopped" {
            guard message.activeChildMessageID == nil, message.childMessages.isEmpty else { continue }
            let errorText = ChatAssistantStreamTelemetryCoordinator.interruptionDisplayText(for: message.finishReason)
            let error = ChatMessage(
                content: errorText,
                isUser: false,
                isError: true,
                isActive: false,
                createdAt: now,
                modelIdentifier: message.modelIdentifier,
                apiBaseURL: message.apiBaseURL,
                thinkingOptionRawValue: message.thinkingOptionRawValue,
                requestID: message.requestID,
                providerResponseID: message.providerResponseID,
                requestContextFingerprint: message.requestContextFingerprint,
                requestUsedPreviousResponseID: message.requestUsedPreviousResponseID,
                requestPreviousResponseID: message.requestPreviousResponseID,
                streamStartedAt: message.streamStartedAt,
                streamCompletedAt: now,
                finishReasonSource: ChatStreamMetricValueSource.local.rawValue,
                finishReason: message.finishReason,
                errorDescription: errorText,
                session: chatSession,
                parentMessage: message
            )
            message.activeChildMessageID = error.id
            chatSession.messages.append(error)
        }
    }

    // MARK: - Streaming & Branch Control

    func startStreaming(
        messages currentMessages: [ChatMessage],
        isVoiceMode: Bool,
        includeImagesInUserContent: Bool
    ) {
        longWaitNotice = nil
        prepareAssistantStreamDestination(for: currentMessages)
        let developerPrompt = runtimeConfigurationResolver.developerPrompt(isVoiceMode: isVoiceMode)
        textRequestRuntime.recordStreamStart(
            using: currentMessages,
            includeImagesInUserContent: includeImagesInUserContent
        )
        captureStreamAttemptRetryCheckpoint()
        textRequestRuntime.streamingSession.fetchStreamedData(
            messages: currentMessages,
            developerPrompt: developerPrompt,
            includeImagesInUserContent: includeImagesInUserContent
        )
    }

    /// A request ending in an assistant message continues that same message.
    /// Requests ending in a user message keep the existing new-assistant path.
    private func prepareAssistantStreamDestination(for messages: [ChatMessage]) {
        guard let assistant = messages.last(where: { !$0.isError }), !assistant.isUser else { return }
        textRequestRuntime.currentAssistantMessageID = assistant.id
        textRequestRuntime.interruptedAssistantMessageID = nil
        textRequestRuntime.pendingAssistantParentMessageID = nil
        streamingAssistantMessageID = assistant.id
        textRequestRuntime.streamingAssistantFingerprint = ContentFingerprint.make(assistant.renderFingerprintSource)
    }

    func invalidateForDeletion() {
        sessionPersistence = nil
        modelCatalogSubscription?.cancel()
        modelCatalogSubscription = nil
        cancelQueuedDraftAutostart()
        longWaitNotice = nil
        isToolContinuationLoading = false
        streamAttemptRetryCheckpoint = nil
        if sending || isLoading || isPriming || isToolContinuationLoading {
            _ = textRequestRuntime.cancelCurrentRequest(in: chatSession, finishedAt: Date())
        } else {
            textRequestRuntime.streamingSession.cancelStreaming()
        }
        clearToolActivities()
        realtimeNarrationCoordinator.finishActiveStream(flushingBufferedText: false)
    }

    func cancelCurrentRequest(autostartQueuedDraft: Bool = true) {
        guard sending || isLoading || isPriming || isToolContinuationLoading else { return }
        longWaitNotice = nil
        isToolContinuationLoading = false
        streamAttemptRetryCheckpoint = nil
        cancelQueuedDraftAutostart()
        let completion = textRequestRuntime.cancelCurrentRequest(in: chatSession, finishedAt: Date())

        attachTerminalErrorMessage(from: completion)
        clearProcessingToolActivitiesFromMessages()
        clearToolActivities()

        realtimeNarrationCoordinator.finishActiveStream(flushingBufferedText: false)

        applyDeferredChatConfigurationIfNeeded()
        if autostartQueuedDraft {
            scheduleQueuedDraftAutostartIfNeeded()
        }
    }

    @discardableResult
    func regenerateSystemMessage(
        _ message: ChatMessage,
        ignoringUnsupportedImageInputs: Bool = false
    ) -> ChatBranchRestartRequestResult {
        guard !sending, ensureModelReadyForSending() else { return .unavailable }
        syncChatConfigurationFromSettingsIfNeeded()
        ensureMessageTreeInitializedIfNeeded()
        guard !message.isUser,
              let parent = message.parentMessage,
              let requestMessages = requestMessages(through: parent) else {
            return .unavailable
        }

        return startBranchRestart(
            BranchRestartContext(
                intent: .regenerate(messageID: message.id),
                targetUserMessage: parent,
                requestMessages: requestMessages,
                reason: "regenerate"
            ),
            ignoringUnsupportedImageInputs: ignoringUnsupportedImageInputs
        )
    }

    @discardableResult
    func retry(
        afterErrorMessage errorMessage: ChatMessage,
        ignoringUnsupportedImageInputs: Bool = false
    ) -> ChatBranchRestartRequestResult {
        guard !sending, ensureModelReadyForSending() else { return .unavailable }
        syncChatConfigurationFromSettingsIfNeeded()
        ensureMessageTreeInitializedIfNeeded()
        guard !errorMessage.isUser,
              errorMessage.isError,
              let errorLineage = ChatMessageBranchResolver.messagesThrough(errorMessage, in: chatSession),
              let precedingUser = errorLineage.dropLast().last(where: \.isUser),
              let destination = errorMessage.parentMessage,
              let requestMessages = requestMessages(through:
                !destination.isUser && destination.hasAssistantContinuationContent
                    ? destination : precedingUser
              ) else {
            return .unavailable
        }

        return startBranchRestart(
            BranchRestartContext(
                intent: .retry(errorMessageID: errorMessage.id),
                targetUserMessage: precedingUser,
                requestMessages: requestMessages,
                reason: "retry"
            ),
            ignoringUnsupportedImageInputs: ignoringUnsupportedImageInputs
        )
    }

    @discardableResult
    func continueBranchRestart(_ intent: ChatBranchRestartIntent) -> ChatBranchRestartRequestResult {
        guard let message = messageLookup()[intent.messageID] else { return .unavailable }
        switch intent {
        case .regenerate:
            return regenerateSystemMessage(message, ignoringUnsupportedImageInputs: true)
        case .retry:
            return retry(afterErrorMessage: message, ignoringUnsupportedImageInputs: true)
        }
    }

    @discardableResult
    func beginEditUserMessage(id: UUID) -> Bool {
        guard let message = messageLookup()[id], message.isUser else { return false }
        beginEditUserMessage(message)
        return editingBaseMessageID == id
    }

    private func startBranchRestart(
        _ context: BranchRestartContext,
        ignoringUnsupportedImageInputs: Bool
    ) -> ChatBranchRestartRequestResult {
        let supportsImageInputs = currentModelSupportsImageInput()
        let restartDraft = QueuedChatDraft(
            id: context.targetUserMessage.id,
            text: context.targetUserMessage.content,
            imageAttachments: context.targetUserMessage.imageAttachments,
            createdAt: context.targetUserMessage.createdAt
        )
        let hasImageContext = context.requestMessages.contains { $0.isUser && $0.hasImageAttachments }
        switch validateTurnDraft(
            restartDraft,
            supportsImageInputs: supportsImageInputs,
            hasImageInputContext: hasImageContext,
            ignoringUnsupportedImageInputs: ignoringUnsupportedImageInputs
        ) {
        case .unsupportedImageInputContext:
            return .requiresUnsupportedImageConfirmation(ChatBranchRestartConfirmation(
                intent: context.intent,
                userMessageID: context.targetUserMessage.id,
                canContinueTextOnly: !restartDraft.trimmedText.isEmpty
            ))
        case .empty:
            return .unavailable
        case .accepted:
            break
        }

        textRequestRuntime.prepareForBranchRestart(in: chatSession, reason: context.reason)
        persistSession(reason: .immediate)

        context.targetUserMessage.activeChildMessageID = nil
        invalidateBranchMessagesCache()
        branchDidChange.send(())
        textRequestRuntime.markActive(pendingParentMessageID: context.targetUserMessage.id)

        // Preserve the failed branch while continuing its received content in the selected version.
        let assistant = context.requestMessages.last.flatMap { $0.isUser ? nil : $0 }
        let destination = createPendingAssistantBranchPlaceholder(
            parent: context.targetUserMessage,
            continuing: assistant
        )
        var requestMessages = context.requestMessages
        if assistant != nil {
            requestMessages[requestMessages.count - 1] = destination
        }
        startStreaming(
            messages: requestMessages,
            isVoiceMode: audioManager.isRealtimeMode,
            includeImagesInUserContent: supportsImageInputs
        )
        return .started
    }

    @discardableResult
    private func createPendingAssistantBranchPlaceholder(
        parent: ChatMessage,
        continuing assistant: ChatMessage? = nil
    ) -> ChatMessage {
        let placeholder = ChatMessage(
            content: assistant?.content ?? "",
            assistantSegments: assistant?.assistantSegments ?? [],
            openAIResponsesConversationItems: assistant?.openAIResponsesConversationItems ?? [],
            isUser: false,
            isActive: true,
            createdAt: Date(),
            toolActivityPlacements: assistant?.toolActivityPlacements ?? [],
            session: chatSession
        )
        placeholder.parentMessage = parent
        if !placeholder.toolActivityPlacements.isEmpty {
            messageToolActivityPlacements[placeholder.id] = placeholder.toolActivityPlacements
        }
        parent.activeChildMessageID = placeholder.id
        chatSession.messages.append(placeholder)
        textRequestRuntime.currentAssistantMessageID = placeholder.id
        streamingAssistantMessageID = placeholder.id
        textRequestRuntime.streamingAssistantFingerprint = ContentFingerprint.make(placeholder.renderFingerprintSource)
        textRequestRuntime.pendingAssistantParentMessageID = nil
        chatSession.registerMessageActivity(placeholder)
        invalidateAllCaches()
        messageStructureDidChange.send(())
        persistSession(reason: .immediate)
        return placeholder
    }

    func switchToMessageVersion(_ message: ChatMessage) {
        guard !sending else { return }
        ensureMessageTreeInitializedIfNeeded()
        if let parent = message.parentMessage {
            parent.activeChildMessageID = message.id
        } else {
            chatSession.activeRootMessageID = message.id
        }
        invalidateBranchMessagesCache()
        branchDidChange.send(())
        persistSession(reason: .immediate)
    }

    // MARK: - Auto Retry (Text Streaming)

    @discardableResult
    func retryLongWaitingStream() -> Bool {
        guard ensureModelReadyForSending(),
              longWaitNotice != nil,
              hasActiveTextRequest || isToolContinuationLoading else {
            return false
        }

        longWaitNotice = nil
        guard textRequestRuntime.streamingSession.cancelActiveStreamForManualRetry() else {
            return false
        }

        textRequestRuntime.retry.reset()
        isToolContinuationLoading = false
        do {
            try restartCurrentTextRequestUsingLatestConfiguration()
            return true
        } catch {
            completeChatServiceError(error)
            return false
        }
    }

    private func scheduleAutoRetry(after error: Error, errorText: String) {
        textRequestRuntime.retry.cancelScheduledRetry()
        // Keep the request "active" so the Stop button remains visible.
        textRequestRuntime.activity.keepActiveForRetry()

        let plan = textRequestRuntime.retry.planRetry(after: error, errorText: errorText)
        textRequestRuntime.retry.scheduleRetry(after: plan.delay) { [weak self] in
            self?.performScheduledAutoRetry()
        }
    }

    @discardableResult
    func retryInterruptedAssistantStreamAfterFailure() -> Bool {
        guard let failure = activeBranchMessages().last, failure.isError else { return false }
        return retry(afterErrorMessage: failure) == .started
    }

    private func performScheduledAutoRetry() {
        guard isLoading || isPriming || sending || isToolContinuationLoading else {
            textRequestRuntime.retry.reset()
            return
        }
        do {
            try restartCurrentTextRequestUsingLatestConfiguration()
        } catch {
            completeChatServiceError(error)
        }
    }

    private func restartCurrentTextRequestUsingLatestConfiguration() throws {
        guard isModelReady else { throw ChatNetworkError.modelInformationUnavailable }
        let activeMessages = activeBranchMessages()
        guard let lastIndex = activeMessages.lastIndex(where: { !$0.isError }) else {
            throw ChatNetworkError.invalidRequestHistory
        }

        let lastMessage = activeMessages[lastIndex]
        var requestMessages = Array(activeMessages[...lastIndex])
        let supportsImageInputs = currentModelSupportsImageInput()
        // A retry may use new settings, but cannot silently remove inputs that
        // were included in the failed attempt. Explicit text-only sends stay valid.
        if textRequestRuntime.telemetry.activeIncludeImagesInUserContent,
           !supportsImageInputs,
           requestMessages.contains(where: { $0.isUser && $0.hasImageAttachments }) {
            throw ChatNetworkError.unsupportedImageInput
        }
        if !lastMessage.isUser {
            prepareAssistantStreamDestination(for: requestMessages)
            if !lastMessage.hasAssistantContinuationContent {
                guard let userIndex = requestMessages.dropLast().lastIndex(where: \.isUser) else {
                    throw ChatNetworkError.invalidRequestHistory
                }
                rollbackStreamAttemptRetryCheckpointIfNeeded()
                requestMessages = Array(requestMessages[...userIndex])
            }
        }

        textRequestRuntime.streamingSession.prepareConfigurationForRetry(runtimeConfigurationResolver.currentConfiguration())
        startStreaming(
            messages: requestMessages,
            isVoiceMode: audioManager.isRealtimeMode,
            includeImagesInUserContent: supportsImageInputs
        )
        persistSession(reason: .immediate)
    }

    // MARK: - Session Management
    func attach(session newSession: ChatSession) {
        guard chatSession.id == newSession.id, chatSession !== newSession else { return }
        chatSession = newSession
        invalidateAllCaches()
        ensureMessageTreeInitializedIfNeeded()
    }
}

extension Array where Element: Identifiable {
    mutating func upsert(_ element: Element) {
        if let index = firstIndex(where: { $0.id == element.id }) {
            self[index] = element
        } else {
            append(element)
        }
    }
}

enum ChatToolActivityPlacementResolver {
    static func placement(
        for activity: ChatToolActivity,
        assistantSegments: [ChatAssistantSegment]
    ) -> ChatToolActivityPlacement {
        guard let segmentIndex = assistantSegments.indices.last else {
            return ChatToolActivityPlacement(activity: activity, scope: .body, offset: 0)
        }
        let segment = assistantSegments[segmentIndex]
        let scope: ChatToolActivityScope = segment.kind == .reasoning ? .thinking : .body
        let aggregateOffset = assistantSegments.lazy
            .filter { $0.kind == segment.kind }
            .reduce(into: 0) { $0 += $1.text.count }
        return ChatToolActivityPlacement(
            activity: activity,
            scope: scope,
            offset: aggregateOffset,
            assistantSegmentAnchor: ChatAssistantSegmentAnchor(
                segmentIndex: segmentIndex,
                characterOffset: segment.text.count
            )
        )
    }

    static func placement(
        for activity: ChatToolActivity,
        bodyText: String,
        reasoningText: String?
    ) -> ChatToolActivityPlacement {
        let reasoningText = reasoningText ?? ""
        let trimmedBody = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedReasoning = reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBody.isEmpty, !trimmedReasoning.isEmpty {
            return ChatToolActivityPlacement(
                activity: activity,
                scope: .thinking,
                offset: reasoningText.count
            )
        }
        return ChatToolActivityPlacement(
            activity: activity,
            scope: .body,
            offset: bodyText.count,
            assistantSegmentAnchor: trimmedBody.isEmpty && trimmedReasoning.isEmpty
                ? ChatAssistantSegmentAnchor(segmentIndex: 0, characterOffset: 0)
                : nil
        )
    }
}
