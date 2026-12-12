//
//  ChatToolPresentationView.swift
//  Mallow
//
//  Created by Codex on 2026.06.25.
//

import SwiftUI
import Charts

enum ChatToolPresentationStyle {
    case full
    case compactGrid
}

struct ChatToolPresentationView: View {
    let presentation: ChatToolPresentation
    var style: ChatToolPresentationStyle = .full

    var body: some View {
        switch presentation.kind {
        case .calendar:
            calendarView
        case .reminders:
            remindersView
        case .table, .barChart:
            dataView
        }
    }

    @ViewBuilder
    private var calendarView: some View {
        if style == .compactGrid {
            compactGrid(tint: .red) {
                ForEach(presentation.items) { item in
                    ScheduleCard(original: item, event: true, compact: true)
                }
            }
        } else {
            fullListSection(systemImage: "calendar", tint: .red, dividerLeading: 64) { item in
                ScheduleCard(original: item, event: true, compact: false)
            }
        }
    }

    @ViewBuilder
    private var remindersView: some View {
        if style == .compactGrid {
            compactGrid(tint: .blue) {
                ForEach(presentation.items) { item in
                    ScheduleCard(original: item, event: false, compact: true)
                }
            }
        } else {
            fullListSection(systemImage: "checklist", tint: .blue, dividerLeading: 34) { item in
                ScheduleCard(original: item, event: false, compact: false)
            }
        }
    }

    private func fullListSection<Row: View>(
        systemImage: String,
        tint: Color,
        dividerLeading: CGFloat,
        @ViewBuilder row: @escaping (ChatToolPresentationItem) -> Row
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            presentationHeader(systemImage: systemImage, tint: tint, count: presentation.items.count)

            VStack(spacing: 0) {
                ForEach(Array(presentation.items.enumerated()), id: \.element.id) { index, item in
                    row(item)
                    if index < presentation.items.count - 1 {
                        Divider()
                            .padding(.leading, dividerLeading)
                            .opacity(0.58)
                    }
                }
            }
        }
        .padding(12)
        .background(presentationBackground(tint: tint))
    }

    private func compactGrid<Content: View>(
        tint: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        LazyVGrid(
            columns: [
                GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 8, alignment: .top)
            ],
            alignment: .leading,
            spacing: 8
        ) {
            content()
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ChatTheme.systemBubbleFill.opacity(0.42))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(tint.opacity(0.10))
                }
        )
    }

    private var dataView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: presentation.title).font(.headline)
            if presentation.kind == .barChart {
                ScrollView(.horizontal) {
                    Chart(presentation.items) { item in
                        if let value = item.subtitle.flatMap(Double.init), value.isFinite {
                            BarMark(x: .value("COMMON_NAME", item.title), y: .value("TOOLS_RESULT_DATA", value))
                                .annotation(position: value < 0 ? .bottom : .top) {
                                    Text(value, format: .number).font(.caption2)
                                }
                        }
                    }
                    .frame(width: max(240, CGFloat(presentation.items.count) * 76), height: 200)
                    .padding(.vertical, 16)
                }
            } else {
                let columns = presentation.items.first?.metadata.keys.sorted() ?? []
                ScrollView([.horizontal, .vertical]) {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        GridRow {
                            ForEach(columns, id: \.self) { name in Text(verbatim: name).bold() }
                        }
                        Divider()
                        ForEach(presentation.items) { item in
                            GridRow {
                                ForEach(columns, id: \.self) { key in
                                    Text(verbatim: item.metadata[key] ?? "").monospacedDigit()
                                }
                            }
                        }
                    }
                    .font(.caption)
                    .textSelection(.enabled)
                }
                .frame(height: min(300, CGFloat(presentation.items.count + 1) * 28 + 8))
            }
        }
        .padding(10)
        .background(presentationBackground(tint: .accentColor))
    }

    private func presentationHeader(systemImage: String, tint: Color, count: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.caption.weight(.bold))
                .foregroundStyle(tint)
                .frame(width: 20, height: 20)
                .background(Circle().fill(tint.opacity(0.12)))

            VStack(alignment: .leading, spacing: 1) {
                Text(presentation.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                if let subtitle = presentation.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)

            Text(itemCountText(count))
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.12)))
        }
    }

    private func itemCountText(_ count: Int) -> String {
        if count == 1 {
            return NSLocalizedString("DATA_SINGLE_ITEM", value: "1 item", comment: "Tool presentation item count")
        }
        return String.localizedStringWithFormat(
            NSLocalizedString("DATA_ITEM_COUNT", value: "%d items", comment: "Tool presentation item count"),
            count
        )
    }

    private func presentationBackground(tint: Color) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(ChatTheme.systemBubbleFill.opacity(0.72))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(tint.opacity(0.18))
            }
    }
}

private struct CalendarPresentationRow: View {
    let item: ChatToolPresentationItem
    let isCompact: Bool

    var body: some View {
        let info = ToolPresentationDateInterval(subtitle: item.subtitle)
        let row = HStack(alignment: .top, spacing: isCompact ? 8 : 10) {
            CalendarDateBadge(info: info, isCompact: isCompact)

            VStack(alignment: .leading, spacing: isCompact ? 4 : 5) {
                Text(item.title)
                    .font(isCompact ? .caption.weight(.semibold) : .caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                HStack(spacing: 5) {
                    ToolPresentationChip(
                        text: timeText(for: info),
                        systemImage: item.metadata["all_day"] == "true" ? "sun.max" : "clock",
                        tint: .red
                    )
                    if let calendar = item.metadata["calendar"], !calendar.isEmpty {
                        ToolPresentationChip(text: calendar, systemImage: "calendar", tint: .secondary)
                    }
                }

                if let detail = item.detail, !detail.isEmpty {
                    Label(detail, systemImage: "mappin.and.ellipse")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(isCompact ? 1 : 2)
                        .padding(.top, isCompact ? 0 : 1)
                }

                if let notes = item.metadata["notes"], !notes.isEmpty {
                    Label(notes, systemImage: "note.text")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(isCompact ? 1 : 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        if isCompact {
            row
                .padding(8)
                .background(compactRowBackground(tint: .red))
        } else {
            row
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func timeText(for info: ToolPresentationDateInterval) -> String {
        if item.metadata["all_day"] == "true" {
            if let start = info.start, let end = info.end, let last = Calendar.current.date(byAdding: .day, value: -1, to: end),
               !Calendar.current.isDate(start, inSameDayAs: last) {
                return start.formatted(date: .abbreviated, time: .omitted) + " – " + last.formatted(date: .abbreviated, time: .omitted)
            }
            return String(localized: "TOOLS_CALENDAR_ALL_DAY", defaultValue: "All day")
        }
        if let range = info.timeRangeText, !range.isEmpty {
            return range
        }
        return item.subtitle ?? String(localized: "COMMON_TIME_UNAVAILABLE", defaultValue: "Time unavailable")
    }
}

private struct ReminderPresentationRow: View {
    let item: ChatToolPresentationItem
    let isCompact: Bool

    var body: some View {
        let accent: Color = isCompleted ? .green : .blue
        let row = HStack(alignment: .top, spacing: isCompact ? 8 : 10) {
            Group {
                if isCompact {
                    Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 20, height: 20)
                } else {
                    Image(systemName: isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(accent.opacity(0.08)))
                }
            }

            VStack(alignment: .leading, spacing: isCompact ? 4 : 5) {
                if isCompact {
                    titleText
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        titleText
                        Spacer(minLength: 0)
                        ToolPresentationChip(
                            text: isCompleted
                                ? String(localized: "TOOLS_REMINDER_STATUS_COMPLETED", defaultValue: "Completed")
                                : String(localized: "TOOLS_REMINDER_STATUS_INCOMPLETE", defaultValue: "Incomplete"),
                            systemImage: isCompleted ? "checkmark" : "circle",
                            tint: accent
                        )
                    }
                }

                HStack(spacing: 5) {
                    if let due = item.subtitle, !due.isEmpty {
                        ToolPresentationChip(text: dueText(due), systemImage: "clock", tint: .blue)
                    }
                    if let list = item.metadata["list"], !list.isEmpty {
                        ToolPresentationChip(text: list, systemImage: "list.bullet", tint: .secondary)
                    }
                    if priority > 0 {
                        ToolPresentationChip(text: "P\(priority)", systemImage: "flag.fill", tint: .orange)
                    }
                }

                if let notes = item.detail?.nilIfBlank {
                    Text(notes)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(isCompact ? 1 : 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        if isCompact {
            row
                .padding(8)
                .background(compactRowBackground(tint: accent))
        } else {
            row
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var titleText: some View {
        Text(item.title)
            .font(isCompact ? .caption.weight(.semibold) : .caption.weight(.bold))
            .foregroundStyle(isCompleted ? .secondary : .primary)
            .lineLimit(2)
            .strikethrough(isCompleted, color: .secondary)
    }

    private var isCompleted: Bool {
        if let completed = item.metadata["completed"]?.lowercased() {
            return completed == "true"
        }
        return item.detail?.localizedCaseInsensitiveContains("completed") == true
    }

    private var priority: Int {
        Int(item.metadata["priority"] ?? "") ?? 0
    }

    private func dueText(_ value: String) -> String {
        if let date = ChatToolTemporalResolver.parseDateOnly(value) {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        return ToolPresentationDateFormatter.shortDateTimeText(value) ??
            String(value.prefix(16)).replacingOccurrences(of: "T", with: " ")
    }
}

private func compactRowBackground(tint: Color) -> some View {
    RoundedRectangle(cornerRadius: 9, style: .continuous)
        .fill(ChatTheme.systemBubbleFill.opacity(0.58))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(0.08))
        }
}

private struct CalendarDateBadge: View {
    let info: ToolPresentationDateInterval
    let isCompact: Bool

    var body: some View {
        VStack(spacing: isCompact ? 0 : 1) {
            Text(info.monthText ?? String(localized: "TOOLS_CALENDAR_EVENT", defaultValue: "Event"))
                .font(.system(size: isCompact ? 8 : 9, weight: .bold, design: .rounded))
                .foregroundStyle(.red)
                .textCase(.uppercase)
                .lineLimit(1)
                .minimumScaleFactor(isCompact ? 0.7 : 0.75)
            Text(info.dayText ?? "--")
                .font(.system(size: isCompact ? 15 : 19, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .monospacedDigit()
            if !isCompact, let weekday = info.weekdayText {
                Text(weekday)
                    .font(.system(size: 9, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(width: isCompact ? 38 : 48)
        .frame(minHeight: isCompact ? 42 : 52)
        .padding(.vertical, isCompact ? 0 : 5)
        .background(
            RoundedRectangle(cornerRadius: isCompact ? 8 : 9, style: .continuous)
                .fill(Color.red.opacity(isCompact ? 0.08 : 0.07))
                .overlay {
                    RoundedRectangle(cornerRadius: isCompact ? 8 : 9, style: .continuous)
                        .strokeBorder(Color.red.opacity(isCompact ? 0.14 : 0.12))
                }
        )
    }
}

private struct ToolPresentationChip: View {
    let text: String
    let systemImage: String
    let tint: Color

    var body: some View {
        Label {
            Text(text)
                .lineLimit(1)
                .truncationMode(.tail)
        } icon: {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .semibold))
        }
        .font(.system(size: 10, weight: .medium, design: .rounded))
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.10)))
    }
}

@MainActor
private struct ToolPresentationDateInterval {
    let start: Date?
    let end: Date?
    let fallbackStartText: String?
    let fallbackEndText: String?

    init(subtitle: String?) {
        let parts = subtitle?
            .components(separatedBy: " - ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? []
        let startText = parts.first?.nilIfBlank
        let endText = parts.dropFirst().first?.nilIfBlank
        self.start = startText.flatMap(ToolPresentationDateFormatter.date)
        self.end = endText.flatMap(ToolPresentationDateFormatter.date)
        self.fallbackStartText = startText
        self.fallbackEndText = endText
    }

    var monthText: String? {
        start.map(ToolPresentationDateFormatter.monthText)
            ?? fallbackStartText.map { String($0.prefix(7).suffix(2)) }
    }

    var dayText: String? {
        start.map(ToolPresentationDateFormatter.dayText)
            ?? fallbackStartText.map { String($0.prefix(10).suffix(2)) }
    }

    var weekdayText: String? {
        start.map(ToolPresentationDateFormatter.weekdayText)
    }

    var timeRangeText: String? {
        if let start, let end {
            if !Calendar.current.isDate(start, inSameDayAs: end) {
                return "\(ToolPresentationDateFormatter.timeText(start)) – \(end.formatted(date: .abbreviated, time: .shortened))"
            }
            return "\(ToolPresentationDateFormatter.timeText(start)) - \(ToolPresentationDateFormatter.timeText(end))"
        }
        if let fallbackStartText, let fallbackEndText {
            let startTime = ToolPresentationDateFormatter.timeComponent(fallbackStartText)
            let endTime = ToolPresentationDateFormatter.timeComponent(fallbackEndText)
            if let startTime, let endTime {
                return "\(startTime) - \(endTime)"
            }
            return fallbackStartText
        }
        return fallbackStartText
    }
}

@MainActor
private enum ToolPresentationDateFormatter {
    private static let isoFormatter = ISO8601DateFormatter()
    private static let fractionalISOFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static func date(_ value: String) -> Date? {
        isoFormatter.date(from: value) ?? fractionalISOFormatter.date(from: value)
    }

    static func monthText(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated))
    }

    static func dayText(_ date: Date) -> String {
        date.formatted(.dateTime.day())
    }

    static func weekdayText(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated))
    }

    static func timeText(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    static func shortDateTimeText(_ value: String) -> String? {
        date(value)?.formatted(date: .abbreviated, time: .shortened)
    }

    static func timeComponent(_ value: String) -> String? {
        value.firstMatch(of: /\d{2}:\d{2}/).map { String($0.output) }
    }
}

private struct ScheduleCard: View {
    let original: ChatToolPresentationItem
    let event: Bool
    let compact: Bool
    @State private var edited: ChatToolPresentationItem?
    @State private var removed = false
    @State private var editing = false

    var body: some View {
        let item = edited ?? original
        HStack(spacing: 4) {
            if removed {
                Label(event ? LocalizedStringKey("TOOLS_CALENDAR_EVENT_DELETED") : LocalizedStringKey("TOOLS_REMINDERS_DELETED"),
                      systemImage: "trash").font(.caption).foregroundStyle(.secondary)
            } else {
                if event {
                    CalendarPresentationRow(item: item, isCompact: compact)
                } else {
                    ReminderPresentationRow(item: item, isCompact: compact)
                }
                if item.metadata["writable"] == "true" {
                    Button { editing = true } label: {
                        Image(systemName: "square.and.pencil").frame(minWidth: 30, minHeight: 40)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text(event ? LocalizedStringKey("TOOLS_EDIT_EVENT") : LocalizedStringKey("TOOLS_EDIT_REMINDER")))
                }
            }
        }
        .sheet(isPresented: $editing) {
            ScheduleEditor(item: item, event: event) { saved in
                edited = saved
                removed = saved == nil
                editing = false
            }
        }
    }
}

private struct ScheduleEditor: View {
    let item: ChatToolPresentationItem
    let event: Bool
    let onSave: (ChatToolPresentationItem?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var record: [String: JSONValue]?
    @State private var title = ""
    @State private var notes = ""
    @State private var completed = false
    @State private var start = Date()
    @State private var end = Date()
    @State private var future = false
    @State private var deleting = false
    @State private var saving = false
    @State private var failure: String?

    private var row: ChatToolArgumentReader { .init(fields: record ?? [:]) }
    private var dateOnly: Bool { row.value(event ? "is_all_day" : "date_only") == .bool(true) }
    private var hasDate: Bool { event || row.string("due") != nil }

    var body: some View {
        NavigationStack {
            Form {
                if record != nil {
                    Section {
                        TextField("COMMON_TITLE", text: $title)
                        TextField("COMMON_DESCRIPTION", text: $notes, axis: .vertical)
                        if !event { Toggle("TOOLS_REMINDER_STATUS_COMPLETED", isOn: $completed) }
                        if hasDate {
                            DatePicker(selection: $start, displayedComponents: dateOnly ? .date : [.date, .hourAndMinute]) {
                                Text(event ? LocalizedStringKey("TOOLS_START") : LocalizedStringKey("TOOLS_DUE_DATE"))
                            }
                            if event {
                                DatePicker("TOOLS_END", selection: $end, displayedComponents: dateOnly ? .date : [.date, .hourAndMinute])
                            }
                        }
                        if row.value("recurring") == .bool(true) {
                            if event { Toggle("TOOLS_FUTURE_EVENTS", isOn: $future) }
                            else { Label("TOOLS_REPEATING", systemImage: "repeat") }
                        }
                    } header: {
                        Text(row.string(event ? "calendar" : "list") ?? "")
                    }
                    Button("COMMON_ACTION_DELETE", role: .destructive) { deleting = true }
                        .confirmationDialog(Text(row.string("title") ?? ""), isPresented: $deleting, titleVisibility: .visible) {
                            Button("COMMON_ACTION_DELETE", role: .destructive) { submit(delete: true) }
                            Button("COMMON_ACTION_CANCEL", role: .cancel) {}
                        } message: {
                            if event && row.value("recurring") == .bool(true) {
                                Text(future ? LocalizedStringKey("TOOLS_FUTURE_EVENTS") : LocalizedStringKey("TOOLS_THIS_EVENT"))
                            } else { Text("COMMON_IRREVERSIBLE_WARNING") }
                        }
                } else if failure == nil { ProgressView() }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .disabled(saving)
            .navigationTitle(event ? LocalizedStringKey("TOOLS_EDIT_EVENT") : LocalizedStringKey("TOOLS_EDIT_REMINDER"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("COMMON_ACTION_CANCEL") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("COMMON_ACTION_SAVE") { submit(delete: false) }
                        .disabled(saving || record == nil || title.nilIfBlank == nil || changes.isEmpty || (event && end <= start))
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 420)
        #endif
        .interactiveDismissDisabled(saving)
        .task {
            do {
                let settings = SettingsManager.shared.toolUseSettings
                guard settings.isEnabled, settings.isGroupEnabled(event ? "calendar" : "reminders") else { throw ChatToolError.disabled }
                let live = event ? try await EventKitCalendarTool().editorRecord(item) : try await EventKitRemindersTool().editorRecord(item)
                let reader = ChatToolArgumentReader(fields: live)
                title = reader.string("title") ?? ""
                notes = reader.string("notes") ?? ""
                completed = reader.value("is_completed") == .bool(true)
                if let date = try reader.temporalDate(event ? "start" : "due") { start = date }
                if let date = try reader.temporalDate("end") { end = date }
                record = live
            } catch { failure = error.localizedDescription }
        }
    }

    private var changes: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        if title != (row.string("title") ?? "") { fields["title"] = .string(title) }
        if notes != (row.string("notes") ?? "") { fields["notes"] = .string(notes) }
        if !event && row.value("is_completed") != .bool(completed) { fields["is_completed"] = .bool(completed) }
        if hasDate {
            func text(_ date: Date) -> String {
                dateOnly ? ChatToolTimeFormatter.localDateString(from: date, calendar: Calendar(identifier: .gregorian))
                         : ChatToolTimeFormatter.localISO8601String(from: date)
            }
            let key = event ? "start" : "due"
            let original = row.string(key)
            if original.map({ dateOnly ? String($0.prefix(10)) : $0 }) != text(start) {
                fields[key] = .string(text(start))
            }
            if event, fields["start"] != nil || row.string("end").map({ dateOnly ? String($0.prefix(10)) : $0 }) != text(end) {
                fields["end"] = .string(text(end))
            }
        }
        return fields
    }

    private func submit(delete: Bool) {
        guard let record, !saving else { return }
        saving = true
        let id: ChatToolID = event ? (delete ? .calendarDeleteEvent : .calendarUpdateEvent)
                                   : (delete ? .remindersDeleteReminder : .remindersUpdateReminder)
        var fields = delete ? [:] : changes
        fields[event ? "event_id" : "reminder_id"] = .string(item.id)
        if event && future { fields[delete ? "delete_future_events" : "future_events"] = .bool(true) }
        Task {
            let session = ChatToolSession()
            await session.capture(record)
            let call = ChatToolCallEnvelope(callID: UUID().uuidString, name: id.rawValue,
                                            argumentsJSON: JSONValue.object(fields).compactJSONString, provider: nil)
            // The user just confirmed this exact edit or deletion in the sheet.
            let result = await ChatToolExecutor().execute(call, context: .init(
                registry: .builtIn, currentSettings: { await MainActor.run { SettingsManager.shared.toolUseSettings } },
                authorize: { $0.toolName == id.rawValue }, session: session
            ))
            saving = false
            if result.status == .success { onSave(result.presentation?.items.first) }
            else { failure = result.summary }
        }
    }
}
