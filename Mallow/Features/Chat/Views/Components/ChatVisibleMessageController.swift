//
//  ChatVisibleMessageController.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Combine
import Foundation

@MainActor
final class ChatVisibleMessageController {
    typealias FingerprintBuilder = @Sendable (
        [(UUID, String)]
    ) async -> [UUID: ContentFingerprint]

    let presentation = ChatMessageListPresentation()
    private var contentStates: [UUID: ChatMessageContentState] = [:]

    var visibleMessages: [ChatMessage] {
        presentation.visibleMessages
    }

    private(set) var fingerprintCache: [UUID: ContentFingerprint] = [:]

    var isHydratingSession: Bool {
        presentation.isHydratingSession
    }

    private var stagedVisibleMessages: [ChatMessage] = []
    private var lastReportedVisibleCount: Int = 0
    private var lastReportedSessionID: UUID?
    private var hydratingSession = false
    private var hydrationTask: Task<Void, Never>?
    private var pendingRefreshAfterHydration = false
    private var refreshGeneration = UUID()
    private var pendingRefresh: PendingRefresh?
    private let fingerprintBuilder: FingerprintBuilder
    private var onHydrationStateChange: @MainActor @Sendable (Bool) -> Void = { _ in }

    private var isHydrating: Bool {
        hydrationTask != nil || hydratingSession
    }

    init(fingerprintBuilder: FingerprintBuilder? = nil) {
        self.fingerprintBuilder = fingerprintBuilder ?? { snapshots in
            await Task.detached(priority: .userInitiated) {
                let fingerprints = Self.buildFingerprints(from: snapshots)
                let renderSnapshots = snapshots.compactMap { entry -> (UUID, String, ContentFingerprint)? in
                    guard let fingerprint = fingerprints[entry.0] else { return nil }
                    return (entry.0, entry.1, fingerprint)
                }
                MessageRenderCache.shared.prewarmThinkParts(renderSnapshots)
                return fingerprints
            }.value
        }
    }

    func refreshVisibleMessages(
        orderedMessages: [ChatMessage],
        editingBaseMessageID: UUID?,
        sessionID: UUID,
        hydrating: Bool = false,
        onVisibleCountChange: @MainActor @Sendable @escaping (Int) -> Void,
        onHydrationStateChange: @MainActor @Sendable @escaping (Bool) -> Void = { _ in }
    ) {
        self.onHydrationStateChange = onHydrationStateChange
        if !hydrating {
            if isHydrating {
                pendingRefreshAfterHydration = true
                pendingRefresh = PendingRefresh(
                    ownerToken: refreshGeneration,
                    orderedMessages: orderedMessages,
                    editingBaseMessageID: editingBaseMessageID,
                    sessionID: sessionID,
                    onVisibleCountChange: onVisibleCountChange
                )
                publishStateSnapshot()
                return
            }
            pendingRefreshAfterHydration = false
            pendingRefresh = nil
        }

        let token = UUID()
        refreshGeneration = token
        let newVisible = Self.filteredVisibleMessages(from: orderedMessages, editingBaseMessageID: editingBaseMessageID)

        if hydrating {
            beginHydration(
                target: newVisible,
                orderedMessages: orderedMessages,
                editingBaseMessageID: editingBaseMessageID,
                sessionID: sessionID,
                token: token,
                onVisibleCountChange: onVisibleCountChange
            )
            return
        }

        updateVisibleMessages(newVisible, sessionID: sessionID, token: token, onVisibleCountChange: onVisibleCountChange)
    }

    func applyContentFingerprintUpdate(messageID: UUID, fingerprint: ContentFingerprint) {
        guard fingerprintCache[messageID] != fingerprint else { return }
        if isHydrating {
            pendingRefreshAfterHydration = true
        }
        fingerprintCache[messageID] = fingerprint
        contentStates[messageID]?.update(fingerprint)
    }

    func contentState(for messageID: UUID) -> ChatMessageContentState {
        if let existing = contentStates[messageID] { return existing }
        let content = ChatMessageContentState(fingerprint: fingerprintCache[messageID])
        contentStates[messageID] = content
        return content
    }

    func cancelHydration() {
        pendingRefresh = nil
        hydrationTask?.cancel()
        hydrationTask = nil
        hydratingSession = false
        pendingRefreshAfterHydration = false
        refreshGeneration = UUID()
        onHydrationStateChange(false)
        publishStateSnapshot()
    }

    private func beginHydration(
        target: [ChatMessage],
        orderedMessages: [ChatMessage],
        editingBaseMessageID: UUID?,
        sessionID: UUID,
        token: UUID,
        onVisibleCountChange: @MainActor @Sendable @escaping (Int) -> Void
    ) {
        pendingRefresh = nil
        hydrationTask?.cancel()
        refreshGeneration = token
        hydratingSession = true
        pendingRefreshAfterHydration = false
        stagedVisibleMessages.removeAll(keepingCapacity: true)
        fingerprintCache.removeAll(keepingCapacity: true)
        onHydrationStateChange(true)
        publishStateSnapshot()
        MessageRenderCache.shared.clear()

        let snapshots = target.map { ($0.id, $0.renderFingerprintSource) }
        let buildFingerprints = fingerprintBuilder
        let fingerprintTask = Task {
            await buildFingerprints(snapshots)
        }

        hydrationTask = Task { @MainActor [weak self, target, fingerprintTask, token] in
            guard let self else { return }
            let fingerprints = await fingerprintTask.value
            guard !Task.isCancelled, refreshGeneration == token else {
                return
            }
            // Publish one complete ordering. Progressive prefixes repeatedly
            // rebuild layout and are not viewport-based loading.
            stagedVisibleMessages.append(contentsOf: target)
            fingerprintCache = fingerprints.merging(fingerprintCache) { _, newer in newer }
            finalizeVisibleState(targetCount: target.count, sessionID: sessionID, onVisibleCountChange: onVisibleCountChange)

            guard refreshGeneration == token else { return }
            hydratingSession = false
            hydrationTask = nil
            onHydrationStateChange(false)
            publishStateSnapshot()

            if pendingRefreshAfterHydration {
                pendingRefreshAfterHydration = false
                let refresh = pendingRefresh.flatMap { pending in
                    pending.ownerToken == token ? pending : nil
                } ?? PendingRefresh(
                    ownerToken: token,
                    orderedMessages: orderedMessages,
                    editingBaseMessageID: editingBaseMessageID,
                    sessionID: sessionID,
                    onVisibleCountChange: onVisibleCountChange
                )
                pendingRefresh = nil
                publishStateSnapshot()
                refreshVisibleMessages(
                    orderedMessages: refresh.orderedMessages,
                    editingBaseMessageID: refresh.editingBaseMessageID,
                    sessionID: refresh.sessionID,
                    onVisibleCountChange: refresh.onVisibleCountChange
                )
            }
        }
        publishStateSnapshot()
    }

    private func updateVisibleMessages(
        _ newVisible: [ChatMessage],
        sessionID: UUID,
        token: UUID,
        onVisibleCountChange: @MainActor @Sendable @escaping (Int) -> Void
    ) {
        let visibleIDs = Set(newVisible.map(\.id))
        let missingSnapshots = newVisible
            .filter { fingerprintCache[$0.id] == nil }
            .map { ($0.id, $0.renderFingerprintSource) }

        if missingSnapshots.isEmpty {
            fingerprintCache = Self.prunedFingerprints(fingerprintCache, keepingOnly: visibleIDs)
            stagedVisibleMessages = newVisible
            finalizeVisibleState(targetCount: newVisible.count, sessionID: sessionID, onVisibleCountChange: onVisibleCountChange)
            publishStateSnapshot()
            return
        }

        Task { @MainActor [weak self, visibleIDs, missingSnapshots, newVisible, token] in
            guard let self else { return }
            let newFingerprints = await fingerprintBuilder(missingSnapshots)
            guard refreshGeneration == token else { return }

            var merged = Self.prunedFingerprints(fingerprintCache, keepingOnly: visibleIDs)
            for (id, fingerprint) in newFingerprints where merged[id] == nil {
                merged[id] = fingerprint
            }
            fingerprintCache = merged
            stagedVisibleMessages = newVisible
            finalizeVisibleState(targetCount: newVisible.count, sessionID: sessionID, onVisibleCountChange: onVisibleCountChange)
            publishStateSnapshot()
        }
    }

    private func finalizeVisibleState(
        targetCount: Int,
        sessionID: UUID,
        onVisibleCountChange: @MainActor @Sendable (Int) -> Void
    ) {
        let shouldReport = targetCount != lastReportedVisibleCount || sessionID != lastReportedSessionID
        lastReportedVisibleCount = targetCount
        if shouldReport {
            lastReportedSessionID = sessionID
            onVisibleCountChange(targetCount)
        }
    }

    private func publishStateSnapshot() {
        let previousStartID = presentation.publishedState.firstRenderedMessageID
        let startID: UUID?
        if let previousStartID, stagedVisibleMessages.contains(where: { $0.id == previousStartID }) {
            startID = previousStartID
        } else if let previousStartID,
                  let previousIndex = presentation.visibleMessages.firstIndex(where: { $0.id == previousStartID }),
                  !stagedVisibleMessages.isEmpty {
            // A branch can replace the first rendered message. Preserve the
            // expanded history boundary instead of collapsing back to the tail.
            startID = stagedVisibleMessages[min(previousIndex, stagedVisibleMessages.count - 1)].id
        } else {
            startID = stagedVisibleMessages.last(where: \.isUser)?.id ?? stagedVisibleMessages.last?.id
        }
        let next = PublishedState(
            visibleMessages: stagedVisibleMessages,
            firstRenderedMessageID: startID,
            isHydratingSession: hydratingSession
        )
        for (id, content) in contentStates {
            content.update(fingerprintCache[id])
        }
        guard !presentation.publishedState.isEquivalent(to: next) else { return }
        let ids = Set(stagedVisibleMessages.map(\.id))
        contentStates = contentStates.filter { ids.contains($0.key) }
        presentation.publishedState = next
    }

    private static func filteredVisibleMessages(
        from orderedMessages: [ChatMessage],
        editingBaseMessageID: UUID?
    ) -> [ChatMessage] {
        guard let editingBaseMessageID,
              let index = orderedMessages.firstIndex(where: { $0.id == editingBaseMessageID }) else {
            return orderedMessages
        }
        return Array(orderedMessages.prefix(index))
    }

    private static func prunedFingerprints(
        _ cache: [UUID: ContentFingerprint],
        keepingOnly visibleIDs: Set<UUID>
    ) -> [UUID: ContentFingerprint] {
        cache.filter { visibleIDs.contains($0.key) }
    }

    nonisolated private static func buildFingerprints(from snapshots: [(UUID, String)]) -> [UUID: ContentFingerprint] {
        var map: [UUID: ContentFingerprint] = [:]
        map.reserveCapacity(snapshots.count)
        for snap in snapshots {
            map[snap.0] = ContentFingerprint.make(snap.1)
        }
        return map
    }
}

@MainActor
final class ChatMessageContentState: ObservableObject {
    @Published private(set) var fingerprint: ContentFingerprint?

    init(fingerprint: ContentFingerprint?) {
        self.fingerprint = fingerprint
    }

    func update(_ fingerprint: ContentFingerprint?) {
        guard self.fingerprint != fingerprint else { return }
        self.fingerprint = fingerprint
    }
}

@MainActor
final class ChatMessageListPresentation: ObservableObject {
    @Published fileprivate var publishedState = PublishedState()

    var visibleMessages: [ChatMessage] { publishedState.visibleMessages }
    var isHydratingSession: Bool { publishedState.isHydratingSession }
    var renderedMessages: ArraySlice<ChatMessage> { visibleMessages[firstRenderedIndex...] }

    private var firstRenderedIndex: Int {
        visibleMessages.firstIndex { $0.id == publishedState.firstRenderedMessageID } ?? 0
    }

    @discardableResult
    func revealMessage(_ id: UUID) -> Bool {
        guard let index = visibleMessages.firstIndex(where: { $0.id == id }),
              index < firstRenderedIndex else { return false }
        publishedState.firstRenderedMessageID = id
        return true
    }

    @discardableResult
    func revealOlderMessages(viewportHeight: CGFloat, contentHeight: CGFloat) -> Bool {
        let start = firstRenderedIndex
        guard start > 0, viewportHeight > 0, contentHeight > 0 else { return false }
        let averageHeight = contentHeight / CGFloat(visibleMessages.count - start)
        let requiredHeight = max(viewportHeight, 2 * viewportHeight - contentHeight)
        let count = max(1, Int(ceil(requiredHeight / max(averageHeight, 1))))
        publishedState.firstRenderedMessageID = visibleMessages[max(0, start - count)].id
        return true
    }
}

fileprivate struct PublishedState {
    var visibleMessages: [ChatMessage] = []
    var firstRenderedMessageID: UUID?
    var isHydratingSession = false

    func isEquivalent(to other: PublishedState) -> Bool {
        guard isHydratingSession == other.isHydratingSession,
              firstRenderedMessageID == other.firstRenderedMessageID,
              visibleMessages.count == other.visibleMessages.count else {
            return false
        }
        return zip(visibleMessages, other.visibleMessages).allSatisfy {
            $0.id == $1.id && $0 === $1
        }
    }
}

private struct PendingRefresh {
    let ownerToken: UUID
    let orderedMessages: [ChatMessage]
    let editingBaseMessageID: UUID?
    let sessionID: UUID
    let onVisibleCountChange: @MainActor @Sendable (Int) -> Void
}
