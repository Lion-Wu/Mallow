//
//  ChatViewModel+Drafts.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

enum ChatTurnDraftValidation {
    case accepted(text: String, imageAttachments: [ChatImageAttachment])
    case unsupportedImageInputContext
    case empty
}

@MainActor
extension ChatViewModel {
    var hasQueuedDrafts: Bool { queuedDraftCoordinator.hasDrafts }

    func shouldWarnAboutUnsupportedImageInput(for draft: QueuedChatDraft) -> Bool {
        queuedDraftUnsupportedImagePolicy().shouldWarn(about: draft)
    }

    func queuedDraft(id: UUID) -> QueuedChatDraft? {
        queuedDraftCoordinator.draft(id: id)
    }

    func requestUnsupportedImageConfirmationForQueuedDraft(id: UUID) {
        queuedDraftCoordinator.requestUnsupportedImageConfirmation(
            for: id,
            policy: queuedDraftUnsupportedImagePolicy()
        )
    }

    func dismissUnsupportedImageConfirmationForQueuedDraft() {
        queuedDraftCoordinator.dismissUnsupportedImageConfirmation()
    }

    func queuedDraftCanSendAsTextOnly(id: UUID) -> Bool {
        queuedDraftCoordinator.canSendAsTextOnly(id: id)
    }

    @discardableResult
    func enqueueCurrentDraft() -> Bool {
        guard let draft = currentComposerDraft() else { return false }
        queuedDraftCoordinator.enqueue(draft)
        clearComposerDraft()
        scheduleQueuedDraftAutostartIfNeeded()
        return true
    }

    func removeQueuedDraft(id: UUID) {
        queuedDraftCoordinator.remove(id: id)
        scheduleQueuedDraftAutostartIfNeeded()
    }

    func editQueuedDraft(id: UUID) {
        guard let draft = queuedDraftCoordinator.beginEditing(id: id) else { return }
        userMessage = draft.text
        pendingImageAttachments = draft.imageAttachments
        editingBaseMessageID = draft.editingBaseMessageID
    }

    func moveQueuedDrafts(fromOffsets: IndexSet, toOffset: Int) {
        queuedDraftCoordinator.move(fromOffsets: fromOffsets, toOffset: toOffset)
        scheduleQueuedDraftAutostartIfNeeded()
    }

    @discardableResult
    func sendQueuedDraftNow(id: UUID, ignoringUnsupportedImageInputs: Bool = true) -> Bool {
        guard ensureModelReadyForSending() else { return false }
        cancelQueuedDraftAutostart()

        let sendDecision = queuedDraftCoordinator.prepareManualSend(
            id: id,
            ignoringUnsupportedImageInputs: ignoringUnsupportedImageInputs,
            policy: queuedDraftUnsupportedImagePolicy()
        )
        guard case let .send(draft) = sendDecision else { return false }

        if hasActiveTextRequest {
            cancelCurrentRequest(autostartQueuedDraft: false)
        }

        let didSend = send(
            draft: draft,
            ignoringUnsupportedImageInputs: ignoringUnsupportedImageInputs,
            clearComposerAfterSend: false
        )
        queuedDraftCoordinator.removeAfterSend(id: id, didSend: didSend)
        return didSend
    }

    @discardableResult
    func sendMessage(ignoringUnsupportedImageInputs: Bool = false) -> Bool {
        guard let draft = currentComposerDraft() else { return false }
        return send(
            draft: draft,
            ignoringUnsupportedImageInputs: ignoringUnsupportedImageInputs,
            clearComposerAfterSend: true
        )
    }

    @discardableResult
    func send(
        draft: QueuedChatDraft,
        ignoringUnsupportedImageInputs: Bool,
        clearComposerAfterSend: Bool
    ) -> Bool {
        guard ensureModelReadyForSending(), !sending else { return false }
        syncChatConfigurationFromSettingsIfNeeded()

        let supportsImageInputs = currentModelSupportsImageInput()
        let hasImageContext = activeBranchContainsImageInputs(includePending: !draft.imageAttachments.isEmpty)
        guard case let .accepted(trimmedText, attachments) = validateTurnDraft(
            draft,
            supportsImageInputs: supportsImageInputs,
            hasImageInputContext: hasImageContext,
            ignoringUnsupportedImageInputs: ignoringUnsupportedImageInputs
        ) else {
            return false
        }

        cancelQueuedDraftAutostart()
        textRequestRuntime.retry.reset()
        ensureMessageTreeInitializedIfNeeded()

        let parentMessage: ChatMessage?
        var shouldClearEditingBaseMessageID = false
        if let baseID = draft.editingBaseMessageID,
           let base = chatSession.messages.first(where: { $0.id == baseID }) {
            parentMessage = base.parentMessage
            shouldClearEditingBaseMessageID = clearComposerAfterSend
        } else {
            parentMessage = activeBranchMessages().last
        }

        let userMsg = ChatMessage(
            content: trimmedText,
            imageAttachments: attachments,
            isUser: true,
            isActive: true,
            createdAt: Date(),
            session: chatSession
        )
        userMsg.parentMessage = parentMessage
        if let parentMessage {
            parentMessage.activeChildMessageID = userMsg.id
        } else {
            chatSession.activeRootMessageID = userMsg.id
        }
        chatSession.messages.append(userMsg)
        if chatSession.title.isEmpty, !trimmedText.isEmpty {
            chatSession.title = trimmedText
        }

        clearToolActivities()
        if shouldClearEditingBaseMessageID {
            editingBaseMessageID = nil
        }
        chatSession.registerMessageActivity(userMsg)
        invalidateAllCaches()
        messageStructureDidChange.send(())
        persistSession(reason: .immediate)

        textRequestRuntime.finalizeActiveAssistantMessage(in: chatSession, reason: "superseded", finishedAt: Date())
        textRequestRuntime.markActive(pendingParentMessageID: userMsg.id)
        if clearComposerAfterSend {
            clearQueuedDraftEditingState()
            clearComposerDraft()
        }

        let realtimeTTSActive = realtimeNarrationCoordinator.startPreparedStreamIfNeeded()
        startStreaming(
            messages: activeBranchMessages(),
            isVoiceMode: realtimeTTSActive || audioManager.isRealtimeMode,
            includeImagesInUserContent: supportsImageInputs
        )
        return true
    }

    @discardableResult
    func sendRealtimeVoiceMessage(_ text: String, imageAttachments: [ChatImageAttachment] = []) -> Bool {
        guard ensureModelReadyForSending() else { return false }
        let supportsImageInputs = currentModelSupportsImageInput()
        let capturedAttachments = Array(imageAttachments.prefix(ChatImageAttachmentLimits.maximumAttachmentCount))
        if !supportsImageInputs && (!capturedAttachments.isEmpty || activeBranchContainsImageInputs(includePending: false)) {
            requestDidFail.send(.validation(NSLocalizedString(
                "VOICE_IMAGE_CONVERSATION_UNSUPPORTED",
                value: "Voice mode cannot send this conversation because it contains images, but the selected model only accepts text.",
                comment: "Shown when realtime voice mode cannot send because the selected model does not support image input"
            )))
            return false
        }

        let draft = QueuedChatDraft(text: text, imageAttachments: supportsImageInputs ? capturedAttachments : [])
        guard !draft.isEmpty else { return false }

        prepareRealtimeTTSForNextAssistant()
        let didSend = send(
            draft: draft,
            ignoringUnsupportedImageInputs: false,
            clearComposerAfterSend: false
        )
        if !didSend {
            realtimeNarrationCoordinator.cancelPreparedAssistant()
        }
        return didSend
    }

    func validateTurnDraft(
        _ draft: QueuedChatDraft,
        supportsImageInputs: Bool,
        hasImageInputContext: Bool,
        ignoringUnsupportedImageInputs: Bool
    ) -> ChatTurnDraftValidation {
        let trimmedText = draft.trimmedText
        guard !trimmedText.isEmpty || !draft.imageAttachments.isEmpty else { return .empty }
        if hasImageInputContext && !supportsImageInputs && !ignoringUnsupportedImageInputs {
            return .unsupportedImageInputContext
        }
        let attachments = supportsImageInputs ? draft.imageAttachments : []
        guard !trimmedText.isEmpty || !attachments.isEmpty else { return .empty }
        return .accepted(text: trimmedText, imageAttachments: attachments)
    }

    func beginEditUserMessage(_ message: ChatMessage) {
        guard message.isUser else { return }
        userMessage = message.content
        pendingImageAttachments = message.imageAttachments
        editingBaseMessageID = message.id
    }

    func cancelEditing() {
        if queuedDraftCoordinator.restoreEditedDraft() {
            clearComposerDraft()
            scheduleQueuedDraftAutostartIfNeeded()
            return
        }
        clearComposerDraft()
    }

    func clearQueuedDraftEditingState() {
        queuedDraftCoordinator.clearEditing()
    }

    func cancelQueuedDraftAutostart() {
        queuedDraftAutostartTask?.cancel()
        queuedDraftAutostartTask = nil
    }

    func scheduleQueuedDraftAutostartIfNeeded() {
        guard isModelReady else {
            cancelQueuedDraftAutostart()
            return
        }
        let autostartDecision = queuedDraftCoordinator.prepareAutostart(
            hasActiveTextRequest: hasActiveTextRequest,
            policy: queuedDraftUnsupportedImagePolicy()
        )
        cancelQueuedDraftAutostart()
        guard case let .start(draft) = autostartDecision else { return }

        queuedDraftAutostartTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            defer { self.queuedDraftAutostartTask = nil }
            guard self.isModelReady, !self.hasActiveTextRequest, self.queuedDrafts.first?.id == draft.id else { return }

            let didSend = self.send(
                draft: draft,
                ignoringUnsupportedImageInputs: false,
                clearComposerAfterSend: false
            )
            self.queuedDraftCoordinator.removeAutostartedDraft(id: draft.id, didSend: didSend)
        }
    }

    func clearComposerDraft() {
        userMessage = ""
        pendingImageAttachments = []
        editingBaseMessageID = nil
    }

    private func queuedDraftUnsupportedImagePolicy() -> ChatQueuedDraftUnsupportedImagePolicy {
        ChatQueuedDraftUnsupportedImagePolicy(
            supportsImageInputs: currentModelSupportsImageInput(),
            activeBranchContainsImageInputs: activeBranchContainsImageInputs(includePending: false)
        )
    }

    private func currentComposerDraft() -> QueuedChatDraft? {
        let draft = QueuedChatDraft(
            text: userMessage,
            imageAttachments: pendingImageAttachments,
            editingBaseMessageID: editingBaseMessageID
        )
        return draft.isEmpty ? nil : draft
    }
}
