import XCTest
@testable import Mallow

final class ChatToolExecutorTests: XCTestCase {
    func testSchemaMismatchIsRejectedBeforeAdapterExecution() async {
        let calendar = FakeCalendarTool()
        let registry = makeRegistry(calendarTool: calendar)
        let result = await ChatToolExecutor(registry: registry).execute(
            ChatToolCallEnvelope(
                callID: "calendar-create",
                name: ChatToolID.calendarCreateEvent.rawValue,
                argumentsJSON: #"{"title":"Class","start":"tomorrow","end":"tomorrow 1 hour from now","calendar_name":42}"#,
                provider: .openAI
            ),
            context: ChatToolExecutionContext(
                registry: registry, currentSettings: { Self.enabledSettings() }, authorize: { _ in false }
            )
        )

        XCTAssertEqual(result.status, .invalidArguments)
        XCTAssertEqual(calendar.callCount, 0)
        XCTAssertTrue(result.summary.contains("arguments.calendar_name"))
    }

    func testDisabledToolUseDoesNotInvokeAdapter() async {
        let calendar = FakeCalendarTool()
        let registry = makeRegistry(calendarTool: calendar)
        let result = await ChatToolExecutor(registry: registry).execute(
            ChatToolCallEnvelope(
                callID: "calendar",
                name: ChatToolID.calendarListEvents.rawValue,
                argumentsJSON: "{}",
                provider: .openAI
            ),
            context: ChatToolExecutionContext(
                registry: registry, currentSettings: { .defaults }, authorize: { _ in false }
            )
        )

        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(calendar.callCount, 0)
    }

    func testEnabledToolReturnsAdapterPayload() async {
        let registry = makeRegistry()
        let result = await ChatToolExecutor(registry: registry).execute(
            ChatToolCallEnvelope(
                callID: "device",
                name: ChatToolID.deviceContext.rawValue,
                argumentsJSON: "{}",
                provider: .openAI
            ),
            context: ChatToolExecutionContext(
                registry: registry, currentSettings: { Self.enabledSettings() }, authorize: { _ in false }
            )
        )

        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.payload["ok"], .bool(true))
        XCTAssertEqual(result.summary, "device ok")
    }

    func testWriteToolStillRequiresApprovalByPolicyInReadOnlyMode() throws {
        var settings = Self.enabledSettings()
        settings.authorizationMode = .readOnly

        for toolID in [ChatToolID.calendarCreateEvent, .calendarDeleteEvent, .remindersDeleteReminder] {
            let definition = try XCTUnwrap(ChatToolRegistry.builtIn.registration(id: toolID)).definition
            XCTAssertEqual(
                ChatToolAuthorizationPolicy.decision(for: definition, settings: settings),
                .ask
            )
        }
    }

    func testCalendarDeleteToolUsesExactEventIdentifier() async {
        let registry = makeRegistry()
        let session = ChatToolSession()
        await session.capture(["event_id": .string("example-event-id"), "title": .string("Class")])
        let result = await ChatToolExecutor(registry: registry).execute(
            ChatToolCallEnvelope(
                callID: "calendar-delete",
                name: ChatToolID.calendarDeleteEvent.rawValue,
                argumentsJSON: #"{"event_id":"example-event-id"}"#,
                provider: .openAI
            ),
            context: ChatToolExecutionContext(
                registry: registry, currentSettings: { Self.enabledSettings() }, authorize: { $0.argumentsSummary.contains("Class") }, session: session
            )
        )

        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.payload["event_id"], .string("example-event-id"))
    }

    func testReminderDeleteToolUsesExactReminderIdentifier() async {
        let registry = makeRegistry()
        let session = ChatToolSession()
        await session.capture(["reminder_id": .string("example-reminder-id"), "title": .string("Class")])
        let result = await ChatToolExecutor(registry: registry).execute(
            ChatToolCallEnvelope(
                callID: "reminder-delete",
                name: ChatToolID.remindersDeleteReminder.rawValue,
                argumentsJSON: #"{"reminder_id":"example-reminder-id"}"#,
                provider: .openAI
            ),
            context: ChatToolExecutionContext(
                registry: registry, currentSettings: { Self.enabledSettings() }, authorize: { $0.argumentsSummary.contains("Class") }, session: session
            )
        )

        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.payload["reminder_id"], .string("example-reminder-id"))
    }

    func testAutomaticDeleteStillRequiresCurrentTurnRecord() async {
        let calendar = FakeCalendarTool()
        let registry = makeRegistry(calendarTool: calendar)
        let executor = ChatToolExecutor(registry: registry)
        let session = ChatToolSession()
        let context = ChatToolExecutionContext(registry: registry, currentSettings: {
            var settings = Self.enabledSettings()
            settings.allowHighRiskToolAutoExecution = true
            return settings
        }, authorize: { _ in false }, session: session)
        let call = ChatToolCallEnvelope(callID: "delete", name: ChatToolID.calendarDeleteEvent.rawValue,
                                        argumentsJSON: #"{"event_id":"sample"}"#, provider: .openAI)
        let missing = await executor.execute(call, context: context)
        XCTAssertEqual(missing.status, .invalidArguments)
        await session.capture(["events": .array([.object(["event_id": .string("sample"), "title": .string("Class")])])])
        let deleted = await executor.execute(call, context: context)
        XCTAssertEqual(deleted.status, .success)
        XCTAssertEqual(calendar.callCount, 1)
    }

    func testDeleteRespectsDenialWhenHighRiskAutomationIsOff() async {
        let calendar = FakeCalendarTool()
        let registry = makeRegistry(calendarTool: calendar)
        let context = ChatToolExecutionContext(registry: registry, currentSettings: { Self.enabledSettings() }, authorize: { _ in false })
        await context.session.capture(["event_id": .string("sample"), "title": .string("Class")])
        let call = ChatToolCallEnvelope(callID: "delete", name: ChatToolID.calendarDeleteEvent.rawValue,
                                        argumentsJSON: #"{"event_id":"sample"}"#, provider: .openAI)
        let result = await ChatToolExecutor(registry: registry).execute(call, context: context)
        XCTAssertEqual(result.status, .denied)
        XCTAssertEqual(calendar.callCount, 0)
    }

    func testRepeatedCreateWithDifferentCallIDsIsBlockedWithinUserTurn() async {
        let calendar = FakeCalendarTool()
        let registry = makeRegistry(calendarTool: calendar)
        let executor = ChatToolExecutor(registry: registry)
        let context = ChatToolExecutionContext(registry: registry, currentSettings: { Self.enabledSettings() }, authorize: { _ in true })
        let first = ChatToolCallEnvelope(callID: "first", name: ChatToolID.calendarCreateEvent.rawValue,
            argumentsJSON: #"{"title":"Class","start":"tomorrow 09:00","end":"tomorrow 10:00"}"#, provider: .openAI)
        let second = ChatToolCallEnvelope(callID: "next", name: first.name,
            argumentsJSON: #"{"start":"tomorrow 09:00","title":"Class","end":"tomorrow 10:00"}"#, provider: .openAI)
        let created = await executor.execute(first, context: context)
        let duplicate = await executor.execute(second, context: context)
        XCTAssertEqual(created.status, .success)
        XCTAssertEqual(duplicate.status, .denied)
        XCTAssertEqual(calendar.callCount, 1)
    }

    func testRelativeLocalTimePreservesDateOnlyDistinction() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let now = Date(timeIntervalSince1970: 0)
        let day = try XCTUnwrap(ChatToolTemporalResolver.timePoint(from: "tomorrow", calendar: calendar, now: now))
        let timed = try XCTUnwrap(ChatToolTemporalResolver.timePoint(from: "tomorrow 09:30", calendar: calendar, now: now))
        XCTAssertTrue(day.isDateOnly)
        XCTAssertFalse(timed.isDateOnly)
        XCTAssertEqual(timed.date.timeIntervalSince(day.date), 34200)
        XCTAssertThrowsError(try ChatToolTemporalResolver.timePoint(from: "tomorrow 25:30", calendar: calendar, now: now))
    }

    func testTemporalRangeAcceptsEnglishRelativeTimesToTheSecond() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2001-01-07T12:34:56Z"))

        let range = try XCTUnwrap(ChatToolTemporalResolver.range(
            start: "1 hour ago",
            end: "now",
            defaultRange: nil,
            calendar: calendar,
            now: now
        ))
        let future = try XCTUnwrap(ChatToolTemporalResolver.timePoint(
            from: "1 hour from now",
            calendar: calendar,
            now: now
        ))

        XCTAssertEqual(range.start.timeIntervalSince1970, now.addingTimeInterval(-3600).timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(range.end.timeIntervalSince1970, now.timeIntervalSince1970, accuracy: 0.001)
        XCTAssertEqual(future.date.timeIntervalSince1970, now.addingTimeInterval(3600).timeIntervalSince1970, accuracy: 0.001)
    }

    func testTemporalRangeRejectsEndWithoutStart() {
        XCTAssertThrowsError(try ChatToolTemporalResolver.range(
            start: nil,
            end: "today",
            defaultRange: nil
        ))
    }

    func testArgumentReaderRejectsWrongTypesAndOutOfRangeValues() throws {
        let reader = try ChatToolArgumentReader(argumentsJSON: #"{"limit":"20","duration":4,"keywords":"math,science","enabled":1}"#)
        let hugeIntegerReader = try ChatToolArgumentReader(argumentsJSON: #"{"limit":1e100}"#)

        XCTAssertThrowsError(try reader.int("limit", default: 10, range: 1...50))
        XCTAssertThrowsError(try hugeIntegerReader.int("limit", default: 10, range: 1...50))
        XCTAssertThrowsError(try reader.double("duration", default: 1, range: 0.2...3))
        XCTAssertThrowsError(try reader.stringArray("keywords"))
        XCTAssertThrowsError(try reader.bool("enabled"))
    }

    private func makeRegistry(calendarTool: FakeCalendarTool = FakeCalendarTool()) -> ChatToolRegistry {
        ChatToolRegistry.builtIn(services: ChatToolServices(
            calendarTool: calendarTool,
            remindersTool: FakeRemindersTool(),
            locationTool: FakeLocationTool(),
            motionTool: FakeMotionTool(),
            deviceTool: FakeDeviceTool()
        ))
    }

    private static func enabledSettings() -> ToolUseSettings {
        ToolUseSettings(
            isEnabled: true,
            enabledGroups: ["calendar", "reminders", "location", "motion", "deviceContext"],
            authorizationMode: .readWrite
        )
    }
}

private final class FakeCalendarTool: CalendarToolServing, @unchecked Sendable {
    private let lock = NSLock()
    private var storedCallCount = 0

    var callCount: Int {
        lock.withLock { storedCallCount }
    }

    func saveContainer(_ args: ChatToolArgumentReader, rename: Bool) async throws -> ChatToolExecutionPayload { throw ChatToolError.disabled }
    func containers() async throws -> ChatToolExecutionPayload { throw ChatToolError.disabled }
    func updateEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload { throw ChatToolError.disabled }

    func listEvents(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        lock.withLock {
            storedCallCount += 1
        }
        return ChatToolExecutionPayload(payload: ["ok": .bool(true)], summary: "calendar ok")
    }

    func createEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        lock.withLock {
            storedCallCount += 1
        }
        return ChatToolExecutionPayload(payload: ["ok": .bool(true)], summary: "calendar created")
    }

    func deleteEvent(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        lock.withLock {
            storedCallCount += 1
        }
        return ChatToolExecutionPayload(
            payload: ["event_id": .string(arguments.string("event_id") ?? "")],
            summary: "calendar deleted"
        )
    }

    func showEvents(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        lock.withLock {
            storedCallCount += 1
        }
        return ChatToolExecutionPayload(
            payload: ["ok": .bool(true)],
            summary: "calendar shown",
            presentation: ChatToolPresentation(title: "Events", items: [], kind: .calendar)
        )
    }
}

private struct FakeRemindersTool: RemindersToolServing {
    func saveContainer(_ args: ChatToolArgumentReader, rename: Bool) async throws -> ChatToolExecutionPayload { throw ChatToolError.disabled }
    func containers() async throws -> ChatToolExecutionPayload { throw ChatToolError.disabled }
    func updateReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload { throw ChatToolError.disabled }

    func listReminders(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        ChatToolExecutionPayload(payload: ["ok": .bool(true)], summary: "reminders ok")
    }

    func createReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        ChatToolExecutionPayload(payload: ["ok": .bool(true)], summary: "reminder created")
    }

    func deleteReminder(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        ChatToolExecutionPayload(
            payload: ["reminder_id": .string(arguments.string("reminder_id") ?? "")],
            summary: "reminder deleted"
        )
    }

    func showReminders(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        ChatToolExecutionPayload(
            payload: ["ok": .bool(true)],
            summary: "reminders shown",
            presentation: ChatToolPresentation(title: "Reminders", items: [], kind: .reminders)
        )
    }
}

private struct FakeLocationTool: LocationToolServing {
    func currentLocation(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        ChatToolExecutionPayload(payload: ["ok": .bool(true)], summary: "location ok")
    }
}

private struct FakeMotionTool: MotionToolServing {
    func deviceMotion(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        ChatToolExecutionPayload(payload: ["ok": .bool(true)], summary: "motion ok")
    }
}

private struct FakeDeviceTool: DeviceContextToolServing {
    func deviceContext(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        ChatToolExecutionPayload(payload: ["ok": .bool(true)], summary: "device ok")
    }
}
