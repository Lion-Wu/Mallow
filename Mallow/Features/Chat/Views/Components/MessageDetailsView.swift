//
//  MessageDetailsView.swift
//  Mallow
//
//  Created by Lion Wu on 2026/01/07.
//

import SwiftUI

struct MessageDetailsView: View {
    @Environment(\.dismiss) private var dismiss
    let message: ChatMessage
    let toolActivities: [ChatToolActivity]
    let toolActivityPlacements: [ChatToolActivityPlacement]
    let developerModeEnabled: Bool
    private let requestContextRows: [MessageDetailsRequestContextRow]

    init(
        message: ChatMessage,
        toolActivities: [ChatToolActivity] = [],
        toolActivityPlacements: [ChatToolActivityPlacement] = [],
        developerModeEnabled: Bool = false
    ) {
        self.message = message
        self.toolActivities = toolActivities
        self.toolActivityPlacements = toolActivityPlacements
        self.developerModeEnabled = developerModeEnabled
        self.requestContextRows = Self.makeRequestContextRows(for: message)
    }

    private enum MetricSourceBadge {
        case provider
        case local

        var icon: String {
            switch self {
            case .provider:
                return "cloud.fill"
            case .local:
                return "laptopcomputer"
            }
        }

        var color: Color {
            switch self {
            case .provider:
                return .blue
            case .local:
                return .secondary
            }
        }

        var legendText: LocalizedStringKey {
            switch self {
            case .provider:
                return "SETTINGS_MODEL_PROVIDER_DEFAULT"
            case .local:
                return "METADATA_RECORDED_LOCALLY"
            }
        }
    }

    private struct ToolTraceItem: Identifiable {
        let activity: ChatToolActivity
        let placement: ChatToolActivityPlacement?

        var id: String {
            activity.id
        }
    }

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    var body: some View {
        NavigationStack {
            ZStack {
                PlatformColor.groupedBackground
                    .ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        sourceIndicatorsHeader
                        identitySection
                        branchingSection
                        sessionSection
                        contentSection
                        requestContextSection

                        if !message.isUser {
                            assistantGenerationSection
                            assistantTimingSection
                            generationRoundsSection
                            toolTraceSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .frame(maxWidth: 860, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .background(PlatformColor.groupedBackground)
#if os(iOS) || os(tvOS)
                .scrollContentBackground(.hidden)
#endif
            }
            .navigationTitle("MESSAGE_DETAILS")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("COMMON_ACTION_CLOSE") { dismiss() }
                }
            }
        }
#if os(macOS)
        .frame(minWidth: 640, minHeight: 640)
#endif
    }

    @ViewBuilder
    private var identitySection: some View {
        sectionBox("DATA_IDENTITY", systemImage: "person.text.rectangle") {
            detailRow("MESSAGE_ID", fieldKey: "id", source: .local) { valueCode(message.id.uuidString) }
            detailRow(LocalizedStringResource("COMMON_CREATED_AT", defaultValue: "Created At"), fieldKey: "createdAt", source: message.createdAt == nil ? nil : .local) { valueDate(message.createdAt) }
            detailRow("MESSAGE_SENDER", fieldKey: "isUser", source: .local) { valueText(message.isUser ? String(localized: "CHAT_ROLE_USER", defaultValue: "User") : String(localized: "CHAT_ROLE_ASSISTANT", defaultValue: "Assistant")) }
            detailRow("COMMON_STATUS_ACTIVE", fieldKey: "isActive", source: .local) { valueText(formatBool(message.isActive)) }
        }
    }

    @ViewBuilder
    private var branchingSection: some View {
        sectionBox("CHAT_BRANCHING", systemImage: "point.topleft.down.curvedto.point.bottomright.up") {
            detailRow("MESSAGE_ACTIVE_CHILD_ID", fieldKey: "activeChildMessageID", source: .local) { valueCode(formatUUID(message.activeChildMessageID)) }
            detailRow("MESSAGE_PARENT_ID", fieldKey: "parentMessageID", source: .local) { valueCode(formatUUID(message.parentMessage?.id)) }
            detailRow("MESSAGE_CHILDREN", fieldKey: "childMessages.count", source: .local) { valueText("\(message.childMessages.count)") }

            if message.childMessages.isEmpty {
                detailRow("MESSAGE_CHILD_IDS", fieldKey: "childMessages[].id") { valueCode(nil) }
            } else {
                DisclosureGroup {
                    valueCode(message.childMessages.map(\.id.uuidString).joined(separator: "\n"))
                } label: {
                    fieldLabel("MESSAGE_CHILD_IDS", fieldKey: "childMessages[].id", source: .local)
                }
            }
        }
    }

    @ViewBuilder
    private var sessionSection: some View {
        sectionBox("CHAT_SESSION", systemImage: "bubble.left.and.bubble.right") {
            detailRow("CHAT_SESSION_ID", fieldKey: "session.id", source: .local) { valueCode(formatUUID(message.session?.id)) }
            detailRow("CHAT_SESSION_TITLE", fieldKey: "session.title", source: .local) { valueText(message.session?.displayTitle) }
            detailRow("CHAT_ACTIVE_ROOT_MESSAGE_ID", fieldKey: "session.activeRootMessageID", source: .local) { valueCode(formatUUID(message.session?.activeRootMessageID)) }
        }
    }

    @ViewBuilder
    private var contentSection: some View {
        sectionBox("COMMON_CONTENT", systemImage: "doc.text") {
            detailRow("MESSAGE_CHARACTER_COUNT", fieldKey: "characterCount", source: .local) { valueText("\(resolvedCharacterCount)") }
            detailRow("CHAT_IMAGE_ATTACHMENTS", fieldKey: "imageAttachments.count", source: .local) { valueText("\(message.imageAttachments.count)") }
            if !message.isUser || !message.assistantSegments.isEmpty {
                detailRow("MESSAGE_ASSISTANT_SEGMENTS", fieldKey: "assistantSegments", source: .local) {
                    valueCode(formatAssistantSegments(message.assistantSegments))
                }
            }
        }
    }

    @ViewBuilder
    private var requestContextSection: some View {
        sectionBox("MESSAGE_REQUEST_CONTEXT", systemImage: "doc.text.magnifyingglass") {
            ForEach(requestContextRows) { row in
                requestContextRow(row)
            }
        }
    }

    @ViewBuilder
    private func requestContextRow(_ row: MessageDetailsRequestContextRow) -> some View {
        detailRow(row.title, fieldKey: row.fieldKey, source: .local) {
            switch row.value {
            case .text(let value):
                valueText(value)
            case .code(let value):
                valueCode(value)
            case .date(let value):
                valueDate(value)
            }
        }
    }

    @ViewBuilder
    private var generationRoundsSection: some View {
        sectionBox("MESSAGE_REQUEST_METADATA", systemImage: "chart.xyaxis.line") {
            if message.generationRounds.isEmpty {
                generationRoundDetails(nil)
            }
            ForEach(Array(message.generationRounds.enumerated()), id: \.element.id) { index, round in
                DisclosureGroup {
                    generationRoundDetails(round)
                        .padding(.top, 8)
                } label: {
                    Text(String(format: String(localized: "MESSAGE_GENERATION_ROUND", defaultValue: "Generation Round %d"), index + 1))
                        .font(.headline)
                }
            }
        }
    }

    @ViewBuilder
    private func generationRoundDetails(_ round: ChatGenerationRound?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            detailRow("MODEL_IDENTIFIER", fieldKey: "requestedModel", source: round == nil ? nil : .local) { valueCode(round?.requestedModel) }
            detailRow("MODEL_PROVIDER_MODEL", fieldKey: "model", source: round?.providerModel == nil ? nil : .provider) { valueCode(round?.providerModel) }
            detailRow("MESSAGE_REQUEST_ID", fieldKey: "id", source: round == nil ? nil : .local) { valueCode(round?.id.uuidString) }
            detailRow("MESSAGE_REQUEST_URL", fieldKey: "requestURL", source: round == nil ? nil : .local) { valueCode(round?.requestURL) }
            detailRow("MESSAGE_REQUEST_STYLE", fieldKey: "requestStyle", source: round == nil ? nil : .local) { valueCode(round?.requestStyle.rawValue) }
            detailRow("THINKING_REQUESTED_PARAMETERS", fieldKey: "requestedThinking", source: round?.requestedThinking == nil ? nil : .local) {
                if let thinking = round?.requestedThinking {
                    if thinking.isEmpty {
                        valueText(String(localized: "COMMON_DEFAULT", defaultValue: "Default"))
                    } else {
                        valueCode(JSONValue.object(thinking).compactJSONString)
                    }
                } else {
                    valueText(nil)
                }
            }
            let thinking = round?.reportedThinking ?? [:]
            detailRow("THINKING_REPORTED_PARAMETERS", fieldKey: "providerFields", source: thinking.isEmpty ? nil : .provider) {
                valueCode(thinking.isEmpty ? nil : JSONValue.object(thinking).compactJSONString)
            }
            detailRow("MESSAGE_REQUEST_PREVIOUS_RESPONSE_ID", fieldKey: "previousResponseID", source: round?.previousResponseID == nil ? nil : .local) { valueCode(round?.previousResponseID) }
            detailRow("MESSAGE_PROVIDER_RESPONSE_ID", fieldKey: "providerResponseID", source: round?.providerResponseID == nil ? nil : .provider) { valueCode(round?.providerResponseID) }
            if round?.outcome == "completed", let finishReason = round?.finishReason {
                metricRow("MESSAGE_FINISH_REASON", fieldKey: "outcome", value: finishReason, source: .provider)
            } else {
                metricRow("MESSAGE_FINISH_REASON", fieldKey: "outcome", value: round?.outcome, source: .local)
            }

            metricRow("METRIC_OUTPUT_TOKEN_COUNT", fieldKey: "usage.output_tokens", value: formatInt(round?.outputTokens), source: .provider)
            metricRow(round?.requestStyle == .anthropicMessages ? "METRIC_UNCACHED_INPUT_TOKENS" : "METRIC_INPUT_TOKEN_COUNT", fieldKey: "usage.input_tokens", value: formatInt(round?.inputTokens), source: .provider)
            metricRow("METRIC_REASONING_OUTPUT_TOKENS", fieldKey: "usage.output_tokens_details", value: formatInt(round?.reasoningTokens), source: .provider)
            metricRow("METRIC_TOTAL_TOKEN_COUNT", fieldKey: "usage.total_tokens", value: formatInt(round?.totalTokens), source: .provider)
            metricRow("METRIC_CACHED_TOKENS", fieldKey: "usage.cached_tokens", value: formatInt(round?.cachedTokens), source: .provider)
            metricRow("METRIC_CACHE_WRITE_TOKENS", fieldKey: "usage.cache_write_tokens", value: formatInt(round?.cacheWriteTokens), source: .provider)
            metricRow("METRIC_REPORTED_COST", fieldKey: "usage.cost", value: formatDouble(round?.reportedCost, decimals: 8), source: .provider)
            if let rate = round?.providerTokensPerSecond {
                metricRow("METRIC_TOKENS_PER_SECOND", fieldKey: "tokens_per_second", value: formatDouble(rate, decimals: 3), source: .provider)
            } else {
                metricRow("METRIC_TOKENS_PER_SECOND", fieldKey: "localTokensPerSecond", value: formatDouble(round?.localTokensPerSecond, decimals: 3), source: .local)
            }
            metricRow("METRIC_TIME_TO_FIRST_TOKEN", fieldKey: "time_to_first_token_seconds", value: formatInterval(round?.providerTimeToFirstToken), source: .provider)
            dateRow("METRIC_STREAM_STARTED_AT", fieldKey: "startedAt", value: round?.startedAt, source: .local)
            dateRow("METRIC_FIRST_OUTPUT_AT", fieldKey: "firstOutputAt", value: round?.firstOutputAt, source: .local)
            dateRow("METRIC_STREAM_COMPLETED_AT", fieldKey: "endedAt", value: round?.endedAt, source: .local)
            metricRow("METRIC_TIME_TO_FIRST_OUTPUT", fieldKey: "localTimeToFirstOutput", value: formatInterval(round?.localTimeToFirstOutput), source: .local)
            metricRow("METRIC_RESPONSE_DURATION", fieldKey: "localDuration", value: formatInterval(round?.localDuration), source: .local)
            dateRow("METRIC_PROVIDER_CREATED_AT", fieldKey: "created_at", value: round?.providerCreatedAt, source: .provider)
            dateRow("METRIC_PROVIDER_COMPLETED_AT", fieldKey: "completed_at", value: round?.providerCompletedAt, source: .provider)
            let toolCallIDs = round?.toolCallIDs ?? []
            detailRow("TOOLS_CALLS", fieldKey: "toolCallIDs", source: toolCallIDs.isEmpty ? nil : .provider) { valueCode(toolCallIDs.joined(separator: "\n")) }
            if let fields = round?.providerFields, !fields.isEmpty {
                DisclosureGroup("MODEL_RETURNED_PROVIDER_DATA") {
                    valueCode(JSONValue.object(fields).compactJSONString)
                }
            } else {
                detailRow("MODEL_RETURNED_PROVIDER_DATA", fieldKey: "providerFields") { valueCode(nil) }
            }
        }
    }

    private func metricRow(_ title: LocalizedStringResource, fieldKey: String, value: String?, source: MetricSourceBadge) -> some View {
        detailRow(title, fieldKey: fieldKey, source: value == nil ? nil : source) { valueText(value) }
    }

    private func dateRow(_ title: LocalizedStringResource, fieldKey: String, value: Date?, source: MetricSourceBadge) -> some View {
        detailRow(title, fieldKey: fieldKey, source: value == nil ? nil : source) { valueDate(value) }
    }

    @ViewBuilder
    private var assistantGenerationSection: some View {
        sectionBox("CHAT_GENERATION", systemImage: "chart.xyaxis.line") {
            detailRow("MODEL_IDENTIFIER", fieldKey: "modelIdentifier", source: .local) { valueCode(message.modelIdentifier) }
            detailRow("SETTINGS_API_BASE_URL", fieldKey: "apiBaseURL", source: .local) { valueCode(message.apiBaseURL) }
            detailRow("THINKING_SETTING", fieldKey: "thinkingOptionRawValue", source: .local) { valueText(formatThinkingOption(message.thinkingOptionRawValue)) }
            detailRow("MESSAGE_REQUEST_ID", fieldKey: "requestID", source: .local) { valueCode(formatUUID(message.requestID)) }
            detailRow("MESSAGE_FINISH_REASON", fieldKey: "finishReason", source: finishReasonSourceBadge) { valueText(message.finishReason) }
            detailRow("MESSAGE_ERROR_DESCRIPTION", fieldKey: "errorDescription", source: .local) { valueWrappedText(message.errorDescription) }
            detailRow("MESSAGE_PROVIDER_RESPONSE_ID", fieldKey: "providerResponseID", source: message.providerResponseID == nil ? nil : .provider) { valueCode(message.providerResponseID) }
            let responseIDs = message.providerResponseIDs
            detailRow("MESSAGE_PROVIDER_RESPONSE_IDS", fieldKey: "providerResponseIDs", source: responseIDs.isEmpty ? nil : .provider) {
                valueCode(responseIDs.enumerated().map { index, responseID in
                    "\(index + 1). \(responseID)"
                }.joined(separator: "\n"))
            }
        }
    }

    @ViewBuilder
    private var assistantTimingSection: some View {
        sectionBox("MESSAGE_TIMING", systemImage: "clock") {
            dateRow("METRIC_STREAM_STARTED_AT", fieldKey: "streamStartedAt", value: message.resolvedStreamStartedAt, source: .local)
            dateRow("METRIC_STREAM_COMPLETED_AT", fieldKey: "streamCompletedAt", value: message.resolvedStreamCompletedAt, source: .local)
            metricRow("METRIC_STREAM_DURATION", fieldKey: "streamDuration", value: formatInterval(message.streamDuration), source: .local)
        }
    }

    private func sectionBox<Content: View>(
        _ title: LocalizedStringKey,
        systemImage: String,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        SectionBox(title: title, systemImage: systemImage, content: content)
    }

    private func detailRow<Value: View>(
        _ title: LocalizedStringResource,
        fieldKey: String,
        source: MetricSourceBadge? = nil,
        @ViewBuilder value: @escaping () -> Value
    ) -> some View {
        DetailRow(title: title, fieldKey: fieldKey, source: source, value: value)
    }

    private func fieldLabel(_ title: LocalizedStringResource, fieldKey: String, source: MetricSourceBadge? = nil) -> some View {
        FieldLabel(title: title, fieldKey: fieldKey, source: source)
    }

    private struct SectionBox<Content: View>: View {
        let title: LocalizedStringKey
        let systemImage: String
        @ViewBuilder let content: () -> Content

        var body: some View {
            VStack(alignment: .leading, spacing: 14) {
                Label(title, systemImage: systemImage)
                    .font(.headline)
                    .labelStyle(.titleAndIcon)

                VStack(alignment: .leading, spacing: 12) {
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(MessageDetailsChrome.sectionFill, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(MessageDetailsChrome.sectionBorder, lineWidth: 1)
            )
        }
    }

    private struct DetailRow<Value: View>: View {
        let title: LocalizedStringResource
        let fieldKey: String
        let source: MetricSourceBadge?
        @ViewBuilder let value: () -> Value

        var body: some View {
            #if os(macOS)
            HStack(alignment: .top, spacing: 14) {
                FieldLabel(title: title, fieldKey: fieldKey, source: source)
                    .frame(width: 240, alignment: .leading)
                value()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            #else
            VStack(alignment: .leading, spacing: 8) {
                FieldLabel(title: title, fieldKey: fieldKey, source: source)
                value()
            }
            #endif
        }
    }

    private struct FieldLabel: View {
        let title: LocalizedStringResource
        let fieldKey: String
        let source: MetricSourceBadge?

        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    if let source {
                        Image(systemName: source.icon)
                            .font(.caption2)
                            .foregroundStyle(source.color)
                    }
                }
                Text(fieldKey)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospaced()
            }
        }
    }

    private var toolTraceItems: [ToolTraceItem] {
        var seen = Set<String>()
        var items = toolActivityPlacements
            .sorted {
                if $0.offset == $1.offset {
                    return $0.id < $1.id
                }
                return $0.offset < $1.offset
            }
            .map { placement in
                seen.insert(placement.id)
                return ToolTraceItem(activity: placement.activity, placement: placement)
            }

        for activity in toolActivities.sorted(by: { $0.id < $1.id }) where !seen.contains(activity.id) {
            seen.insert(activity.id)
            items.append(ToolTraceItem(activity: activity, placement: nil))
        }
        return items
    }

    @ViewBuilder
    private var toolTraceSection: some View {
        sectionBox("TOOLS_TRACE", systemImage: "wrench.and.screwdriver") {
            let items = toolTraceItems
            detailRow("TOOLS_CALLS", fieldKey: "toolTrace.count", source: .local) {
                valueText(items.isEmpty ? String(localized: "COMMON_NONE", defaultValue: "None") : "\(items.count)")
            }

            detailRow("TOOLS_USED_LIST", fieldKey: "toolTrace[].toolName", source: .local) {
                valueCode(uniqueToolNames(from: items).joined(separator: "\n"))
            }

            ForEach(items) { item in
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 10) {
                        detailRow("TOOL_ACTIVITY_ID", fieldKey: "toolTrace[].id", source: .local) {
                            valueCode(item.activity.id)
                        }
                        detailRow("TOOLS_NAME", fieldKey: "toolTrace[].toolName", source: .local) {
                            valueCode(item.activity.toolName)
                        }
                        detailRow("COMMON_TITLE", fieldKey: "toolTrace[].title", source: .local) {
                            valueText(item.activity.title)
                        }
                        detailRow("MESSAGE_PHASE", fieldKey: "toolTrace[].phase", source: .local) {
                            valueText(formatToolPhase(item.activity.phase))
                        }
                        detailRow(LocalizedStringResource("COMMON_SUMMARY", defaultValue: "Summary"), fieldKey: "toolTrace[].summary", source: .local) {
                            valueWrappedText(item.activity.summary)
                        }
                        detailRow("COMMON_DISPLAYED_ITEMS", fieldKey: "toolTrace[].presentation", source: .local) {
                            if let presentation = item.activity.presentation, !presentation.items.isEmpty {
                                ChatToolPresentationView(presentation: presentation)
                            } else {
                                valueText(nil)
                            }
                        }
                        if developerModeEnabled {
                            detailRow("TOOLS_RESULT_PAYLOAD", fieldKey: "toolTrace[].resultPayload", source: .local) {
                                if let payload = item.activity.resultPayload, !payload.isEmpty {
                                    valueCode(JSONValue.object(payload).debugPreviewJSONString(
                                        maxCharacters: 12_000,
                                        maxDepth: 8,
                                        maxCollectionItems: 80
                                    ))
                                } else {
                                    valueCode(nil)
                                }
                            }
                        }
                        detailRow("TOOL_PLACEMENT_SCOPE", fieldKey: "toolTrace[].scope", source: .local) {
                            valueText(item.placement?.scope.rawValue)
                        }
                        detailRow("TOOL_PLACEMENT_OFFSET", fieldKey: "toolTrace[].offset", source: .local) {
                            valueText(item.placement.map { "\($0.offset)" })
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: iconName(forToolName: item.activity.toolName))
                            .foregroundStyle(.secondary)
                        Text(item.activity.toolName)
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 8)
                        Text(formatToolPhase(item.activity.phase))
                            .font(.caption)
                            .foregroundStyle(color(for: item.activity.phase))
                    }
                }
            }
        }
    }

    private func sourceLegendRow(_ source: MetricSourceBadge) -> some View {
        HStack(spacing: 8) {
            Image(systemName: source.icon)
                .foregroundStyle(source.color)
                .font(.caption)
            Text(source.legendText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var sourceIndicatorsHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { sourceLegend }
            VStack(alignment: .leading, spacing: 8) { sourceLegend }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .appChromedContainer(cornerRadius: 10, shadowOpacity: 0.18)
    }

    private var sourceLegend: some View {
        Group {
            sourceLegendRow(.provider)
            sourceLegendRow(.local)
        }
    }

    private func metricSourceBadge(from raw: String?) -> MetricSourceBadge? {
        guard let raw else { return nil }
        switch raw {
        case "provider":
            return .provider
        case "local":
            return .local
        default:
            return nil
        }
    }

    private var resolvedCharacterCount: Int {
        message.characterCount
    }

    private var finishReasonSourceBadge: MetricSourceBadge? {
        guard message.finishReason != nil else { return nil }
        return metricSourceBadge(from: message.finishReasonSource)
    }

    private var horizontalValueIndicators: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    private func valueCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PlatformColor.tertiaryGroupedBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(ChatTheme.chromeBorder, lineWidth: 1)
            )
    }

    private func valueCode(_ value: String?) -> some View {
        let raw = value ?? ""
        let isPlaceholder = raw.isEmpty
        let display = isPlaceholder ? String(localized: "COMMON_UNAVAILABLE", defaultValue: "Not Available") : raw
        return valueCard {
            ScrollView(.horizontal, showsIndicators: horizontalValueIndicators) {
                Text(display)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(isPlaceholder ? .secondary : .primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(.vertical, 1)
            }
        }
    }

    private func valueText(_ value: String?) -> some View {
        let raw = value ?? ""
        let isPlaceholder = raw.isEmpty
        let display = isPlaceholder ? String(localized: "COMMON_UNAVAILABLE", defaultValue: "Not Available") : raw
        return valueCard {
            Text(display)
                .font(.body)
                .foregroundStyle(isPlaceholder ? .secondary : .primary)
                .textSelection(.enabled)
        }
    }

    private func formatAssistantSegments(_ segments: [ChatAssistantSegment]) -> String {
        segments.enumerated().map { index, segment in
            let id = segment.itemID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let idLine = (id?.isEmpty == false) ? " id=\(id!)" : ""
            return "[\(index)] \(segment.kind.rawValue)\(idLine)\n\(segment.text)"
        }
        .joined(separator: "\n\n")
    }

    private func valueWrappedText(_ value: String?) -> some View {
        let raw = value ?? ""
        let isPlaceholder = raw.isEmpty
        let display = isPlaceholder ? String(localized: "COMMON_UNAVAILABLE", defaultValue: "Not Available") : raw
        return valueCard {
            Text(display)
                .font(.body)
                .foregroundStyle(isPlaceholder ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func valueDate(_ date: Date?) -> some View {
        if let date {
            let localized = DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .medium)
            let iso = Self.isoFormatter.string(from: date)

            valueCard {
                VStack(alignment: .leading, spacing: 4) {
                    Text(localized)
                        .font(.body)
                    ScrollView(.horizontal, showsIndicators: horizontalValueIndicators) {
                        Text(iso)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(.vertical, 1)
                    }
                }
            }
        } else {
            valueText(nil)
        }
    }

    private func formatBool(_ value: Bool) -> String {
        value ? String(localized: "COMMON_YES", defaultValue: "Yes") : String(localized: "COMMON_NO", defaultValue: "No")
    }

    private func formatInt(_ value: Int?) -> String? {
        guard let value else { return nil }
        return String(value)
    }

    private func formatUUID(_ value: UUID?) -> String? {
        value?.uuidString
    }

    private func formatDouble(_ value: Double?, decimals: Int) -> String? {
        guard let value, value.isFinite else { return nil }
        return String(format: "%.\(decimals)f", value)
    }

    private func formatInterval(_ value: TimeInterval?) -> String? {
        guard let value else { return nil }
        return String(format: "%.3fs", value)
    }

    private func formatThinkingOption(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        guard let option = ModelThinkingOption.normalized(raw) else {
            return raw
        }
        return "\(option.displayName) (\(option.rawValue))"
    }

    private func uniqueToolNames(from items: [ToolTraceItem]) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        for item in items {
            let name = item.activity.toolName
            guard !seen.contains(name) else { continue }
            seen.insert(name)
            names.append(name)
        }
        return names
    }

    private func formatToolPhase(_ phase: ChatToolActivityPhase) -> String {
        switch phase {
        case .generating:
            return String(localized: "CHAT_STATUS_GENERATING", defaultValue: "Generating")
        case .requested:
            return String(localized: "COMMON_REQUESTED", defaultValue: "Requested")
        case .authorizing:
            return String(localized: "TOOLS_AUTHORIZING", defaultValue: "Authorizing")
        case .running:
            return String(localized: "COMMON_STATUS_RUNNING", defaultValue: "Running")
        case .processing:
            return String(localized: "COMMON_PROCESSING", defaultValue: "Processing")
        case .succeeded:
            return String(localized: "COMMON_STATUS_SUCCEEDED", defaultValue: "Succeeded")
        case .failed:
            return String(localized: "COMMON_STATUS_FAILED", defaultValue: "Failed")
        case .denied:
            return String(localized: "TOOLS_STATUS_DENIED", defaultValue: "Denied")
        case .unsupported:
            return String(localized: "COMMON_UNSUPPORTED", defaultValue: "Unsupported")
        }
    }

    private func iconName(forToolName name: String) -> String {
        ChatToolRegistry.builtIn.registration(named: name)?.group.icon ?? "wrench.and.screwdriver"
    }

    private func color(for phase: ChatToolActivityPhase) -> Color {
        switch phase {
        case .generating, .requested, .authorizing, .running, .processing:
            return .secondary
        case .succeeded:
            return .green
        case .failed, .denied:
            return .orange
        case .unsupported:
            return .secondary
        }
    }

    @MainActor
    private static func makeRequestContextRows(for message: ChatMessage) -> [MessageDetailsRequestContextRow] {
        let rows: [MessageDetailsRequestContextRow] = [
            .code("MESSAGE_FINGERPRINT", fieldKey: "requestContextFingerprint", value: message.requestContextFingerprint),
            .text(
                "MESSAGE_PREVIOUS_RESPONSE_ID_USED",
                fieldKey: "requestUsedPreviousResponseID",
                value: Self.formatOptionalBoolValue(message.requestUsedPreviousResponseID)
            ),
            .code("MESSAGE_REQUEST_PREVIOUS_RESPONSE_ID", fieldKey: "requestPreviousResponseID", value: message.requestPreviousResponseID)
        ]

        return rows
    }

    private static func formatBoolValue(_ value: Bool) -> String {
        value ? String(localized: "COMMON_YES", defaultValue: "Yes") : String(localized: "COMMON_NO", defaultValue: "No")
    }

    private static func formatOptionalBoolValue(_ value: Bool?) -> String? {
        guard let value else { return nil }
        return formatBoolValue(value)
    }

}

private struct MessageDetailsRequestContextRow: Identifiable {
    enum Value {
        case text(String?)
        case code(String?)
        case date(Date?)
    }

    let id: String
    let title: LocalizedStringResource
    let fieldKey: String
    let value: Value

    static func text(_ title: LocalizedStringResource, fieldKey: String, value: String?) -> Self {
        Self(id: fieldKey, title: title, fieldKey: fieldKey, value: .text(value))
    }

    static func code(_ title: LocalizedStringResource, fieldKey: String, value: String?) -> Self {
        Self(id: fieldKey, title: title, fieldKey: fieldKey, value: .code(value))
    }

    static func date(_ title: LocalizedStringResource, fieldKey: String, value: Date?) -> Self {
        Self(id: fieldKey, title: title, fieldKey: fieldKey, value: .date(value))
    }
}

private enum MessageDetailsChrome {
    static var sectionFill: Color {
        Color.primary.opacity(0.045)
    }

    static var sectionBorder: Color {
        Color.primary.opacity(0.08)
    }
}

#Preview {
    let message: ChatMessage = {
        let session = ChatSession(title: "Preview Session")
        let now = Date()
        let message = ChatMessage(
            content: "Hello from the assistant.",
            isUser: false,
            isActive: false,
            createdAt: now.addingTimeInterval(-12),
            modelIdentifier: "preview-model",
            apiBaseURL: "http://localhost:1234",
            thinkingOptionRawValue: ModelThinkingOption.high.rawValue,
            requestID: UUID(),
            streamStartedAt: now.addingTimeInterval(-12),
            streamCompletedAt: now.addingTimeInterval(-10),
            finishReason: "stop",
            errorDescription: nil,
            session: session
        )
        session.messages.append(message)
        return message
    }()

    MessageDetailsView(message: message)
        .modelContainer(for: [ChatSession.self, ChatMessage.self, AppSettings.self], inMemory: true)
}
