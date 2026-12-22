//
//  ChatSession.swift
//  Mallow
//
//  Created by Lion Wu on 2024.11.04.
//

import Foundation
import SwiftData

@Model
final class ChatSession {
    // MARK: - Identity
    var id: UUID

    // MARK: - Content
    /// Empty until the user names the chat or sends its first nonempty text.
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var lastMessageAt: Date?
    var lastMessageID: UUID?
    /// Kept empty for compatibility with the version 1 store.
    var sidebarPreviewText: String
    var activeRootMessageID: UUID?

    // MARK: - Relation
    @Relationship(deleteRule: .cascade) var messages: [ChatMessage]

    // Streaming changes identify their owning message as they happen. Keeping
    // this transient index avoids walking the complete relationship on every
    // throttled save of a long conversation.
    @Transient private var messagesNeedingTransientPersistence: [UUID: ChatMessage] = [:]
    @Transient private var didInitializeTransientPersistenceTracking = false

    // MARK: - Init
    init(title: String = "") {
        self.id = UUID()
        self.title = title
        self.createdAt = Date()
        self.updatedAt = Date()
        self.lastMessageAt = nil
        self.lastMessageID = nil
        self.sidebarPreviewText = ""
        self.activeRootMessageID = nil
        self.messages = []
    }
}

extension ChatSession {
    var displayTitle: String { AppLocalization.chatTitle(title) }

    /// Conversation activity time used for list sorting/grouping.
    /// Sidebar ordering should track message activity only.
    /// Metadata writes (e.g. branch selection/repair) must not reorder sessions.
    var lastActivityAt: Date {
        lastMessageAt ?? createdAt
    }

    static func moreRecent(_ lhs: ChatSession, _ rhs: ChatSession) -> Bool {
        if lhs.lastActivityAt != rhs.lastActivityAt { return lhs.lastActivityAt > rhs.lastActivityAt }
        if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
        return lhs.id > rhs.id
    }

    func registerMessageActivity(_ message: ChatMessage) {
        if let createdAt = message.createdAt {
            if let current = lastMessageAt, createdAt <= current { return }
            lastMessageAt = createdAt
        } else if lastMessageID != nil {
            return
        }
        lastMessageID = message.id
    }

    func synchronizeTransientMessageStateForPersistence() throws {
        if !didInitializeTransientPersistenceTracking {
            for message in messages where message.assistantSegmentsNeedPersistence {
                messagesNeedingTransientPersistence[message.id] = message
            }
            didInitializeTransientPersistenceTracking = true
        }

        for message in messagesNeedingTransientPersistence.values {
            try message.synchronizeAssistantSegmentsForPersistence()
        }
    }

    func markTransientMessageStatePersisted() {
        for message in messagesNeedingTransientPersistence.values {
            message.markAssistantSegmentsPersisted()
        }
        messagesNeedingTransientPersistence.removeAll(keepingCapacity: true)
    }

    func markTransientMessageStatePersistenceFailed() {
        for message in messagesNeedingTransientPersistence.values {
            message.markAssistantSegmentsPersistenceFailed()
        }
    }

    /// Marks the first metadata-only fetch as initialized without touching the
    /// messages relationship or discarding registrations from live objects.
    func prepareForMetadataOnlyPersistence() {
        // A repeated fetch in the same ModelContext can return an already-live
        // session while another conversation is awaiting a throttled save.
        // Never clear registrations that were made by those in-memory objects.
        guard !didInitializeTransientPersistenceTracking else { return }
        didInitializeTransientPersistenceTracking = true
    }

    func registerTransientMessagePersistence(_ message: ChatMessage) {
        messagesNeedingTransientPersistence[message.id] = message
    }

    func rebuildSidebarSummary(from messages: [ChatMessage]) {
        let latest = messages.max(by: ChatMessageBranchResolver.stableMessageOrder)
        lastMessageID = latest?.id
        lastMessageAt = latest?.createdAt
    }

    /// Constrain the lookup to the owning relationship, even when importing copies.
    func latestMessage() throws -> ChatMessage? {
        guard let lastMessageID, let modelContext else { return nil }
        let owner = persistentModelID
        var descriptor = FetchDescriptor<ChatMessage>(predicate: #Predicate {
            $0.session?.persistentModelID == owner && $0.id == lastMessageID
        })
        descriptor.fetchLimit = 1
        return try modelContext.fetch(descriptor).first
    }
}
