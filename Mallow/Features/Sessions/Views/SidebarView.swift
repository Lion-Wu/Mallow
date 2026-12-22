//
//  SidebarView.swift
//  Mallow
//
//  Created by Lion Wu on 2024.11.04.
//

import Combine
import SwiftData
import SwiftUI

struct SidebarView: View {
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject var chatSessionsViewModel: ChatSessionsViewModel

    var onConversationTap: (ChatSession) -> Void
    var onOpenSettings: () -> Void

    @State private var renamingSession: ChatSession? = nil
    @State private var newTitle: String = ""
    @State private var searchText: String = ""
    // Query that produced the currently visible sidebar results; it intentionally lags searchText during debounce.
    @State private var visibleSearchKeyword: String = ""
    @State private var sidebarGroups: [SidebarSessionGroup] = []
    @State private var appliedCalendarConfiguration: SidebarCalendarConfiguration?
    @State private var isSidebarSearchLoading: Bool = false
    @State private var sidebarSearchRefreshTask: Task<Void, Never>? = nil
    @State private var sidebarSelectionID: UUID?
    @FocusState private var isRenameFieldFocused: Bool

    // Deletion confirmation
    @State private var showDeleteChatAlert: Bool = false
    @State private var pendingDeleteSessionIDs: [UUID] = []

    private static let sidebarSearchDebounceNanoseconds: UInt64 = 180_000_000
    private static let sidebarSearchBatchSize: Int = 12

    private var searchKeyword: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedRenameTitle: String {
        newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var shouldShowSidebarSearchLoading: Bool {
        isSidebarSearchLoading && !searchKeyword.isEmpty
    }

    private var shouldShowInitialSessionLoading: Bool {
        !chatSessionsViewModel.isPersistentStoreAttached ||
        (visibleSearchKeyword.isEmpty && !chatSessionsViewModel.chatSessions.isEmpty && sidebarGroups.isEmpty)
    }

    private func sidebarLoadingRow(title: LocalizedStringKey) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.vertical, sidebarLoadingRowVerticalPadding)
    }

    @ViewBuilder
    private func sessionContextMenu(for session: ChatSession) -> some View {
        Button("COMMON_ACTION_RENAME") { renameSession(session) }
        Button(LocalizedStringResource("COMMON_ACTION_DELETE", defaultValue: "Delete"), role: .destructive) {
            requestDelete(for: [session.id])
        }
    }

    var body: some View {
        Group {
            #if os(macOS)
            macSidebar
            #elseif os(visionOS)
            visionSidebar
            #else
            iosSidebar
            #endif
        }
        #if os(iOS) || os(tvOS) || os(visionOS)
        .alert("CHAT_ACTION_RENAME",
               isPresented: renameAlertBinding) {
            TextField("CHAT_NEW_TITLE", text: $newTitle)
            Button("COMMON_ACTION_CANCEL", role: .cancel) {
                dismissRenameSheet()
            }
            Button("COMMON_ACTION_SAVE") {
                commitRename()
            }
            .disabled(trimmedRenameTitle.isEmpty)
        }
        #endif
        .alert("CHAT_DELETE_CONFIRMATION",
               isPresented: $showDeleteChatAlert) {
            Button(LocalizedStringResource("COMMON_ACTION_DELETE", defaultValue: "Delete"), role: .destructive) {
                let indexes = Set(pendingDeleteSessionIDs.compactMap { sessionID in
                    chatSessionsViewModel.chatSessions.firstIndex(where: { $0.id == sessionID })
                })
                if !indexes.isEmpty {
                    let offsets = IndexSet(indexes)
                    chatSessionsViewModel.deleteSession(at: offsets)
                }
                pendingDeleteSessionIDs.removeAll()
            }
            Button("COMMON_ACTION_CANCEL", role: .cancel) {
                pendingDeleteSessionIDs.removeAll()
            }
        } message: {
            Text(LocalizedStringResource("COMMON_IRREVERSIBLE_WARNING", defaultValue: "This action cannot be undone."))
        }
        .onAppear {
            scheduleSidebarSearchRefresh(debounce: false)
        }
        .onReceive(chatSessionsViewModel.$chatSessions) { _ in
            scheduleSidebarSearchRefresh(debounce: !searchKeyword.isEmpty)
        }
        .onReceive(chatSessionsViewModel.sidebarContentDidChange) {
            scheduleSidebarSearchRefresh(debounce: !searchKeyword.isEmpty)
        }
        .onChange(of: searchText) { _, _ in
            scheduleSidebarSearchRefresh(debounce: !searchKeyword.isEmpty)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            scheduleSidebarSearchRefresh(debounce: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
            scheduleSidebarSearchRefresh(debounce: false)
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            let calendar = Calendar.autoupdatingCurrent
            guard appliedCalendarConfiguration != SidebarCalendarConfiguration(calendar: calendar) else { return }
            scheduleSidebarSearchRefresh(debounce: false, calendar: calendar)
        }
        .onDisappear {
            sidebarSearchRefreshTask?.cancel()
            sidebarSearchRefreshTask = nil
        }
    }

    private func scheduleSidebarSearchRefresh(
        debounce: Bool,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        let requestedKeyword = searchKeyword
        let requestedCalendarConfiguration = SidebarCalendarConfiguration(calendar: calendar)
        let shouldDebounce = debounce && !requestedKeyword.isEmpty
        sidebarSearchRefreshTask?.cancel()
        sidebarSearchRefreshTask = Task { @MainActor in
            if shouldDebounce {
                try? await Task.sleep(nanoseconds: Self.sidebarSearchDebounceNanoseconds)
                guard !Task.isCancelled else { return }
            }

            let normalizedQuery = chatSessionsViewModel.normalizedSidebarSearchQuery(requestedKeyword)
            if normalizedQuery.isEmpty {
                // A cancelled search can populate the cache before publishing its first result.
                chatSessionsViewModel.clearSidebarSearchCache()
                isSidebarSearchLoading = false
                publishSidebarGroups(
                    SidebarSessionGrouping.groupedSessions(
                        chatSessionsViewModel.sidebarSessions,
                        calendar: calendar
                    )
                )
                appliedCalendarConfiguration = requestedCalendarConfiguration
                visibleSearchKeyword = requestedKeyword
                return
            }

            chatSessionsViewModel.loadHistoryForSearch()
            guard !Task.isCancelled else { return }
            let candidates = chatSessionsViewModel.chatSessions
            var matchedSessions: [ChatSession] = []
            isSidebarSearchLoading = !candidates.isEmpty

            var startIndex = 0
            while startIndex < candidates.count {
                guard !Task.isCancelled else { return }

                let endIndex = min(startIndex + Self.sidebarSearchBatchSize, candidates.count)
                let batch = Array(candidates[startIndex..<endIndex])
                let newMatches = chatSessionsViewModel.sessions(
                    in: batch,
                    matchingNormalizedSidebarQuery: normalizedQuery
                )

                if !newMatches.isEmpty {
                    matchedSessions.append(contentsOf: newMatches)
                }

                startIndex = endIndex
                isSidebarSearchLoading = startIndex < candidates.count
                await Task.yield()
            }

            guard !Task.isCancelled else { return }
            isSidebarSearchLoading = false
            publishSidebarGroups(
                SidebarSessionGrouping.groupedSessions(
                    matchedSessions,
                    calendar: calendar
                )
            )
            appliedCalendarConfiguration = requestedCalendarConfiguration
            visibleSearchKeyword = requestedKeyword
        }
    }

    private func publishSidebarGroups(_ proposed: [SidebarSessionGroup]) {
        guard !SidebarSessionGrouping.hasSameLayout(
            sidebarGroups,
            as: proposed
        ) else {
            return
        }
        sidebarGroups = proposed
    }

    // MARK: - Swipe Delete Hook

    #if !os(macOS)
    private func handleSwipeDelete(at offsets: IndexSet, within sessions: [ChatSession]) {
        let sessionIDs = offsets.compactMap { $0 < sessions.count ? sessions[$0].id : nil }
        requestDelete(for: sessionIDs)
    }
    #endif

    private func requestDelete(for sessionIDs: [UUID]) {
        var seen = Set<UUID>()
        let uniqueIDs = sessionIDs.filter { seen.insert($0).inserted }
        guard !uniqueIDs.isEmpty else { return }
        pendingDeleteSessionIDs = uniqueIDs
        showDeleteChatAlert = true
    }

    // MARK: - Rename

    #if !os(macOS)
    private var renameAlertBinding: Binding<Bool> {
        Binding(
            get: { renamingSession != nil },
            set: { if !$0 { dismissRenameSheet() } }
        )
    }
    #endif

    #if os(macOS)
    private func renamePopoverBinding(for session: ChatSession) -> Binding<Bool> {
        Binding(
            get: { renamingSession?.id == session.id },
            set: { if !$0, renamingSession?.id == session.id { dismissRenameSheet() } }
        )
    }

    private func renameSheetView() -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("CHAT_ACTION_RENAME")
                .font(.headline)
            TextField("CHAT_NEW_TITLE", text: $newTitle)
                .textFieldStyle(.roundedBorder)
                .focused($isRenameFieldFocused)
                .onSubmit(commitRename)
            HStack {
                Button("COMMON_ACTION_CANCEL") {
                    dismissRenameSheet()
                }
                Spacer()
                Button("COMMON_ACTION_SAVE") {
                    commitRename()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmedRenameTitle.isEmpty)
            }
        }
        .padding(14)
        .frame(width: 280)
        .onAppear {
            isRenameFieldFocused = true
        }
    }
    #endif

    private func renameSession(_ session: ChatSession) {
        renamingSession = session
        newTitle = session.displayTitle
    }

    private func dismissRenameSheet() {
        renamingSession = nil
        newTitle = ""
        isRenameFieldFocused = false
    }

    private func commitRename() {
        guard let session = renamingSession else {
            dismissRenameSheet()
            return
        }

        let title = trimmedRenameTitle
        guard !title.isEmpty else { return }

        chatSessionsViewModel.renameSession(session, to: title, reason: .immediate)
        dismissRenameSheet()
    }

    #if !os(macOS)
    private func selectDraftSession() {
        guard chatSessionsViewModel.canStartNewSession else { return }
        let draft = chatSessionsViewModel.draftSession
        chatSessionsViewModel.selectedSession = draft
        onConversationTap(draft)
    }

    private func selectSessionFromSidebar(_ session: ChatSession) {
        chatSessionsViewModel.selectSession(session, matchingSidebarQuery: visibleSearchKeyword)
        onConversationTap(session)
    }
    #endif

    #if os(macOS) || os(visionOS)
    private func selectMacSession(with sessionID: UUID?) {
        // A single-selection sidebar always has a valid app-level selection.
        // AppKit may transiently write nil while List rows are being reconciled;
        // accepting it would make the detail column fall back to the empty draft.
        guard let sessionID else { return }
        if sessionID == chatSessionsViewModel.draftSession.id {
            chatSessionsViewModel.selectedSession = chatSessionsViewModel.draftSession
            return
        }
        guard let session = chatSessionsViewModel.chatSessions.first(where: { $0.id == sessionID }) else {
            return
        }
        chatSessionsViewModel.selectSession(session, matchingSidebarQuery: visibleSearchKeyword)
    }

    private func synchronizeSidebarSelection(with sessionID: UUID?) {
        guard sidebarSelectionID != sessionID else { return }
        sidebarSelectionID = sessionID
    }
    #endif

    private var nextPageAnchor: UUID? {
        guard searchKeyword.isEmpty, visibleSearchKeyword.isEmpty,
              chatSessionsViewModel.hasMoreSessions else { return nil }
        return sidebarGroups.last?.sessions.last?.id
    }

    private func pageFooter(after anchor: UUID) -> some View {
        sidebarLoadingRow(title: "COMMON_LOADING")
            .task(id: anchor) {
                guard !Task.isCancelled, anchor == chatSessionsViewModel.sidebarSessions.last?.id else { return }
                chatSessionsViewModel.loadNextSidebarPage()
            }
    }

    private func searchPreview(for session: ChatSession) -> SidebarSessionPreview? {
        chatSessionsViewModel.sidebarSearchPreview(for: session, matching: visibleSearchKeyword)
    }

    private func sidebarPreviewText(for preview: SidebarSessionPreview) -> Text {
        guard !preview.emphasizedRanges.isEmpty else {
            return Text(verbatim: preview.text)
        }

        var result = Text("")
        var cursor = preview.text.startIndex
        for nsRange in preview.emphasizedRanges {
            guard let range = Range(nsRange, in: preview.text),
                  range.lowerBound >= cursor else {
                continue
            }
            if cursor < range.lowerBound {
                result = result + Text(verbatim: String(preview.text[cursor..<range.lowerBound]))
            }
            result = result + Text(verbatim: String(preview.text[range])).bold()
            cursor = range.upperBound
        }
        if cursor < preview.text.endIndex {
            result = result + Text(verbatim: String(preview.text[cursor..<preview.text.endIndex]))
        }
        return result
    }

    #if os(macOS)
    private var macSidebar: some View {
        let rows = measuredSidebarRows
        return GeometryReader { geometry in
            NativeSidebarList(
                rows: rows,
                selection: $sidebarSelectionID,
                contentInsets: geometry.safeAreaInsets
            ) { sessionID in
                requestDelete(for: [sessionID])
            }
            .ignoresSafeArea()
        }
        .onChange(of: sidebarSelectionID) { _, sessionID in
            selectMacSession(with: sessionID)
        }
        .onChange(of: chatSessionsViewModel.selectedSessionID, initial: true) { _, sessionID in
            synchronizeSidebarSelection(with: sessionID)
        }
        .searchable(text: $searchText, placement: .sidebar, prompt: Text("CHAT_SEARCH_PLACEHOLDER"))
        .safeAreaInset(edge: .bottom) {
            SidebarSettingsFooter(onOpenSettings: onOpenSettings)
        }
    }

    private var measuredSidebarRows: [NativeSidebarRow] {
        let draft = chatSessionsViewModel.draftSession
        var rows = [NativeSidebarRow(id: draft.id, selectionID: draft.id, isGroup: false,
            key: .init(title: "draft"), content: AnyView(draftRowContent))]
        if shouldShowInitialSessionLoading || sidebarGroups.isEmpty {
            rows.append(NativeSidebarRow(id: "chats-header", selectionID: nil, isGroup: true,
                key: .init(title: "chats"), content: AnyView(Text(LocalizedStringResource("CHAT_LIST_TITLE", defaultValue: "Chats")).font(.caption).foregroundStyle(.secondary))))
            let content: AnyView
            let key: String
            if shouldShowInitialSessionLoading {
                content = AnyView(sidebarLoadingRow(title: "COMMON_LOADING")); key = "loading"
            } else if visibleSearchKeyword.isEmpty {
                content = AnyView(Text("CHAT_LIST_EMPTY").foregroundStyle(.secondary)); key = "empty"
            } else if shouldShowSidebarSearchLoading {
                content = AnyView(sidebarLoadingRow(title: "SEARCH_IN_PROGRESS")); key = "searching"
            } else {
                content = AnyView(Text(String(format: NSLocalizedString("CHAT_SEARCH_NO_MATCHES", value: "No chats match \"%@\"", comment: ""), visibleSearchKeyword))); key = visibleSearchKeyword
            }
            rows.append(NativeSidebarRow(id: "status", selectionID: nil, isGroup: false,
                key: .init(title: key), content: content))
        } else {
            for group in sidebarGroups {
                rows.append(NativeSidebarRow(id: group.id, selectionID: nil, isGroup: true,
                    key: .init(title: String(describing: group.id), calendarDay: Calendar.autoupdatingCurrent.startOfDay(for: Date())), content: AnyView(group.section.title.font(.caption).foregroundStyle(.secondary))))
                for session in group.sessions {
                    rows.append(NativeSidebarRow(id: session.id, selectionID: session.id, isGroup: false,
                        key: .init(title: session.displayTitle, lastMessageID: session.lastMessageID, preview: searchPreview(for: session), isRenaming: renamingSession?.id == session.id),
                        content: AnyView(macSessionRow(session).contextMenu { sessionContextMenu(for: session) }),
                        measurementContent: AnyView(sessionRowContent(session)), canDelete: true))
                }
            }
            if let anchor = nextPageAnchor {
                rows.append(NativeSidebarRow(id: "next-page", selectionID: nil, isGroup: false,
                    key: .init(title: "next-page", lastMessageID: anchor),
                    content: AnyView(pageFooter(after: anchor)),
                    measurementContent: AnyView(sidebarLoadingRow(title: "COMMON_LOADING"))))
            }
            if shouldShowSidebarSearchLoading {
                rows.append(NativeSidebarRow(id: "status", selectionID: nil, isGroup: false,
                    key: .init(title: "searching"), content: AnyView(sidebarLoadingRow(title: "SEARCH_IN_PROGRESS"))))
            }
        }
        return rows
    }

    private func macSessionRow(_ session: ChatSession) -> some View {
        sessionRowContent(session)
            .popover(isPresented: renamePopoverBinding(for: session), arrowEdge: .trailing) {
                renameSheetView()
            }
    }
    #endif

    #if !os(macOS)
    @ViewBuilder
    private func sidebarSessionsContent<SessionRow: View>(
        clearStatusBackground: Bool,
        @ViewBuilder sessionRow: @escaping (ChatSession) -> SessionRow
    ) -> some View {
        if shouldShowInitialSessionLoading || sidebarGroups.isEmpty {
            Section(LocalizedStringResource("CHAT_LIST_TITLE", defaultValue: "Chats")) {
                Group {
                    if shouldShowInitialSessionLoading {
                        sidebarLoadingRow(title: "COMMON_LOADING")
                    } else if visibleSearchKeyword.isEmpty {
                        ContentUnavailableView(
                            LocalizedStringKey("CHAT_LIST_EMPTY"),
                            systemImage: "text.bubble",
                            description: Text("VOICE_START_NEW_CHAT_HINT")
                        )
                    } else if shouldShowSidebarSearchLoading {
                        sidebarLoadingRow(title: "SEARCH_IN_PROGRESS")
                    } else {
                        ContentUnavailableView(
                            LocalizedStringKey("SEARCH_NO_RESULTS"),
                            systemImage: "magnifyingglass",
                            description: Text("SEARCH_RETRY_HINT")
                        )
                    }
                }
                .listRowBackground(clearStatusBackground ? Color.clear : nil)
            }
        } else {
            ForEach(sidebarGroups) { group in
                Section {
                    ForEach(group.sessions) { session in
                        sessionRow(session)
                            .contextMenu { sessionContextMenu(for: session) }
                            #if os(visionOS)
                            .tag(session.id)
                            #endif
                    }
                    .onDelete { offsets in
                        handleSwipeDelete(at: offsets, within: group.sessions)
                    }
                } header: {
                    group.section.title
                }
            }
            if let anchor = nextPageAnchor {
                pageFooter(after: anchor)
                    .listRowBackground(clearStatusBackground ? Color.clear : nil)
            }
            if shouldShowSidebarSearchLoading {
                Section {
                    sidebarLoadingRow(title: "SEARCH_IN_PROGRESS")
                }
            }
        }
    }
    #endif

    #if !os(macOS) && !os(visionOS)
    private var iosSidebar: some View {
        List {
            if searchKeyword.isEmpty {
                Section {
                    NavigationLink(value: ChatSessionNavigationRoute(
                        sessionID: chatSessionsViewModel.draftSession.id
                    )) {
                        draftRowContent
                    }
                    .disabled(!chatSessionsViewModel.canStartNewSession)
                }
            }
            sidebarSessionsContent(clearStatusBackground: true) { session in
                NavigationLink(value: ChatSessionNavigationRoute(
                    sessionID: session.id,
                    searchQuery: visibleSearchKeyword
                )) {
                    sessionRowContent(session)
                }
            }
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        .listStyle(.insetGrouped)
        .navigationTitle(ApplicationInformation.name)
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $searchText, prompt: Text("CHAT_SEARCH_PLACEHOLDER"))
        .toolbar {
            if #available(iOS 26.0, *) {
                ToolbarItem(placement: .bottomBar) { settingsToolbarButton }
                ToolbarSpacer(placement: .bottomBar)
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
                ToolbarSpacer(placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) { newChatToolbarButton }
            } else {
                ToolbarItemGroup(placement: .bottomBar) {
                    settingsToolbarButton
                    Spacer()
                    newChatToolbarButton
                }
            }
        }
        #else
        .listStyle(.insetGrouped)
        #endif
    }

    private var settingsToolbarButton: some View {
        Button(action: onOpenSettings) {
            Label(LocalizedStringResource("SETTINGS_TITLE", defaultValue: "Settings"), systemImage: "gear")
        }
    }

    private var newChatToolbarButton: some View {
        Button(action: selectDraftSession) {
            Label(LocalizedStringResource("CHAT_TITLE_NEW", defaultValue: "New Chat"), systemImage: "square.and.pencil")
        }
        .disabled(!chatSessionsViewModel.canStartNewSession)
    }
    #endif

    #if os(visionOS)
    private var visionSidebar: some View {
        List(selection: $sidebarSelectionID) {
            Section {
                draftRowContent
                    .onTapGesture { selectDraftSession() }
                    .tag(chatSessionsViewModel.draftSession.id)
            }
            sidebarSessionsContent(clearStatusBackground: false) { session in
                sessionRowContent(session)
                    .onTapGesture { selectSessionFromSidebar(session) }
            }
        }
        .onChange(of: sidebarSelectionID) { _, sessionID in
            selectMacSession(with: sessionID)
        }
        .onChange(of: chatSessionsViewModel.selectedSessionID, initial: true) { _, sessionID in
            synchronizeSidebarSelection(with: sessionID)
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 10) {
            SidebarSearchHeader(searchText: $searchText)
        }
        .safeAreaInset(edge: .bottom) {
            SidebarSettingsFooter(onOpenSettings: onOpenSettings)
        }
    }
    #endif

    private var draftRowContent: some View {
        HStack(spacing: sidebarRowSpacing) {
            Image(systemName: "plus.circle.fill")
                .foregroundStyle(.secondary)
            Text(LocalizedStringResource("CHAT_TITLE_NEW", defaultValue: "New Chat"))
                .font(sidebarRowTitleFont)
            Spacer()
        }
        .padding(.vertical, sidebarRowVerticalPadding)
        .contentShape(Rectangle())
    }

    private func sessionRowContent(_ session: ChatSession) -> some View {
        HStack(spacing: sidebarRowSpacing) {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayTitle)
                    .font(sidebarRowTitleFont)
                    .lineLimit(1)
                Group {
                    if let match = searchPreview(for: session) {
                        sidebarPreviewText(for: match)
                    } else {
                        SidebarLatestMessage(session: session, viewModel: chatSessionsViewModel)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, sidebarRowVerticalPadding)
        .contentShape(Rectangle())
    }

    #if os(macOS)
    private let sidebarRowSpacing: CGFloat = 8
    private let sidebarRowTitleFont: Font = .headline
    private let sidebarRowVerticalPadding: CGFloat = 4
    private let sidebarLoadingRowVerticalPadding: CGFloat = 6
    #elseif os(visionOS)
    private let sidebarRowSpacing: CGFloat = 12
    private let sidebarRowTitleFont: Font = .body.weight(.semibold)
    private let sidebarRowVerticalPadding: CGFloat = 10
    private let sidebarLoadingRowVerticalPadding: CGFloat = 10
    #else
    private let sidebarRowSpacing: CGFloat = 12
    private let sidebarRowTitleFont: Font = .body.weight(.semibold)
    private let sidebarRowVerticalPadding: CGFloat = 6
    private let sidebarLoadingRowVerticalPadding: CGFloat = 6
    #endif

}

#Preview {
    let settingsManager = SettingsManager.shared
    let chatSessions = ChatSessionsViewModel(
        settingsManager: settingsManager,
        reachability: ServerReachabilityMonitor.shared,
        audioManager: GlobalAudioManager.shared
    )
    let container = try! ModelContainer(
        for: Schema([
            ChatSession.self,
            ChatMessage.self,
            AppSettings.self
        ], version: StartupPersistentStore.version),
        configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
    )
    _ = chatSessions.attach(context: container.mainContext)

    return SidebarView(
        onConversationTap: { _ in },
        onOpenSettings: {}
    )
    .modelContainer(container)
    .environmentObject(chatSessions)
}

/// Only mounted rows retain their last message. Measuring the native table
/// or grouping history never needs to read a conversation's message bodies.
private struct SidebarLatestMessage: View {
    let session: ChatSession
    let viewModel: ChatSessionsViewModel
    @State private var message: ChatMessage?

    var body: some View {
        subtitle
            .task(id: session.lastMessageID) {
                guard !Task.isCancelled else { return }
                message = viewModel.latestMessage(for: session)
            }
            .onDisappear { message = nil }
    }

    private var subtitle: Text {
        if session.lastMessageID == nil && session.lastMessageAt == nil {
            return Text(LocalizedStringResource("CHAT_FRESH_CONVERSATION", defaultValue: "No messages yet"))
        }
        if let message, message.id == session.lastMessageID {
            let text = message.sidebarPreviewText
            if !text.isEmpty { return Text(verbatim: text) }
        }
        return Text(LocalizedStringResource("CHAT_NO_RECENT_REPLIES", defaultValue: "No recent replies"))
    }
}

#if os(macOS)
import AppKit

private struct NativeSidebarRow {
    struct Key: Equatable {
        let title: String
        var lastMessageID: UUID? = nil
        var preview: SidebarSessionPreview? = nil
        var isRenaming = false
        var calendarDay: Date? = nil
    }
    let id: AnyHashable
    let selectionID: UUID?
    let isGroup: Bool
    let key: Key
    let content: AnyView
    var measurementContent: AnyView? = nil
    var canDelete = false
}

private struct NativeSidebarList: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection
    let rows: [NativeSidebarRow]
    @Binding var selection: UUID?
    let contentInsets: EdgeInsets
    let onDelete: (UUID) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NativeSidebarScrollView, context: Context) -> CGSize? {
        // The parent owns the viewport size; the table's document height must
        // not feed back into the scroll view's fitting size during layout.
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    func makeNSView(context: Context) -> NativeSidebarScrollView {
        let scroll = NativeSidebarScrollView()
        let table = NativeSidebarTableView()
        table.onDelete = { [weak coordinator = context.coordinator] in
            coordinator?.deleteSelection()
        }
        table.headerView = nil
        table.style = .sourceList
        table.floatsGroupRows = false
        table.usesAutomaticRowHeights = false
        table.rowSizeStyle = .custom
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("sidebar"))
        column.minWidth = 0
        table.addTableColumn(column)
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.autoresizingMask = [.width]
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        context.coordinator.table = table
        scroll.onWidthChange = { [weak coordinator = context.coordinator] width in
            coordinator?.apply(width: width)
        }
        return scroll
    }

    func updateNSView(_ scroll: NativeSidebarScrollView, context: Context) {
        // SwiftUI owns the search, toolbar, and footer safe area. The native
        // scroll view fills that area and receives its insets exactly once.
        scroll.contentInsets = NSEdgeInsets(
            top: contentInsets.top,
            left: layoutDirection == .leftToRight ? contentInsets.leading : contentInsets.trailing,
            bottom: contentInsets.bottom,
            right: layoutDirection == .leftToRight ? contentInsets.trailing : contentInsets.leading
        )
        let coordinator = context.coordinator
        coordinator.selection = $selection
        coordinator.onDelete = onDelete
        coordinator.pendingRows = rows
        coordinator.environment = RowEnvironment(
            colorScheme: colorScheme, locale: locale,
            dynamicTypeSize: dynamicTypeSize, layoutDirection: layoutDirection
        )
        coordinator.apply(width: scroll.contentSize.width)
    }

    static func dismantleNSView(_ scroll: NativeSidebarScrollView, coordinator: Coordinator) {
        scroll.onWidthChange = nil
        coordinator.table?.delegate = nil
        coordinator.table?.dataSource = nil
    }

    struct RowEnvironment: Equatable {
        var colorScheme = ColorScheme.light
        var locale = Locale.current
        var dynamicTypeSize = DynamicTypeSize.large
        var layoutDirection = LayoutDirection.leftToRight
        var groupInset: CGFloat = 0

        func content(for row: NativeSidebarRow, measuring: Bool = false) -> AnyView {
            AnyView((measuring ? row.measurementContent ?? row.content : row.content)
                .padding(.horizontal, row.isGroup ? groupInset : 0)
                .padding(.vertical, row.isGroup ? 2 : 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.colorScheme, colorScheme)
                .environment(\.locale, locale)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .environment(\.layoutDirection, layoutDirection))
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        struct LayoutRow {
            let row: NativeSidebarRow
            let height: CGFloat
        }
        struct Measurement {
            let key: NativeSidebarRow.Key
            let width: CGFloat
            let environment: RowEnvironment
            let height: CGFloat
        }
        var selection: Binding<UUID?>
        var onDelete: ((UUID) -> Void)?
        weak var table: NSTableView?
        var pendingRows: [NativeSidebarRow] = []
        var environment = RowEnvironment()
        private var appliedEnvironment = RowEnvironment()
        private var displayed: [LayoutRow] = []
        private var measurements: [AnyHashable: Measurement] = [:]
        private var width: CGFloat = 0
        private var isApplying = false
        private var lastSelectionID: UUID?
        private let measurer = NSHostingController(rootView: AnyView(EmptyView()))

        init(selection: Binding<UUID?>) {
            self.selection = selection
            super.init()
            measurer.sizingOptions = []
        }

        func apply(width proposedWidth: CGFloat) {
            guard let table, proposedWidth > 0, !isApplying else { return }
            isApplying = true
            defer { isApplying = false }
            // AppKit owns the source-list margins. A column is narrower than
            // the clip view; assigning the clip width makes the table overflow.
            table.sizeLastColumnToFit()
            let nextWidth = table.tableColumns[0].width
            environment.groupInset = table.rect(ofColumn: 0).minX
            let environmentChanged = appliedEnvironment != environment
            let widthChanged = width != nextWidth
            let idsChanged = displayed.map { $0.row.id } != pendingRows.map(\.id)
            if !environmentChanged, !widthChanged, !idsChanged,
               zip(displayed, pendingRows).allSatisfy({ $0.row.key == $1.key }) {
                synchronizeSelection()
                return
            }
            // Retain a row identity and its viewport position across actual
            // height/order changes; estimates never own this table's geometry.
            let scroll = table.enclosingScrollView
            let visibleTop = (scroll?.contentView.bounds.minY ?? 0) + (scroll?.contentInsets.top ?? 0)
            let visibleRow = table.row(at: NSPoint(x: table.bounds.midX, y: visibleTop))
            let wasEmpty = displayed.isEmpty
            let anchor: (id: AnyHashable, offset: CGFloat)? = displayed.indices.contains(visibleRow)
                ? (displayed[visibleRow].row.id, visibleTop - table.rect(ofRow: visibleRow).minY)
                : nil
            var changed = IndexSet()
            var changedHeights = IndexSet()
            let previous = Dictionary(uniqueKeysWithValues: displayed.map { ($0.row.id, $0) })
            let next = pendingRows.enumerated().map { index, row -> LayoutRow in
                let height: CGFloat
                if let measured = measurements[row.id], measured.key == row.key,
                   measured.width == nextWidth, measured.environment == environment {
                    height = measured.height
                } else {
                    measurer.rootView = environment.content(for: row, measuring: true)
                    height = ceil(measurer.sizeThatFits(in: CGSize(width: nextWidth, height: .greatestFiniteMagnitude)).height)
                    measurements[row.id] = Measurement(key: row.key, width: nextWidth, environment: environment, height: height)
                }
                if previous[row.id]?.height != height { changedHeights.insert(index) }
                if environmentChanged || widthChanged || previous[row.id]?.row.key != row.key {
                    changed.insert(index)
                }
                return LayoutRow(row: row, height: height)
            }
            displayed = next
            let retainedIDs = Set(pendingRows.map(\.id))
            measurements = measurements.filter { retainedIDs.contains($0.key) }
            width = nextWidth
            appliedEnvironment = environment
            if idsChanged {
                table.reloadData()
            } else if !changed.isEmpty {
                if !changedHeights.isEmpty {
                    table.noteHeightOfRows(withIndexesChanged: changedHeights)
                }
                for index in changed {
                    if let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? NativeSidebarCell {
                        cell.host.rootView = environment.content(for: displayed[index].row)
                    }
                }
            }
            if idsChanged || !changedHeights.isEmpty,
               let anchor, let index = displayed.firstIndex(where: { $0.row.id == anchor.id }),
               let scroll = table.enclosingScrollView {
                table.layoutSubtreeIfNeeded()
                let desiredY = table.rect(ofRow: index).minY + anchor.offset - scroll.contentInsets.top
                let minY = -scroll.contentInsets.top
                let maxY = max(minY, table.bounds.height - scroll.contentView.bounds.height + scroll.contentInsets.bottom)
                let point = NSPoint(x: scroll.contentView.bounds.minX, y: min(max(minY, desiredY), maxY))
                scroll.contentView.scroll(to: point)
                scroll.reflectScrolledClipView(scroll.contentView)
            } else if wasEmpty, let scroll {
                scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
                scroll.reflectScrolledClipView(scroll.contentView)
            }
            synchronizeSelection()
        }

        private func synchronizeSelection() {
            guard let table else { return }
            let selectionChanged = lastSelectionID != selection.wrappedValue
            lastSelectionID = selection.wrappedValue
            let selectedRow = displayed.firstIndex { $0.row.selectionID == selection.wrappedValue && $0.row.selectionID != nil }
            if let selectedRow, table.selectedRow != selectedRow {
                table.selectRowIndexes(IndexSet(integer: selectedRow), byExtendingSelection: false)
                if selectionChanged { table.scrollRowToVisible(selectedRow) }
            }
        }

        func deleteSelection() {
            guard let table else { return }
            deleteRow(table.selectedRow)
        }

        private func deleteRow(_ index: Int) {
            guard displayed.indices.contains(index), displayed[index].row.canDelete,
                  let id = displayed[index].row.selectionID else { return }
            onDelete?(id)
        }

        func tableView(_ tableView: NSTableView, rowActionsForRow row: Int, edge: NSTableView.RowActionEdge) -> [NSTableViewRowAction] {
            guard edge == .trailing, displayed[row].row.canDelete else { return [] }
            return [NSTableViewRowAction(style: .destructive, title: NSLocalizedString("COMMON_ACTION_DELETE", value: "Delete", comment: "")) { [weak self] _, index in
                self?.deleteRow(index)
            }]
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            displayed[row].row.selectionID == nil ? nil : displayed[row].row.key.title
        }

        func numberOfRows(in tableView: NSTableView) -> Int { displayed.count }
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { displayed[row].height }
        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { displayed[row].row.isGroup }
        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { displayed[row].row.selectionID != nil }
        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isApplying, let table, displayed.indices.contains(table.selectedRow) else { return }
            lastSelectionID = displayed[table.selectedRow].row.selectionID
            selection.wrappedValue = lastSelectionID
        }
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let identifier = NSUserInterfaceItemIdentifier("sidebar-row")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? NativeSidebarCell ?? NativeSidebarCell()
            cell.identifier = identifier
            cell.host.rootView = environment.content(for: displayed[row].row)
            return cell
        }
    }
}

private final class NativeSidebarTableView: NSTableView {
    var onDelete: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if (event.keyCode == 51 || event.keyCode == 117), event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            onDelete?()
        } else {
            super.keyDown(with: event)
        }
    }
}

private final class NativeSidebarScrollView: NSScrollView {
    var onWidthChange: ((CGFloat) -> Void)?
    override func layout() {
        super.layout()
        onWidthChange?(contentSize.width)
    }
}

private final class NativeSidebarCell: NSTableCellView {
    let host = NSHostingView(rootView: AnyView(EmptyView()))
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureHost()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureHost()
    }
    private func configureHost() {
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}
#endif
