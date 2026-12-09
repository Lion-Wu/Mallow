import SwiftUI

struct SidebarDaySection: Identifiable, Hashable {
    let startDate: Date

    var id: Date { startDate }

    var title: Text {
        let calendar = Calendar.autoupdatingCurrent
        if calendar.isDateInToday(startDate) {
            return Text(LocalizedStringResource("DATE_TODAY", defaultValue: "Today"))
        }
        if calendar.isDateInYesterday(startDate) {
            return Text(LocalizedStringResource("DATE_YESTERDAY", defaultValue: "Yesterday"))
        }
        return Text(startDate, format: Date.FormatStyle(date: .omitted, time: .omitted, calendar: calendar).year().month().day())
    }
}

struct SidebarCalendarConfiguration: Equatable {
    let calendarIdentifier: Calendar.Identifier
    let timeZoneIdentifier: String

    init(calendar: Calendar) {
        calendarIdentifier = calendar.identifier
        timeZoneIdentifier = calendar.timeZone.identifier
    }
}

struct SidebarSessionGroup: Identifiable {
    let section: SidebarDaySection
    let sessions: [ChatSession]

    var id: SidebarDaySection { section }
}

enum SidebarSessionGrouping {
    static func groupedSessions(
        _ sessions: [ChatSession],
        calendar: Calendar = .autoupdatingCurrent
    ) -> [SidebarSessionGroup] {
        Dictionary(grouping: sessions) { calendar.startOfDay(for: $0.lastActivityAt) }
            .sorted { $0.key > $1.key }
            .map { SidebarSessionGroup(section: SidebarDaySection(startDate: $0.key), sessions: $0.value) }
    }

    static func hasSameLayout(
        _ current: [SidebarSessionGroup],
        as proposed: [SidebarSessionGroup]
    ) -> Bool {
        guard current.count == proposed.count else { return false }
        return zip(current, proposed).allSatisfy { currentGroup, proposedGroup in
            currentGroup.section == proposedGroup.section &&
            currentGroup.sessions.count == proposedGroup.sessions.count &&
            zip(currentGroup.sessions, proposedGroup.sessions).allSatisfy { $0.id == $1.id && $0 === $1 }
        }
    }
}
