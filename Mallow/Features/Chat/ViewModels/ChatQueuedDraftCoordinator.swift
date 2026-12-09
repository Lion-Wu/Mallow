//
//  ChatQueuedDraftCoordinator.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation

struct ChatQueuedDraftUnsupportedImagePolicy: Equatable {
    let supportsImageInputs: Bool
    let activeBranchContainsImageInputs: Bool

    func shouldWarn(about draft: QueuedChatDraft) -> Bool {
        guard !draft.isEmpty, !supportsImageInputs else { return false }
        return !draft.imageAttachments.isEmpty || activeBranchContainsImageInputs
    }
}

enum ChatQueuedDraftSendDecision: Equatable {
    case missingDraft
    case needsUnsupportedImageConfirmation(UUID)
    case send(QueuedChatDraft)
}

enum ChatQueuedDraftAutostartDecision: Equatable {
    case idle
    case blockedByActiveRequest
    case needsUnsupportedImageConfirmation(UUID)
    case start(QueuedChatDraft)
}

struct ChatQueuedDraftCoordinator {
    private struct EditState {
        let draft: QueuedChatDraft
        let previousDraftID: UUID?
        let nextDraftID: UUID?
    }

    private(set) var drafts: [QueuedChatDraft] = []
    private(set) var pendingUnsupportedImageDraftID: UUID?
    private var editState: EditState?

    var hasDrafts: Bool { !drafts.isEmpty }
    var isEditing: Bool { editState != nil }

    func draft(id: UUID) -> QueuedChatDraft? {
        drafts.first { $0.id == id }
    }

    func canSendAsTextOnly(id: UUID) -> Bool {
        draft(id: id).map { !$0.trimmedText.isEmpty } ?? false
    }

    mutating func requestUnsupportedImageConfirmation(
        for id: UUID,
        policy: ChatQueuedDraftUnsupportedImagePolicy
    ) {
        guard let draft = draft(id: id) else {
            pendingUnsupportedImageDraftID = nil
            return
        }
        pendingUnsupportedImageDraftID = policy.shouldWarn(about: draft) ? id : nil
    }

    mutating func dismissUnsupportedImageConfirmation() {
        pendingUnsupportedImageDraftID = nil
    }

    mutating func enqueue(_ draft: QueuedChatDraft) {
        if let editState {
            var updated = draft
            updated.id = editState.draft.id
            updated.createdAt = editState.draft.createdAt
            insert(updated, previousDraftID: editState.previousDraftID, nextDraftID: editState.nextDraftID)
            self.editState = nil
        } else {
            drafts.append(draft)
        }
    }

    mutating func remove(id: UUID) {
        drafts.removeAll { $0.id == id }
        clearPendingUnsupportedImageConfirmation(matching: id)
    }

    mutating func beginEditing(id: UUID) -> QueuedChatDraft? {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return nil }
        let previousDraftID = index > 0 ? drafts[index - 1].id : nil
        let nextDraftID = index < drafts.count - 1 ? drafts[index + 1].id : nil
        let draft = drafts.remove(at: index)
        editState = EditState(draft: draft, previousDraftID: previousDraftID, nextDraftID: nextDraftID)
        clearPendingUnsupportedImageConfirmation(matching: id)
        return draft
    }

    mutating func move(fromOffsets: IndexSet, toOffset: Int) {
        drafts.move(fromOffsets: fromOffsets, toOffset: toOffset)
    }

    mutating func prepareManualSend(
        id: UUID,
        ignoringUnsupportedImageInputs: Bool,
        policy: ChatQueuedDraftUnsupportedImagePolicy
    ) -> ChatQueuedDraftSendDecision {
        guard let draft = draft(id: id) else { return .missingDraft }
        if policy.shouldWarn(about: draft) && !ignoringUnsupportedImageInputs {
            pendingUnsupportedImageDraftID = id
            return .needsUnsupportedImageConfirmation(id)
        }
        pendingUnsupportedImageDraftID = nil
        return .send(draft)
    }

    mutating func removeAfterSend(id: UUID, didSend: Bool) {
        guard didSend, let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        drafts.remove(at: index)
    }

    mutating func prepareAutostart(
        hasActiveTextRequest: Bool,
        policy: ChatQueuedDraftUnsupportedImagePolicy
    ) -> ChatQueuedDraftAutostartDecision {
        guard !hasActiveTextRequest else { return .blockedByActiveRequest }
        guard let draft = drafts.first else { return .idle }

        if policy.shouldWarn(about: draft) {
            pendingUnsupportedImageDraftID = draft.id
            return .needsUnsupportedImageConfirmation(draft.id)
        }

        clearPendingUnsupportedImageConfirmation(matching: draft.id)
        return .start(draft)
    }

    mutating func removeAutostartedDraft(id: UUID, didSend: Bool) {
        guard didSend, drafts.first?.id == id else { return }
        drafts.removeFirst()
    }

    mutating func restoreEditedDraft() -> Bool {
        guard let editState else { return false }
        insert(editState.draft, previousDraftID: editState.previousDraftID, nextDraftID: editState.nextDraftID)
        self.editState = nil
        return true
    }

    mutating func clearEditing() {
        editState = nil
    }

    private mutating func insert(_ draft: QueuedChatDraft, previousDraftID: UUID?, nextDraftID: UUID?) {
        if let nextDraftID, let index = drafts.firstIndex(where: { $0.id == nextDraftID }) {
            drafts.insert(draft, at: index)
        } else if let previousDraftID, let index = drafts.firstIndex(where: { $0.id == previousDraftID }) {
            drafts.insert(draft, at: min(index + 1, drafts.count))
        } else {
            drafts.append(draft)
        }
    }

    private mutating func clearPendingUnsupportedImageConfirmation(matching id: UUID) {
        if pendingUnsupportedImageDraftID == id {
            pendingUnsupportedImageDraftID = nil
        }
    }
}
