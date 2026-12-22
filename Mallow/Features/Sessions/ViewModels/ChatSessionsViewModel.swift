//
//  ChatSessionsViewModel.swift
//  Mallow
//
//  Created by Lion Wu on 2024.11.04.
//

import Foundation
import SwiftData
import Combine

struct ChatSearchNavigationTarget: Equatable, Sendable {
    let id: UUID
    let sessionID: UUID
    let messageID: UUID
    let query: String
    let anchorY: Double

    init(sessionID: UUID, messageID: UUID, query: String, anchorY: Double) {
        self.id = UUID()
        self.sessionID = sessionID
        self.messageID = messageID
        self.query = query
        self.anchorY = anchorY
    }
}

@MainActor
final class ChatSessionsViewModel: ObservableObject {
    private struct PendingOrderingUpdate {
        let session: ChatSession
        let shouldPromoteDraft: Bool
    }

    // MARK: - Published State
    @Published private(set) var chatSessions: [ChatSession] = []
    private static let sidebarPageSize = 30
    private var sidebarLimit = sidebarPageSize
    private var hasUnfetchedSessions = false

    var sidebarSessions: [ChatSession] { Array(chatSessions.prefix(sidebarLimit)) }
    var hasMoreSessions: Bool { hasUnfetchedSessions || chatSessions.count > sidebarLimit }

    @Published private(set) var draftSession: ChatSession = ChatSession()
    @Published private(set) var searchNavigationTarget: ChatSearchNavigationTarget? = nil
    @Published var selectedSessionID: UUID? = nil {
        didSet {
            guard oldValue != selectedSessionID else { return }
            guard let target = searchNavigationTarget,
                  target.sessionID != selectedSessionID else {
                return
            }
            searchNavigationTarget = nil
        }
    }
    @Published private(set) var isRealtimeVoiceLocked: Bool = false
    @Published private(set) var hasActiveTextRequests: Bool = false
    @Published private(set) var isPersistentStoreAttached: Bool = false
    /// Content-only mutations do not need to replace the session array, but
    /// sidebar search and time grouping still need to recompute their derived
    /// membership.
    let sidebarContentDidChange = PassthroughSubject<Void, Never>()

    // MARK: - Cached View Models
    private static let maxCachedIdleViewModels = 16
    private var viewModelCache: [UUID: ChatViewModel] = [:]
    private var viewModelAccessOrder: [UUID] = []
    private var activityCancellables: [UUID: AnyCancellable] = [:]
    private var sessionsWithActiveTextRequests: Set<UUID> = []
    private var textActivityPublishTask: Task<Void, Never>?
    private var pendingOrderingUpdates: [UUID: PendingOrderingUpdate] = [:]
    private var orderingPublishTask: Task<Void, Never>?
    private var deletedSessionIDs: Set<UUID> = []
    private var sidebarPresentation = ChatSidebarPresentationController()
    var onPersistentStoreReadFailure: ((Error) -> Void)?

    // MARK: - Dependencies
    private let settingsManager: SettingsManager
    private let runtimeConfigurationResolver: ChatRuntimeConfigurationResolver
    private let reachability: ServerReachabilityMonitor
    private let audioManager: GlobalAudioManager
    private let chatServiceFactory: ((ChatServiceConfiguration) -> ChatStreamingService)?
    private let repository: ChatSessionRepository
    private var cachedChatConfiguration: ChatServiceConfiguration
    private var configurationUpdateTask: Task<Void, Never>?

    // MARK: - Init
    init(
        settingsManager: SettingsManager,
        reachability: ServerReachabilityMonitor,
        audioManager: GlobalAudioManager,
        chatServiceFactory: ((ChatServiceConfiguration) -> ChatStreamingService)? = nil,
        repository: ChatSessionRepository? = nil
    ) {
        let resolvedRuntimeConfiguration = ChatRuntimeConfigurationResolver(settingsManager: settingsManager)
        self.settingsManager = settingsManager
        self.runtimeConfigurationResolver = resolvedRuntimeConfiguration
        self.reachability = reachability
        self.audioManager = audioManager
        self.chatServiceFactory = chatServiceFactory
        self.repository = repository ?? SwiftDataChatSessionRepository()
        self.cachedChatConfiguration = resolvedRuntimeConfiguration.currentConfiguration()
        self.repository.didPersistSessions = { [weak self] sessionIDs in
            self?.handlePersistedSessions(sessionIDs)
        }
        self.selectedSessionID = draftSession.id
    }

    // MARK: - Derived
    var selectedSession: ChatSession? {
        get {
            guard let id = selectedSessionID else { return nil }
            if let session = chatSessions.first(where: { $0.id == id }) {
                return session
            }
            if id == draftSession.id {
                return draftSession
            }
            return nil
        }
        set {
            let newID = newValue?.id
            if selectedSessionID != newID {
                selectedSessionID = newID
            }
        }
    }

    var canStartNewSession: Bool {
        isPersistentStoreAttached && !isRealtimeVoiceLocked
    }

    func clearSidebarSearchCache() {
        sidebarPresentation = ChatSidebarPresentationController()
    }

    func normalizedSidebarSearchQuery(_ rawQuery: String) -> String {
        sidebarPresentation.normalizedQuery(rawQuery)
    }

    func sessions(
        in candidateSessions: [ChatSession],
        matchingNormalizedSidebarQuery normalizedQuery: String
    ) -> [ChatSession] {
        sidebarPresentation.sessions(candidateSessions, matchingNormalizedQuery: normalizedQuery)
    }

    func sidebarSearchPreview(for session: ChatSession, matching query: String) -> SidebarSessionPreview? {
        sidebarPresentation.searchPreview(for: session, matching: query)
    }

    func latestMessage(for session: ChatSession) -> ChatMessage? {
        do {
            return try session.latestMessage()
        } catch {
            onPersistentStoreReadFailure?(error)
            return nil
        }
    }

    func selectSession(_ session: ChatSession, matchingSidebarQuery rawQuery: String? = nil) {
        selectedSession = session
        configureSearchNavigationTarget(for: session, rawQuery: rawQuery)
    }

    func cancelAllActiveTextRequests(autostartQueuedDrafts: Bool = true) {
        viewModelCache.values.forEach { $0.cancelCurrentRequest(autostartQueuedDraft: autostartQueuedDrafts) }
    }

    // MARK: - Chat service configuration
    func refreshChatConfigurationIfNeeded() {
        let latest = runtimeConfigurationResolver.currentConfiguration()
        guard latest != cachedChatConfiguration else { return }
        cachedChatConfiguration = latest
        configurationUpdateTask?.cancel()
        configurationUpdateTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Defer to the next run loop tick to avoid publishing during a view update cycle.
            self.viewModelCache.values.forEach { $0.updateChatConfiguration(latest) }
        }
    }

    // MARK: - View Model Access
    func viewModel(for session: ChatSession) -> ChatViewModel {
        refreshChatConfigurationIfNeeded()
        if viewModelAccessOrder.last != session.id {
            viewModelAccessOrder.removeAll { $0 == session.id }
            viewModelAccessOrder.append(session.id)
        }
        if let cached = viewModelCache[session.id] {
            cached.attach(session: session)
            bindActivity(for: cached, sessionID: session.id)
            return cached
        }
        let vm = ChatViewModel(
            chatSession: session,
            settingsManager: settingsManager,
            reachability: reachability,
            audioManager: audioManager,
            chatService: nil,
            chatServiceFactory: chatServiceFactory,
            sessionPersistence: self
        )
        viewModelCache[session.id] = vm
        bindActivity(for: vm, sessionID: session.id)
        evictIdleViewModelsIfNeeded(preserving: session.id)
        return vm
    }

    private func evictIdleViewModelsIfNeeded(preserving protectedID: UUID) {
        guard viewModelCache.count > Self.maxCachedIdleViewModels else { return }
        for id in viewModelAccessOrder {
            guard id != protectedID, id != selectedSessionID, id != draftSession.id,
                  !sessionsWithActiveTextRequests.contains(id),
                  let model = viewModelCache[id], !model.hasTransientUnsavedUserState else { continue }
            viewModelCache.removeValue(forKey: id)
            unbindActivity(for: id)
            if viewModelCache.count <= Self.maxCachedIdleViewModels { break }
        }
        viewModelAccessOrder.removeAll { viewModelCache[$0] == nil }
    }

    // MARK: - Attach Context
    @discardableResult
    func attach(context: ModelContext) -> Bool {
        repository.attach(context: context)
        let didLoad = loadChatSessions()
        if !didLoad {
            repository.detach()
        }
        isPersistentStoreAttached = didLoad
        return didLoad
    }

    func detachPersistentStore() {
        // Stop persistence first so cancelling active requests cannot write an
        // interruption record back into the store that is about to be erased.
        repository.detach()
        isPersistentStoreAttached = false
        orderingPublishTask?.cancel()
        orderingPublishTask = nil
        configurationUpdateTask?.cancel()
        configurationUpdateTask = nil
        textActivityPublishTask?.cancel()
        textActivityPublishTask = nil
        viewModelCache.values.forEach {
            $0.cancelCurrentRequest(autostartQueuedDraft: false)
        }
        activityCancellables.values.forEach { $0.cancel() }
        activityCancellables.removeAll()
        viewModelCache.removeAll()
        viewModelAccessOrder.removeAll()
        sessionsWithActiveTextRequests.removeAll()
        pendingOrderingUpdates.removeAll()
        deletedSessionIDs.removeAll()
        sidebarPresentation = ChatSidebarPresentationController()
        sidebarLimit = Self.sidebarPageSize
        hasUnfetchedSessions = false
        chatSessions = []
        draftSession = ChatSession()
        selectedSessionID = draftSession.id
        searchNavigationTarget = nil
        hasActiveTextRequests = false
    }

    // MARK: - Session Ops
    func startNewSession() {
        guard canStartNewSession else { return }
        searchNavigationTarget = nil
        selectedSessionID = draftSession.id
    }

    private func trackNewSession(_ session: ChatSession) {
        deletedSessionIDs.remove(session.id)
        repository.ensureSessionTracked(session)
        _ = viewModel(for: session)
        searchNavigationTarget = nil
        selectedSessionID = session.id
    }

    func renameSession(_ session: ChatSession, to newTitle: String, reason: SessionPersistReason = .immediate) {
        session.title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        persist(session: session, reason: reason)
    }

    func deleteSession(at offsets: IndexSet) {
        let targets = offsets.map { chatSessions[$0] }
        guard !targets.isEmpty else { return }
        for s in targets {
            deletedSessionIDs.insert(s.id)
            pendingOrderingUpdates.removeValue(forKey: s.id)
            viewModelAccessOrder.removeAll { $0 == s.id }
            viewModelCache.removeValue(forKey: s.id)?.invalidateForDeletion()
            unbindActivity(for: s.id)
        }
        repository.delete(targets) // Single SwiftData save + background image sweep.
        _ = loadChatSessions() // Keeps list in sync with persisted state.
    }

    @discardableResult
    func didApplyDataManagementChanges(deletedIDs: Set<UUID>) -> Bool {
        for id in deletedIDs {
            deletedSessionIDs.insert(id)
            pendingOrderingUpdates.removeValue(forKey: id)
        }
        // Deleting messages may move a previously loaded session past the page boundary.
        guard loadChatSessions(includeAll: true) else { return false }
        for session in chatSessions {
            sidebarPresentation.invalidate(for: session.id)
            viewModelCache[session.id]?.didApplyStoredMessageChanges()
        }
        sidebarContentDidChange.send(())
        return true
    }

    // MARK: - Persistence (SwiftData)
    @discardableResult
    func persist(session: ChatSession, reason: SessionPersistReason = .throttled) -> Bool {
        guard shouldPersist(session) else { return false }
        sidebarPresentation.invalidate(for: session.id)
        let didPersist = repository.persist(session: session, reason: reason)

        if didPersist {
            // Delayed repository saves are observed via `didPersistSessions`; this path
            // only handles writes that landed synchronously with the caller.
            let shouldPromoteDraft = session.id == draftSession.id
            scheduleInMemoryOrderingUpdate(with: session, shouldPromoteDraft: shouldPromoteDraft)
        }
        return didPersist
    }

    // MARK: - Fetch
    @discardableResult
    func loadChatSessions(includeAll: Bool = false) -> Bool {
        do {
            let limit = max(sidebarLimit, chatSessions.count)
            let fetched = try fetchPage(after: [], limit: includeAll ? nil : limit)
            chatSessions = fetched
            pruneStaleViewModels(keeping: fetched)
            refreshChatConfigurationIfNeeded()
            ensureValidSelection()
            return true
        } catch {
            onPersistentStoreReadFailure?(error)
            return false
        }
    }

    private func fetchPage(after loaded: [ChatSession], limit: Int?) throws -> [ChatSession] {
        var sessions = try repository.fetchSessions(after: loaded, limit: limit.map { $0 + 1 })
        hasUnfetchedSessions = false
        if let limit, sessions.count > limit {
            sessions.removeLast()
            hasUnfetchedSessions = true
        }
        return sessions
    }

    func loadNextSidebarPage() {
        guard hasMoreSessions else { return }
        applyPendingOrderingUpdates()
        do {
            let newLimit = sidebarLimit + Self.sidebarPageSize
            let remaining = newLimit - chatSessions.count
            let next = hasUnfetchedSessions && remaining > 0
                ? try fetchPage(after: chatSessions, limit: remaining) : []
            sidebarLimit = newLimit
            if next.isEmpty {
                sidebarContentDidChange.send(())
            } else {
                chatSessions.append(contentsOf: next)
            }
        } catch {
            onPersistentStoreReadFailure?(error)
        }
    }

    /// Search all conversations while retaining the scroll depth of the normal list.
    func loadHistoryForSearch() {
        guard hasUnfetchedSessions else { return }
        applyPendingOrderingUpdates()
        do {
            let history = try fetchPage(after: chatSessions, limit: nil)
            chatSessions.append(contentsOf: history)
        } catch {
            onPersistentStoreReadFailure?(error)
        }
    }

    private func pruneStaleViewModels(keeping sessions: [ChatSession]) {
        let validIDs = Set(sessions.map(\.id)).union([draftSession.id])
        let staleKeys = viewModelCache.keys.filter { !validIDs.contains($0) }
        for key in staleKeys {
            viewModelAccessOrder.removeAll { $0 == key }
            viewModelCache.removeValue(forKey: key)?.invalidateForDeletion()
            unbindActivity(for: key)
        }

        sidebarPresentation.prune(keeping: validIDs)
    }

    private func updateInMemoryOrdering(with session: ChatSession) {
        let oldIndex = chatSessions.firstIndex { $0.id == session.id }
        if oldIndex == nil, chatSessions.count >= sidebarLimit { sidebarLimit += 1 }
        var reordered = chatSessions
        if let oldIndex { reordered.remove(at: oldIndex) }
        let position = reordered.firstIndex { ChatSession.moreRecent(session, $0) } ?? reordered.endIndex
        if oldIndex == position, chatSessions[position] === session {
            sidebarContentDidChange.send(())
        } else {
            reordered.insert(session, at: position)
            chatSessions = reordered
        }
        ensureValidSelection()
    }

    private func scheduleInMemoryOrderingUpdate(with session: ChatSession, shouldPromoteDraft: Bool) {
        guard !deletedSessionIDs.contains(session.id) else { return }
        let promote = (pendingOrderingUpdates[session.id]?.shouldPromoteDraft ?? false) || shouldPromoteDraft
        pendingOrderingUpdates[session.id] = PendingOrderingUpdate(session: session, shouldPromoteDraft: promote)
        guard orderingPublishTask == nil else { return }
        orderingPublishTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.orderingPublishTask = nil
            self.applyPendingOrderingUpdates()
        }
    }

    // A saved draft already occupies a database row. Include it in the loaded
    // prefix before using that prefix to calculate the next fetch offset.
    private func applyPendingOrderingUpdates() {
        guard !pendingOrderingUpdates.isEmpty else { return }
        let pending = pendingOrderingUpdates.values
        pendingOrderingUpdates.removeAll()
        for update in pending where !deletedSessionIDs.contains(update.session.id) {
            updateInMemoryOrdering(with: update.session)
            if update.shouldPromoteDraft, update.session.id == draftSession.id {
                draftSession = ChatSession()
            }
        }
    }

    func updateRealtimeVoiceLock(_ active: Bool) {
        if isRealtimeVoiceLocked != active {
            isRealtimeVoiceLocked = active
        }
    }

    private func configureSearchNavigationTarget(for session: ChatSession, rawQuery: String?) {
        let query = rawQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalizedQuery = normalizedSidebarSearchQuery(query)
        guard !normalizedQuery.isEmpty,
              let match = sidebarPresentation.bodySearchMatch(
                  in: session,
                  rawQuery: query,
                  matchingNormalizedQuery: normalizedQuery
              ) else {
            if searchNavigationTarget != nil {
                searchNavigationTarget = nil
            }
            return
        }

        if let currentTarget = searchNavigationTarget,
           currentTarget.sessionID == session.id,
           currentTarget.messageID == match.messageID,
           currentTarget.query == query,
           currentTarget.anchorY == match.anchorY {
            return
        }

        searchNavigationTarget = ChatSearchNavigationTarget(
            sessionID: session.id,
            messageID: match.messageID,
            query: query,
            anchorY: match.anchorY
        )
    }

    private func shouldPersist(_ session: ChatSession) -> Bool {
        guard !deletedSessionIDs.contains(session.id) else { return false }
        return session.id != draftSession.id || !session.messages.isEmpty
    }

    private func handlePersistedSessions(_ sessionIDs: Set<UUID>) {
        for sessionID in sessionIDs {
            guard !deletedSessionIDs.contains(sessionID) else { continue }
            guard let session = sessionForPersistedID(sessionID) else { continue }
            scheduleInMemoryOrderingUpdate(
                with: session,
                shouldPromoteDraft: session.id == draftSession.id
            )
        }
    }

    private func sessionForPersistedID(_ sessionID: UUID) -> ChatSession? {
        if draftSession.id == sessionID { return draftSession }
        return chatSessions.first(where: { $0.id == sessionID }) ?? viewModelCache[sessionID]?.chatSession
    }

    private func ensureValidSelection() {
        if let selectedID = selectedSessionID,
           selectedID == draftSession.id || chatSessions.contains(where: { $0.id == selectedID }) {
            return
        }
        selectedSessionID = chatSessions.first?.id ?? draftSession.id
    }

    // MARK: - Activity tracking

    private func bindActivity(for viewModel: ChatViewModel, sessionID: UUID) {
        activityCancellables[sessionID]?.cancel()

        // Seed the current state so `hasActiveTextRequests` is correct even before the first emission.
        setTextRequestActive(viewModel.isLoading || viewModel.isPriming, for: sessionID)

        let cancellable = Publishers.CombineLatest(viewModel.$isLoading, viewModel.$isPriming)
            .map { isLoading, isPriming in isLoading || isPriming }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] active in
                self?.setTextRequestActive(active, for: sessionID)
            }

        activityCancellables[sessionID] = cancellable
    }

    private func unbindActivity(for sessionID: UUID) {
        activityCancellables[sessionID]?.cancel()
        activityCancellables.removeValue(forKey: sessionID)
        setTextRequestActive(false, for: sessionID)
    }

    private func setTextRequestActive(_ active: Bool, for sessionID: UUID) {
        if active {
            sessionsWithActiveTextRequests.insert(sessionID)
        } else {
            sessionsWithActiveTextRequests.remove(sessionID)
        }

        scheduleTextActivityPublish()
    }

    private func scheduleTextActivityPublish() {
        textActivityPublishTask?.cancel()
        textActivityPublishTask = Task { @MainActor [weak self] in
            // Publish outside the current update stack to avoid SwiftUI's
            // "Publishing changes from within view updates" runtime warning.
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            let nowActive = !self.sessionsWithActiveTextRequests.isEmpty
            if self.hasActiveTextRequests != nowActive {
                self.hasActiveTextRequests = nowActive
            }
        }
    }
}

// MARK: - Persistence Bridge

extension ChatSessionsViewModel: ChatSessionPersisting {
    func ensureSessionTracked(_ session: ChatSession) {
        guard shouldPersist(session) else { return }
        if chatSessions.contains(where: { $0.id == session.id }) {
            repository.ensureSessionTracked(session)
        } else {
            // The mutation controller persists immediately after this call.
            // Tracking must not issue its own save or the first draft mutation
            // would write the same session twice.
            trackNewSession(session)
        }
    }

    var hasDataTransferBlockingActivity: Bool {
        !sessionsWithActiveTextRequests.isEmpty || isRealtimeVoiceLocked
    }

    func flushForDataTransfer() throws {
        try repository.flushForDataTransfer()
    }

    func flushPendingSaves() {
        repository.flushPendingSaves()
    }

    func setImmediatePersistenceEnabled(_ enabled: Bool) {
        repository.setImmediatePersistenceEnabled(enabled)
    }
}
