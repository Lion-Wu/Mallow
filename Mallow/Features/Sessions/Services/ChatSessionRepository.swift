//
//  ChatSessionRepository.swift
//  Mallow
//
//  Created by OpenAI Codex on 2025/03/15.
//

import Foundation
import SwiftData

/// Reason for persisting a session, used to throttle streaming writes.
enum SessionPersistReason {
    case throttled
    case immediate
}

enum ChatSessionRepositoryReadError: LocalizedError {
    case contextUnavailable

    var errorDescription: String? {
        switch self {
        case .contextUnavailable:
            return String(localized: "STORAGE_CHAT_STORE_UNAVAILABLE", defaultValue: "The chat data store is not available.")
        }
    }
}

/// Persistence contract used by chat-focused view models.
@MainActor
protocol ChatSessionPersisting: AnyObject {
    func ensureSessionTracked(_ session: ChatSession)
    @discardableResult
    func persist(session: ChatSession, reason: SessionPersistReason) -> Bool
    func flushPendingSaves()
}

/// Abstraction over session persistence so view models remain testable and MVVM-friendly.
@MainActor
protocol ChatSessionRepository: ChatSessionPersisting {
    var didPersistSessions: ((Set<UUID>) -> Void)? { get set }
    func attach(context: ModelContext)
    func detach()
    func fetchSessions(after loaded: [ChatSession], limit: Int?) throws -> [ChatSession]
    func flushForDataTransfer() throws
    func delete(_ sessions: [ChatSession])
    func setImmediatePersistenceEnabled(_ enabled: Bool)
}

/// SwiftData-backed implementation that centralises throttling and error handling.
@MainActor
final class SwiftDataChatSessionRepository: ChatSessionRepository {
    private var context: ModelContext?
    private var lastSaveTime: [UUID: Date] = [:]
    private var pendingSessions: [UUID: ChatSession] = [:]
    private var pendingSaveTasks: [UUID: Task<Void, Never>] = [:]
    private let throttleInterval: TimeInterval
    private let onSaveError: (Error?) -> Void
    private var immediatePersistenceEnabled = false
    private var deletedImageDigests = Set<String>()
    var didPersistSessions: ((Set<UUID>) -> Void)?

    init(
        throttleInterval: TimeInterval = 1.0,
        onSaveError: @escaping (Error?) -> Void = { _ in }
    ) {
        self.throttleInterval = throttleInterval
        self.onSaveError = onSaveError
    }

    func attach(context: ModelContext) {
        guard self.context !== context else { return }
        detach()
        self.context = context
    }

    func detach() {
        pendingSaveTasks.values.forEach { $0.cancel() }
        pendingSaveTasks.removeAll()
        pendingSessions.removeAll()
        lastSaveTime.removeAll()
        context = nil
        onSaveError(nil)
    }

    func fetchSessions(after loaded: [ChatSession] = [], limit: Int? = nil) throws -> [ChatSession] {
        guard let context else { throw ChatSessionRepositoryReadError.contextUnavailable }

        // Match lastMessageAt ?? createdAt without sorting by metadata edits.
        // Each ordered subset needs at most one page to determine the next page.
        let creationOrder = [
            SortDescriptor(\ChatSession.createdAt, order: .reverse),
            SortDescriptor(\ChatSession.id, order: .reverse)
        ]
        let undatedCount = loaded.count { $0.lastMessageAt == nil }
        var dated = FetchDescriptor<ChatSession>(
            predicate: #Predicate { $0.lastMessageAt != nil },
            sortBy: [SortDescriptor(\.lastMessageAt, order: .reverse)] + creationOrder
        )
        dated.fetchOffset = loaded.count - undatedCount
        dated.fetchLimit = limit
        var undated = FetchDescriptor<ChatSession>(
            predicate: #Predicate { $0.lastMessageAt == nil }, sortBy: creationOrder
        )
        undated.fetchOffset = undatedCount
        undated.fetchLimit = limit
        var sessions = try context.fetch(dated)
        let others = try context.fetch(undated)
        if !others.isEmpty {
            sessions.append(contentsOf: others)
            sessions.sort(by: ChatSession.moreRecent)
            if let limit, sessions.count > limit { sessions.removeSubrange(limit...) }
        }
        for session in sessions { session.prepareForMetadataOnlyPersistence() }
        return sessions
    }

    func delete(_ sessions: [ChatSession]) {
        guard let context = context, !sessions.isEmpty else { return }
        for session in sessions {
            pendingSessions.removeValue(forKey: session.id)
            deletedImageDigests.formUnion(session.messages.flatMap { $0.imageAttachments.map(\.digest) })
            context.delete(session)
        }
        saveContext(label: sessions.count == 1 ? "delete session" : "delete sessions")
    }

    func setImmediatePersistenceEnabled(_ enabled: Bool) {
        immediatePersistenceEnabled = enabled
        guard enabled else { return }
        flushPendingSaves()
    }

    func ensureSessionTracked(_ session: ChatSession) {
        guard let context = context else { return }
        if session.modelContext == nil {
            context.insert(session)
        }
    }

    @discardableResult
    func persist(session: ChatSession, reason: SessionPersistReason) -> Bool {
        guard context != nil else { return false }
        let now = Date()
        pendingSessions[session.id] = session

        switch reason {
        case .immediate:
            session.updatedAt = now
            return saveContext(label: "immediate session save", at: now)
        case .throttled:
            // Keep in-memory ordering accurate even while disk writes are throttled.
            session.updatedAt = now
            if immediatePersistenceEnabled {
                return saveContext(label: "background-forced session save", at: now)
            }
            let last = lastSaveTime[session.id] ?? .distantPast
            let elapsed = now.timeIntervalSince(last)
            guard elapsed >= throttleInterval else {
                schedulePendingSave(for: session.id, after: throttleInterval - elapsed)
                return false
            }

            return saveContext(label: "throttled session save", at: now)
        }
    }

    func flushForDataTransfer() throws {
        guard context != nil else { throw ChatSessionRepositoryReadError.contextUnavailable }
        _ = try saveContextOrThrow(label: "prepare data transfer", notifyObserver: true)
    }

    func flushPendingSaves() {
        _ = saveContext(label: "flush pending session saves", notifyObserver: true)
    }

    @discardableResult
    private func saveContext(
        label: String,
        at saveTime: Date = Date(),
        notifyObserver: Bool = false
    ) -> Bool {
        do {
            return try saveContextOrThrow(
                label: label,
                at: saveTime,
                notifyObserver: notifyObserver
            )
        } catch {
            print("SwiftData save failed (\(label)): \(error)")
            return false
        }
    }

    @discardableResult
    private func saveContextOrThrow(
        label: String,
        at saveTime: Date = Date(),
        notifyObserver: Bool = false
    ) throws -> Bool {
        guard let context else { return false }
        let savedSessionIDs = Set(pendingSessions.keys)
        func finishPendingSessions(recordingSaveTime: Bool) {
            for sessionID in savedSessionIDs {
                pendingSessions.removeValue(forKey: sessionID)?.markTransientMessageStatePersisted()
                if recordingSaveTime { lastSaveTime[sessionID] = saveTime }
                cancelPendingSaveTask(for: sessionID)
            }
            onSaveError(nil)
        }
        do {
            let didSave = try ChatImageStore.withWriteTransaction(for: context) {
                for sessionID in savedSessionIDs {
                    try pendingSessions[sessionID]?.synchronizeTransientMessageStateForPersistence()
                }
                guard context.hasChanges else {
                    finishPendingSessions(recordingSaveTime: false)
                    return false
                }
                try ChatImageStore.persistPending(in: context)
                try context.save()
                return true
            }
            guard didSave else { return false }
            finishPendingSessions(recordingSaveTime: true)
            if (notifyObserver || savedSessionIDs.count > 1), !savedSessionIDs.isEmpty {
                didPersistSessions?(savedSessionIDs)
            }
            if let configuration = context.container.configurations.first,
               !configuration.isStoredInMemoryOnly,
               !deletedImageDigests.isEmpty {
                let digestsToSweep = deletedImageDigests
                deletedImageDigests.removeAll()
                let storeURL = configuration.url
                // Run the secondary SQLite image-reference scan off the main actor
                // so deleting image-heavy chats does not stall the UI thread.
                Task.detached(priority: .utility) { [weak self] in
                    do {
                        try ChatImageStore.removeUnreferenced(digestsToSweep, at: storeURL)
                    } catch {
                        await MainActor.run { [weak self] in self?.onSaveError(error) }
                        print("Image cleanup failed: \(error)")
                    }
                }
            }
            return true
        } catch {
            for sessionID in savedSessionIDs {
                pendingSessions[sessionID]?.markTransientMessageStatePersistenceFailed()
            }
            onSaveError(error)
            throw error
        }
    }

    private func schedulePendingSave(for sessionID: UUID, after delay: TimeInterval) {
        guard delay.isFinite else { return }
        // Keep an already-armed save timer instead of cancelling and spawning a new
        // Swift Task on every streamed token.
        guard pendingSaveTasks[sessionID] == nil else { return }
        let clampedDelay = max(0.05, delay)
        pendingSaveTasks[sessionID] = Task { [weak self] in
            let duration = UInt64(clampedDelay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: duration)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.pendingSaveTasks[sessionID] = nil
                _ = self.saveContext(label: "scheduled session save", notifyObserver: true)
            }
        }
    }

    private func cancelPendingSaveTask(for sessionID: UUID) {
        pendingSaveTasks[sessionID]?.cancel()
        pendingSaveTasks[sessionID] = nil
    }
}
