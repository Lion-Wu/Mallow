import SwiftUI
import UniformTypeIdentifiers

struct DataManagementView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var coordinator: StartupDataCoordinator
    @StateObject private var model = DataManagementModel()
    @State private var showingImporter = false
    @State private var confirmingClear = false
    let commitEdits: () -> Void

    var body: some View {
        overview
        .navigationTitle("DATA_MANAGEMENT")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("COMMON_ACTION_CLOSE") { dismiss() }.disabled(model.isBusy)
            }
        }
        #endif
        .disabled(model.isBusy)
        .interactiveDismissDisabled(model.isBusy)
        .task {
            model.observeStorage(environment: environment)
            model.refreshUsage()
        }

        .alert("DATA_CLEAR_CONFIRMATION", isPresented: $confirmingClear) {
            Button("COMMON_ACTION_CANCEL", role: .cancel) {}
            Button("DATA_ACTION_CLEAR_APP_DATA", role: .destructive) {
                coordinator.resetDataAndRetry()
            }
        } message: { Text("DATA_CLEAR_WARNING") }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: DataBackupDocument.readableContentTypes) { result in
            switch result {
            case .success(let url): model.importBackup(url, environment: environment, commitEdits: commitEdits)
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .dataExportPresentation(model: model, source: .backup)
        .sheet(item: $model.passwordPrompt) { prompt in
            BackupPasswordView(prompt: prompt, model: model) { password in
                switch prompt {
                case .export:
                    model.passwordPrompt = nil
                    model.exportBackup(password: password, environment: environment, commitEdits: commitEdits)
                case .unlock(let url):
                    model.importBackup(url, password: password, environment: environment, commitEdits: commitEdits)
                }
            }
        }
        .sheet(item: $model.preview) { preview in
            DataImportPreviewView(preview: preview, progressMessage: model.progressMessage(for: .mergeImport), errorMessage: model.errorMessage) {
                model.preview = nil
            } confirm: {
                model.confirmImport(environment: environment, coordinator: coordinator, commitEdits: commitEdits)
            }
            .interactiveDismissDisabled(model.isBusy)
        }
        .errorAlert("DATA_MANAGEMENT", message: $model.errorMessage, when: model.preview == nil)
    }

    @ViewBuilder
    private var overview: some View {
        #if os(macOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                GroupBox {
                    storageOverview.padding(12)
                }
                HStack(alignment: .top, spacing: 16) {
                    GroupBox("SETTINGS_CHAT_MANAGEMENT") {
                        VStack(spacing: 0) { storageLinks }
                            .padding(.top, 8)
                    }
                    GroupBox("DATA_MANAGEMENT") {
                        VStack(spacing: 0) { maintenanceLinks }
                            .padding(.top, 8)
                    }
                }
                HStack {
                    Text("DATA_BACKUP_AND_RESTORE").font(.headline)
                    Spacer()
                    transferButtons
                }
                .controlSize(.large)
                Divider()
                clearDataButton.buttonStyle(.bordered).controlSize(.large)
            }
            .buttonStyle(.plain)
            .padding(24)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        #else
        Form {
            Section("STORAGE_TITLE") { storageOverview }
            Section("SETTINGS_CHAT_MANAGEMENT") { storageLinks }
            Section("DATA_MANAGEMENT") { maintenanceLinks }
            Section("DATA_BACKUP_AND_RESTORE") { transferButtons }
            Section {
                clearDataButton
            }
        }
        .formStyle(.grouped)
        #endif
    }

    private var clearDataButton: some View {
        Button(role: .destructive) { confirmingClear = true } label: {
            Label("DATA_ACTION_CLEAR_APP_DATA", systemImage: "trash")
        }
        .tint(.red)
        .foregroundStyle(.red)
    }

    private var storageOverview: some View {
        DataStorageChart(usage: model.usage, isLoading: model.progress?.kind == .loadUsage)
    }

    private var storageLinks: some View {
        Group {
            NavigationLink {
                DataChatStorageList(model: model, commitEdits: commitEdits)
            } label: { navigationRow("STORAGE_GROUP_BY_CHAT", systemImage: "bubble.left.and.bubble.right") }
            NavigationLink {
                DataAttachmentMessageList(model: model, commitEdits: commitEdits)
            } label: { navigationRow(LocalizedStringResource("STORAGE_IMAGES_AND_ATTACHMENTS", defaultValue: "Images and Attachments"), systemImage: "photo") }
        }
    }

    private var maintenanceLinks: some View {
        Group {
            NavigationLink {
                DataModelBrowser(model: model, commitEdits: commitEdits)
            } label: { navigationRow("DATA_MODEL_DATA", systemImage: "cpu") }
            NavigationLink {
                DataCleanupView(model: model, commitEdits: commitEdits)
            } label: { navigationRow("STORAGE_CACHE_AND_CLEANUP", systemImage: "internaldrive") }
        }
    }

    private var transferButtons: some View {
        Group {
            Menu {
                Button("DATA_BACKUP_STANDARD_ZIP", systemImage: "doc.zipper") {
                    model.exportBackup(password: nil, environment: environment, commitEdits: commitEdits)
                }
                Button("DATA_BACKUP_ENCRYPTED_ZIP", systemImage: "lock.doc") {
                    model.passwordPrompt = .export
                }
            } label: {
                DataOperationButtonLabel(title: "DATA_ACTION_EXPORT", systemImage: "square.and.arrow.up",
                    progressMessage: model.progressMessage(for: .exportBackup))
            }
            .menuOrder(.fixed)
            #if os(macOS)
            .fixedSize()
            #endif
            Button { showingImporter = true } label: {
                DataOperationButtonLabel(title: "DATA_ACTION_IMPORT", systemImage: "square.and.arrow.down",
                    progressMessage: model.progressMessage(for: .readImport))
            }
        }
        #if os(macOS)
        .buttonStyle(.bordered)
        #endif
    }

    private func navigationRow(_ title: LocalizedStringResource, systemImage: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage).foregroundStyle(.secondary).frame(width: 20)
            Text(title).multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            #if os(macOS)
            Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        .padding(12)
        #endif
        .contentShape(Rectangle())
    }

}

struct DataStorageChart: View {
    let usage: DataStorageUsage?
    let isLoading: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private var columns: [GridItem] {
        #if os(iOS)
        Array(repeating: GridItem(.flexible(), alignment: .leading),
              count: horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize ? 2 : 1)
        #else
        [GridItem(.adaptive(minimum: 260), alignment: .leading)]
        #endif
    }

    private struct Category: Identifiable {
        let title: LocalizedStringResource
        let bytes: Int64
        let color: Color
        let id: Int
    }

    private var categories: [Category] {
        [Category(title: LocalizedStringResource("CHAT_LIST_TITLE", defaultValue: "Chats"), bytes: usage?.chats ?? 0, color: .blue, id: 0),
         Category(title: LocalizedStringResource("CHAT_IMAGES", defaultValue: "Images"), bytes: usage?.images ?? 0, color: .purple, id: 1),
         Category(title: LocalizedStringResource("SETTINGS_TITLE", defaultValue: "Settings"), bytes: usage?.settings ?? 0, color: .teal, id: 2),
         Category(title: LocalizedStringResource("STORAGE_DOCUMENTS", defaultValue: "Documents"), bytes: usage?.documents ?? 0, color: .indigo, id: 4),
         Category(title: "STORAGE_CACHES", bytes: usage?.caches ?? 0, color: .pink, id: 5),
         Category(title: "STORAGE_TEMPORARY_FILES", bytes: usage?.temporaryFiles ?? 0, color: .yellow, id: 6),
         Category(title: "STORAGE_DATABASE_AND_OTHER", bytes: usage?.other ?? 0, color: .gray, id: 7)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("STORAGE_USED").font(.subheadline).foregroundStyle(.secondary)
                    if isLoading {
                        ProgressView().controlSize(.small).accessibilityLabel("COMMON_LOADING_ELLIPSIS")
                    }
                }
                Text(usage.map { formattedStorageSize($0.total) } ?? "—").font(.system(.title, design: .rounded).weight(.semibold))
                    .contentTransition(.numericText())
            }
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    ForEach(categories.filter { $0.bytes > 0 }) { category in
                        category.color
                            .frame(width: geometry.size.width * CGFloat(category.bytes) / CGFloat(max(usage?.total ?? 0, 1)))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(.quaternary)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .frame(height: 20)
            .accessibilityHidden(true)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(categories) { category in
                    let layout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                        : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
                    layout {
                        HStack(spacing: 8) {
                            Circle().fill(category.color).frame(width: 8, height: 8).accessibilityHidden(true)
                            Text(category.title)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Text(usage == nil ? "—" : formattedStorageSize(category.bytes)).monospacedDigit().foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.subheadline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }
}

private struct DataCleanupView: View {
    @ObservedObject var model: DataManagementModel
    let commitEdits: () -> Void
    @State private var selectedCleanup: DataCleanupCategory?

    var body: some View {
        Form {
            if let usage = model.usage {
                Section {
                    LabeledContent("STORAGE_RECLAIMABLE", value: formattedStorageSize(usage.reclaimable + (model.unusedFiles?.reduce(0) { $0 + $1.bytes } ?? 0)))
                        .font(.headline)
                }
                Section("STORAGE_NETWORK_CACHE") {
                    LabeledContent("STORAGE_USED", value: formattedStorageSize(usage.networkCache))
                    Button { selectedCleanup = .networkCache } label: {
                        DataOperationButtonLabel(title: LocalizedStringResource("STORAGE_ACTION_CLEAR_NETWORK_CACHE", defaultValue: "Clear Network Cache"), progressMessage: model.progressMessage(for: .cleanNetworkCache))
                    }
                    .disabled(usage.networkCache == 0)
                }
                Section("STORAGE_TEMPORARY_FILES") {
                    LabeledContent("STORAGE_RECLAIMABLE", value: formattedStorageSize(usage.reclaimableTemporaryFiles))
                    Button { selectedCleanup = .temporaryFiles } label: {
                        DataOperationButtonLabel(title: LocalizedStringResource("STORAGE_ACTION_REMOVE_TEMPORARY_FILES", defaultValue: "Remove Temporary Files"), progressMessage: model.progressMessage(for: .cleanTemporaryFiles))
                    }
                    .disabled(usage.reclaimableTemporaryFiles == 0)
                }
            }
            Section {
                NavigationLink {
                    DataCleanupReviewView(model: model, commitEdits: commitEdits)
                } label: {
                    Label("DATA_CLEANUP", systemImage: "externaldrive.badge.exclamationmark")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("STORAGE_CACHE_AND_CLEANUP")
        .disabled(model.isBusy)
        .alert(cleanupTitle, isPresented: Binding(
            get: { selectedCleanup != nil }, set: { if !$0 { selectedCleanup = nil } }
        )) {
            Button(cleanupTitle) {
                if let selectedCleanup { model.clean(selectedCleanup) }
                selectedCleanup = nil
            }
            Button("COMMON_ACTION_CANCEL", role: .cancel) { selectedCleanup = nil }
        } message: {
            Text(LocalizedStringResource("COMMON_IRREVERSIBLE_WARNING", defaultValue: "This action cannot be undone."))
        }
        .errorAlert("STORAGE_CACHE_AND_CLEANUP", message: $model.errorMessage)
    }

    private var cleanupTitle: String {
        selectedCleanup == .networkCache ? String(localized: "STORAGE_ACTION_CLEAR_NETWORK_CACHE", defaultValue: "Clear Network Cache") : String(localized: "STORAGE_ACTION_REMOVE_TEMPORARY_FILES", defaultValue: "Remove Temporary Files")
    }
}

struct DataImportPreviewView: View {
    let preview: DataImportPreview
    let progressMessage: String?
    private var isBusy: Bool { progressMessage != nil }
    let errorMessage: String?
    let cancel: () -> Void
    let confirm: () -> Void

    private let originalMessages: [UUID: ChatMessageBackup]
    private let mergedMessages: [UUID: ChatMessageBackup]
    private let messageChanges: [DataImportChange]
    private let messageChangesBySession: [UUID: [DataImportChange]]

    init(preview: DataImportPreview, progressMessage: String?, errorMessage: String?, cancel: @escaping () -> Void, confirm: @escaping () -> Void) {
        self.preview = preview
        self.progressMessage = progressMessage
        self.errorMessage = errorMessage
        self.cancel = cancel
        self.confirm = confirm
        let originals = Dictionary(uniqueKeysWithValues: preview.original.snapshot.messages.map { ($0.id, $0) })
        let merged = Dictionary(uniqueKeysWithValues: preview.merged.messages.map { ($0.id, $0) })
        originalMessages = originals
        mergedMessages = merged
        let changes = preview.changes.filter { change in
            guard let id = change.messageID, change.kind != .skipped else { return false }
            guard var old = originals[id], let new = merged[id] else { return true }
            old.activeChildMessageID = new.activeChildMessageID
            return old != new
        }
        messageChanges = changes
        messageChangesBySession = Dictionary(grouping: changes.filter { $0.sessionID != nil }, by: { $0.sessionID! })
    }

    private var affectedSessions: [ChatSessionBackup] {
        let ids = Set(messageChanges.compactMap(\.sessionID))
        let originals = Dictionary(uniqueKeysWithValues: preview.original.snapshot.sessions.map { ($0.id, $0) })
        return preview.merged.sessions.filter { session in
            ids.contains(session.id) || originals[session.id].map {
                $0.title != session.title || selectedMessage(in: $0, messages: originalMessages)?.id != selectedMessage(in: session, messages: mergedMessages)?.id
            } ?? true
        }.sorted { ($0.lastMessageAt ?? $0.createdAt) > ($1.lastMessageAt ?? $1.createdAt) }
    }

    private var otherChanges: [DataImportChange] {
        preview.changes.filter { $0.messageID == nil && $0.sessionID == nil && $0.kind != .skipped }
    }

    private var skippedCategories: [DataRecoveryCategory] {
        (preview.incoming.categories + preview.original.categories).filter {
            $0.skipped > 0 || $0.hasUnknownLoss || $0.hasPartialLoss
        }
    }

    private var skippedIssueCount: Int? {
        skippedCategories.contains { $0.hasUnknownLoss } ? nil : skippedCategories.reduce(0) { $0 + max($1.skipped, $1.issues.count) }
    }

    var body: some View {
        NavigationStack {
            Form {
                summary
                if !preview.removedCredentialIDs.isEmpty {
                    Section {
                        Text("DATA_BACKUP_SERVER_CHANGED")
                        ForEach(preview.merged.chatServers.filter { preview.removedCredentialIDs.contains($0.id) }, id: \.id) {
                            Text(verbatim: $0.name).foregroundStyle(.secondary)
                        }
                    }
                }
                Section { changeLinks }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(.red).textSelection(.enabled) }
                }
            }
            .inlineGroupedForm()
            .navigationTitle("DATA_IMPORT_PREVIEW")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("COMMON_ACTION_CANCEL", action: cancel).disabled(isBusy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: confirm) {
                        DataOperationButtonLabel(title: "DATA_ACTION_MERGE", progressMessage: progressMessage)
                    }
                    .disabled(isBusy || preview.count(.added) + preview.count(.updated) + preview.count(.branch) == 0 && preview.documents.isEmpty)
                }
            }
            .disabled(isBusy)
        }
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 720, minHeight: 520, idealHeight: 680)
        #endif
    }

    private var summary: some View {
        Section {
            #if os(iOS)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    statistics.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 16) { statistics }
            }
            .padding(.vertical, 8)
            #else
            HStack(alignment: .top, spacing: 20) { statistics }
            #endif
        }
    }

    @ViewBuilder
    private var statistics: some View {
        statistic("DATA_NEW_MESSAGES", count: messageChanges.filter { $0.kind == .added || $0.kind == .branch }.count)
        statistic("DATA_UPDATED_MESSAGES", count: messageChanges.filter { $0.kind == .updated }.count)
        statistic(LocalizedStringResource("DATA_ISSUES_FOUND", defaultValue: "Issues Found"), count: skippedIssueCount)
    }

    @ViewBuilder
    private var changeLinks: some View {
        NavigationLink {
            List(affectedSessions, id: \.id) { session in
                NavigationLink {
                    conversation(session)
                        .navigationTitle(session.displayTitle)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.displayTitle).lineLimit(2)
                        Text(String(localized: "DATA_CHANGED_MESSAGES", defaultValue: "Changed Messages") + " · " + (messageChangesBySession[session.id]?.count ?? 0).formatted())
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .overlay {
                if affectedSessions.isEmpty {
                    ContentUnavailableView("DATA_EMPTY", systemImage: "bubble.left.and.bubble.right")
                }
            }
            .navigationTitle("DATA_CHAT_CHANGES")
        } label: { previewRow("DATA_CHAT_CHANGES", count: affectedSessions.count) }
        if !otherChanges.isEmpty {
            NavigationLink {
                List(otherChanges) { change in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(change.category == change.name ? change.name : change.category + " · " + change.name)
                        Text(change.kind == .added ? LocalizedStringKey("DATA_IMPORT_ADD_DESCRIPTION") : LocalizedStringKey("DATA_IMPORT_REPLACE_DESCRIPTION"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }.navigationTitle("DATA_SETTINGS_AND_PRESETS")
            } label: { previewRow("DATA_SETTINGS_AND_PRESETS", count: otherChanges.count) }
        }
        if !preview.documents.isEmpty {
            NavigationLink {
                List(preview.documents, id: \.destination) { file in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: file.destination)
                        if file.source != file.destination {
                            Text(verbatim: file.source).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.navigationTitle("STORAGE_DOCUMENTS")
            } label: { previewRow("STORAGE_DOCUMENTS", count: preview.documents.count) }
        }
        if affectedSessions.isEmpty && otherChanges.isEmpty && preview.documents.isEmpty {
            Text("DATA_IMPORT_ALREADY_PRESENT")
        }
        if !skippedCategories.isEmpty {
            NavigationLink {
                skippedItems.navigationTitle(LocalizedStringResource("DATA_ISSUES_FOUND", defaultValue: "Issues Found"))
            } label: { previewRow(LocalizedStringResource("DATA_ISSUES_FOUND", defaultValue: "Issues Found"), count: skippedIssueCount) }
        }
    }

    private func previewRow(_ title: LocalizedStringResource, count: Int?) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(count?.formatted() ?? String(localized: "COMMON_UNKNOWN", defaultValue: "Unknown")).foregroundStyle(.secondary)
        }
    }

    private func statistic(_ title: LocalizedStringResource, count: Int?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(count?.formatted() ?? String(localized: "COMMON_UNKNOWN", defaultValue: "Unknown")).font(.title.bold())
            Text(title).font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func conversation(_ session: ChatSessionBackup) -> some View {
        let original = preview.original.snapshot.sessions.first { $0.id == session.id }
        let messages = mergedMessages
        let changes = (messageChangesBySession[session.id] ?? []).sorted {
            ($0.messageID.flatMap { messages[$0]?.createdAt } ?? .distantPast) < ($1.messageID.flatMap { messages[$0]?.createdAt } ?? .distantPast)
        }
        return Form {
            if original == nil || original?.title != session.title {
                Section {
                    if original == nil { Text(LocalizedStringResource("CHAT_TITLE_NEW", defaultValue: "New Chat")) }
                    if let original, original.title != session.title {
                        HStack {
                            Text(verbatim: original.displayTitle)
                            Image(systemName: "arrow.forward")
                                .accessibilityHidden(true)
                            Text(verbatim: session.displayTitle)
                        }
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if !changes.isEmpty {
                Section(LocalizedStringResource("DATA_CHANGED_MESSAGES", defaultValue: "Changed Messages")) {
                    ForEach(changes) { change in
                        if let id = change.messageID, let message = messages[id] {
                            NavigationLink {
                                messageChange(change, message: message)
                                    .navigationTitle(change.kind == .updated ? LocalizedStringKey("DATA_ACTION_UPDATE_MESSAGE") : LocalizedStringKey("MESSAGE_DETAILS"))
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    if !message.content.isEmpty {
                                        Text(message.content).lineLimit(2)
                                    } else if message.imageAttachmentReferencesData != nil {
                                        Label(LocalizedStringResource("CHAT_IMAGES", defaultValue: "Images"), systemImage: "photo")
                                    } else {
                                        Text("DATA_EMPTY").foregroundStyle(.secondary)
                                    }
                                    HStack {
                                        if let createdAt = message.createdAt { Text(createdAt, style: .date) }
                                        Text(change.kind == .updated ? LocalizedStringKey("DATA_ACTION_UPDATE_MESSAGE") : change.kind == .branch ? LocalizedStringKey("CHAT_BRANCH_NEW") : LocalizedStringKey("DATA_IMPORT_ADD_DESCRIPTION"))
                                    }.font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            if changes.isEmpty, let original,
               let selected = selectedMessage(in: session, messages: messages),
               selected.id != selectedMessage(in: original, messages: originalMessages)?.id {
                Section {
                    DataImportMessageView(message: selected)
                } header: {
                    Text("DATA_IMPORT_BRANCH_PREVIEW")
                }
            }
        }
        .inlineGroupedForm()
    }

    private func messageChange(_ change: DataImportChange, message: ChatMessageBackup) -> some View {
        Form {
            if change.kind == .updated {
                Section(LocalizedStringResource("MESSAGE_TITLE", defaultValue: "Message")) { DataImportMessageView(message: message) }
                if let old = originalMessages[message.id] {
                    Section {
                        Text("DATA_IMPORT_REPLACED_FIELDS")
                            .foregroundStyle(.secondary)
                        ForEach(updatedFields(from: old, to: message), id: \.self) { field in
                            Text(field)
                        }
                    } header: {
                        Text("DATA_ACTION_UPDATE_MESSAGE")
                    }
                }
            } else {
                if let parent = message.parentID.flatMap({ mergedMessages[$0] }) {
                    Section {
                        DataImportMessageView(message: parent)
                    } header: {
                        Text("DATA_IMPORT_AFTER_MESSAGE")
                    }
                } else {
                    Section { Text("DATA_IMPORT_CHAT_START").foregroundStyle(.secondary) }
                }
                if change.kind == .branch {
                    let existing = preview.original.snapshot.messages.filter {
                        $0.sessionID == message.sessionID && $0.parentID == message.parentID
                    }.sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
                    if !existing.isEmpty {
                        Section("DATA_IMPORT_EXISTING_BRANCH") {
                            ForEach(existing, id: \.id) { DataImportMessageView(message: $0) }
                        }
                    }
                }
                Section {
                    DataImportMessageView(message: message)
                } header: {
                    Text(change.kind == .branch ? LocalizedStringKey("DATA_IMPORT_ADDED_BRANCH") : LocalizedStringKey("DATA_IMPORT_ADDED_MESSAGE"))
                }
            }
        }
        .inlineGroupedForm()
    }

    private struct RecoverySection: Identifiable {
        let category: DataRecoveryCategory
        let isLocal: Bool
        var id: String { (isLocal ? "local:" : "incoming:") + category.id }
    }

    private var skippedItems: some View {
        let sections = preview.incoming.categories.map { RecoverySection(category: $0, isLocal: false) }
            + preview.original.categories.map { RecoverySection(category: $0, isLocal: true) }
        return Form {
            ForEach(sections.filter { $0.category.skipped > 0 || $0.category.hasUnknownLoss || $0.category.hasPartialLoss }) { section in
                skippedSection(section.category, isLocal: section.isLocal)
            }
        }
        .inlineGroupedForm()
    }

    private func selectedMessage(in session: ChatSessionBackup, messages: [UUID: ChatMessageBackup]) -> ChatMessageBackup? {
        var message = session.activeRootMessageID.flatMap { messages[$0] }
        while let next = message?.activeChildMessageID.flatMap({ messages[$0] }) {
            message = next
        }
        return message
    }

    private func skippedSection(_ category: DataRecoveryCategory, isLocal: Bool) -> some View {
        Section {
            ForEach(category.problems.indices, id: \.self) { index in
                Text(category.problems[index])
            }
            if category.hasUnknownLoss && category.problems.isEmpty {
                Text("RECOVERY_CATEGORY_UNREADABLE")
                    .foregroundStyle(.secondary)
            }
            if category.hasPartialLoss { Text("RECOVERY_CONTENT_INCOMPLETE").foregroundStyle(.secondary) }
            ForEach(category.issues) { issue in
                NavigationLink {
                    Form {
                        DataRecoveryIssueSections(issue: issue)
                    }
                    .inlineGroupedForm()
                    .navigationTitle("DATA_ISSUE_DETAILS")
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(issue.name).lineLimit(2)
                        Text(issue.reason.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if category.issues.isEmpty {
                ForEach(category.skippedNames.indices, id: \.self) { index in
                    Text(category.skippedNames[index]).textSelection(.enabled)
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: 4) {
                Text(isLocal ? LocalizedStringKey("DATA_MERGE_INCOMPLETE") : LocalizedStringKey("DATA_IMPORT_RECORDS_UNMERGED"))
                HStack {
                    Text(category.title)
                    Spacer()
                    Text(category.hasUnknownLoss ? String(localized: "COMMON_UNKNOWN", defaultValue: "Unknown") : max(category.skipped, category.issues.count).formatted())
                }
            }
        }
    }

    private func updatedFields(from old: ChatMessageBackup, to new: ChatMessageBackup) -> [String] {
        var result: [String] = []
        func changed<T: Equatable>(_ title: String, _ before: T, _ after: T) {
            if before != after { result.append(title) }
        }
        changed(String(localized: "MODEL_TITLE", defaultValue: "Model"), old.modelIdentifier, new.modelIdentifier)
        changed(String(localized: "SETTINGS_SERVER_ADDRESS", defaultValue: "Server Address"), old.apiBaseURL, new.apiBaseURL)
        changed(String(localized: "MESSAGE_DATE", defaultValue: "Message Date"), old.createdAt, new.createdAt)
        changed(String(localized: "MESSAGE_RESPONSE_CONTENT", defaultValue: "Response Content"), old.assistantSegmentsData, new.assistantSegmentsData)
        changed(String(localized: "CHAT_CONVERSATION_CONTEXT", defaultValue: "Conversation Context"), old.openAIResponsesConversationItemsData, new.openAIResponsesConversationItemsData)
        changed(String(localized: "TOOLS_ACTIVITY", defaultValue: "Tool Activity"), old.toolActivityPlacementsData, new.toolActivityPlacementsData)
        changed(String(localized: "THINKING_SETTINGS", defaultValue: "Thinking Settings"), old.thinkingOptionRawValue, new.thinkingOptionRawValue)
        if old.requestID != new.requestID || old.providerResponseID != new.providerResponseID || old.requestContextFingerprint != new.requestContextFingerprint || old.requestUsedPreviousResponseID != new.requestUsedPreviousResponseID || old.requestPreviousResponseID != new.requestPreviousResponseID {
            result.append(String(localized: "DATA_REQUEST_RESPONSE_RECORDS", defaultValue: "Request and Response Records"))
        }
        if old.generationRounds != new.generationRounds || old.streamStartedAt != new.streamStartedAt || old.streamCompletedAt != new.streamCompletedAt {
            result.append(String(localized: "MESSAGE_GENERATION_STATISTICS", defaultValue: "Generation Statistics"))
        }
        if old.finishReason != new.finishReason || old.finishReasonSource != new.finishReasonSource || old.errorDescription != new.errorDescription || old.isActive != new.isActive {
            result.append(String(localized: "MESSAGE_COMPLETION_STATUS", defaultValue: "Completion Status"))
        }
        return result
    }
}

private struct DataImportMessageView: View {
    let message: ChatMessageBackup

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(message.isUser ? LocalizedStringResource("CHAT_ROLE_YOU") : LocalizedStringResource("CHAT_ROLE_ASSISTANT", defaultValue: "Assistant")).font(.subheadline.weight(.semibold))
                Spacer()
                if let createdAt = message.createdAt {
                    Text(createdAt, format: .dateTime).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !message.content.isEmpty {
                RichMarkdownView(markdown: message.content)
            } else if message.imageAttachmentReferencesData == nil {
                Text("DATA_EMPTY").foregroundStyle(.secondary)
            }
            if message.imageAttachmentReferencesData != nil { Label(LocalizedStringResource("CHAT_IMAGES", defaultValue: "Images"), systemImage: "photo").font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DataOperationButtonLabel: View {
    let title: LocalizedStringResource
    var systemImage: String? = nil
    let progressMessage: String?

    var body: some View {
        if let progressMessage {
            HStack(spacing: 8) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .accessibilityHidden(true)
                Text(progressMessage).lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(progressMessage))
        } else if let systemImage {
            Label(title, systemImage: systemImage)
        } else {
            Text(title)
        }
    }
}

func formattedStorageSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

struct DataRecoveryIssueSections: View {
    let issue: DataRecoveryIssue
    var showRawFieldNames = false
    var content: String? = nil
    var error: String? = nil

    var body: some View {
        Section(issue.reason.title) {
            Text(issue.explanation)
            ForEach(issue.fields, id: \.self) { field in
                VStack(alignment: .leading, spacing: 6) {
                    Text(DataRecoveryIssue.fieldTitle(field)).font(.headline)
                    if let explanation = issue.fieldProblems[field] {
                        Text(explanation).foregroundStyle(.secondary)
                    }
                    if showRawFieldNames {
                        Text(field).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
        Section(LocalizedStringResource("MESSAGE_TITLE", defaultValue: "Message")) {
            if let date = issue.date {
                Text(date, format: .dateTime).font(.caption).foregroundStyle(.secondary)
            }
            Text(content ?? issue.name).textSelection(.enabled)
            if let error { Text(error).foregroundStyle(.red) }
        }
    }
}

enum BackupPasswordPrompt: Identifiable, Hashable {
    case export
    case unlock(URL)

    var id: Self { self }
}

private struct BackupPasswordView: View {
    private enum Field { case password, confirmation }

    let prompt: BackupPasswordPrompt
    @ObservedObject var model: DataManagementModel
    let submit: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: Field?
    @State private var password = ""
    @State private var confirmation = ""
    #if !os(macOS)
    @State private var contentHeight: CGFloat?
    #endif

    private var canSubmit: Bool {
        !model.isBusy && BackupZIP.validPassword(password) && (prompt != .export || password == confirmation)
    }

    var body: some View {
        Group {
            #if os(macOS)
            content
                .frame(width: 400)
                .fixedSize(horizontal: false, vertical: true)
                .presentationSizing(.fitted)
            #else
            ScrollView {
                content
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(idealHeight: contentHeight)
            .presentationSizing(.form.fitted(horizontal: false, vertical: true))
            .presentationDetents([contentHeight.map { .height($0) } ?? .medium])
            #endif
        }
        .interactiveDismissDisabled(model.isBusy)
        .onAppear { focus = .password }
        .onChange(of: model.passwordRejected) { _, rejected in
            if rejected {
                password = ""
                focus = .password
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Label {
                    if prompt == .export {
                        Text("DATA_BACKUP_SET_PASSWORD")
                    } else {
                        Text("DATA_BACKUP_UNLOCK")
                    }
                } icon: {
                    Image(systemName: "lock.doc").foregroundStyle(.tint)
                }
                .font(.title2.bold())
                switch prompt {
                case .export:
                    Text("DATA_BACKUP_PASSWORD_NOTE")
                        .foregroundStyle(.secondary)
                case .unlock(let url):
                    Text(verbatim: url.lastPathComponent)
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                SecureField("DATA_BACKUP_PASSWORD", text: $password)
                    .textContentType(prompt == .export ? .newPassword : .password)
                    .focused($focus, equals: .password)
                    .submitLabel(prompt == .export ? .next : .continue)
                    .onSubmit {
                        if prompt == .export { focus = .confirmation }
                        else { confirm() }
                    }
                if prompt == .export {
                    SecureField("DATA_BACKUP_CONFIRM_PASSWORD", text: $confirmation)
                        .textContentType(.newPassword)
                        .focused($focus, equals: .confirmation)
                        .submitLabel(.done)
                        .onSubmit(confirm)
                }
                feedback.font(.footnote)
            }
            .textFieldStyle(.roundedBorder)
            .controlSize(.large)
            .privacySensitive()
            .autocorrectionDisabled()
            #if !os(macOS)
            .textInputAutocapitalization(.never)
            #endif

            HStack {
                if model.isBusy {
                    ProgressView().controlSize(.small).accessibilityLabel(Text("DATA_READING_IMPORT"))
                }
                Spacer()
                Button("COMMON_ACTION_CANCEL", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action: confirm) {
                    if prompt == .export { Text("DATA_ACTION_EXPORT") }
                    else { Text("COMMON_ACTION_CONTINUE") }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
            .buttonStyle(.bordered)
            #if !os(macOS)
            .controlSize(.large)
            #endif
        }
        .disabled(model.isBusy)
        .padding(24)
    }

    @ViewBuilder
    private var feedback: some View {
        if prompt == .export {
            if !confirmation.isEmpty && confirmation != password && (focus != .confirmation || !password.hasPrefix(confirmation)) {
                Text("DATA_BACKUP_PASSWORD_MISMATCH").foregroundStyle(.red)
            } else {
                Text("DATA_BACKUP_PASSWORD_LENGTH").foregroundStyle(.secondary)
            }
        } else if model.passwordRejected && password.isEmpty {
            Text("DATA_BACKUP_INVALID_PASSWORD").foregroundStyle(.red)
        } else if !password.isEmpty && !BackupZIP.validPassword(password) {
            Text("DATA_BACKUP_PASSWORD_LENGTH").foregroundStyle(.secondary)
        }
    }

    private func confirm() {
        guard canSubmit else { return }
        submit(password)
    }
}

struct DataExportPresentation: ViewModifier {
    let export: DataPreparedExport?
    let onFinish: (Error?) -> Void

    func body(content: Content) -> some View {
        #if os(macOS)
        content.fileExporter(
            isPresented: Binding(get: { export != nil }, set: { if !$0 { onFinish(nil) } }),
            document: export?.document, contentType: .zip,
            defaultFilename: export?.archive.url.deletingPathExtension().lastPathComponent
        ) { result in
            if case .failure(let error) = result { finish(error) } else { onFinish(nil) }
        }
        #else
        content.background {
            DataExportSharePresenter(url: export?.archive.url) { _, error in
                finish(error)
            }
            .frame(width: 1, height: 1)
        }
        #endif
    }

    private func finish(_ error: Error?) {
        onFinish((error as? CocoaError)?.code == .userCancelled ? nil : error)
    }
}

extension View {
    func errorAlert(_ title: LocalizedStringKey, message: Binding<String?>, when condition: Bool = true) -> some View {
        alert(title, isPresented: Binding(
            get: { message.wrappedValue != nil && condition },
            set: { if !$0 { message.wrappedValue = nil } }
        )) {
            Button("COMMON_ACTION_OK", role: .cancel) { message.wrappedValue = nil }
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }

    func inlineGroupedForm() -> some View {
        formStyle(.grouped)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    func dataExportPresentation(export: DataPreparedExport?, onFinish: @escaping (Error?) -> Void) -> some View {
        modifier(DataExportPresentation(export: export, onFinish: onFinish))
    }

    func dataExportPresentation(model: DataManagementModel, source: DataPreparedExport.Source) -> some View {
        dataExportPresentation(export: model.preparedExport?.source == source ? model.preparedExport : nil) { error in
            model.finishExport(source: source, error: error)
        }
    }
}
