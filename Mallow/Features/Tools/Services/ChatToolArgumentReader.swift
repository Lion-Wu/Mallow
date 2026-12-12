//
//  ChatToolArgumentReader.swift
//  Mallow
//
//  Created by Codex on 2026.06.22.
//

import Foundation

struct ChatToolArgumentReader: Sendable {
    private let fields: [String: JSONValue]
    // Supplied only by the executor. Never decoded from model arguments.
    var verifiedItem: [String: JSONValue]?
    func contains(_ key: String) -> Bool { fields[key] != nil }
    func value(_ key: String) -> JSONValue? { fields[key] }
    var keys: Set<String> { Set(fields.keys) }

    var argumentsValue: JSONValue { .object(fields) }

    init(fields: [String: JSONValue] = [:]) {
        self.fields = fields
    }

    init(argumentsJSON: String) throws {
        let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            fields = [:]
            return
        }
        guard let data = trimmed.data(using: .utf8),
              let dictionary = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ChatToolError.invalidArguments(NSLocalizedString("TOOLS_ARGUMENTS_INVALID_JSON", value: "Tool arguments were not valid JSON.", comment: "Tool-use error"))
        }
        fields = dictionary.mapValues(JSONValue.normalized)
    }

    static func lossy(argumentsJSON: String) -> ChatToolArgumentReader {
        (try? ChatToolArgumentReader(argumentsJSON: argumentsJSON)) ?? ChatToolArgumentReader()
    }

    func string(_ key: String) -> String? {
        guard case let .string(value)? = fields[key] else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func requiredString(_ key: String) throws -> String {
        guard let value = string(key) else { throw missingRequired(key) }
        return value
    }

    func requiredRawString(_ key: String) throws -> String {
        guard case let .string(value)? = fields[key], !value.isEmpty else { throw missingRequired(key) }
        return value
    }

    func bool(_ key: String, default defaultValue: Bool = false) throws -> Bool {
        guard let raw = fields[key] else { return defaultValue }
        guard case let .bool(value) = raw else { throw invalidValue(key, requirement: "a boolean") }
        return value
    }

    func number(_ key: String) -> Double? {
        guard case let .number(value)? = fields[key], value.isFinite else { return nil }
        return value
    }

    func jsonObject(_ key: String) throws -> [String: Any]? {
        guard let raw = fields[key] else { return nil }
        guard case let .object(value) = raw else { throw invalidValue(key, requirement: "a JSON object") }
        return value.mapValues(\.jsonObject)
    }

    func stringArray(_ key: String) throws -> [String] {
        guard let raw = fields[key] else { return [] }
        guard case let .array(items) = raw else { throw invalidValue(key, requirement: "an array of strings") }
        return try items.compactMap { item in
            guard case let .string(text) = item else {
                throw invalidValue(key, requirement: "an array of strings")
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    func int(_ key: String, default defaultValue: Int, range: ClosedRange<Int>) throws -> Int {
        guard let raw = fields[key] else { return defaultValue }
        guard case let .number(value) = raw, value.isFinite, value.rounded(.towardZero) == value else {
            throw invalidValue(key, requirement: "an integer")
        }
        guard value >= Double(range.lowerBound), value <= Double(range.upperBound) else {
            throw invalidValue(key, requirement: "an integer from \(range.lowerBound) to \(range.upperBound)")
        }
        return Int(value)
    }

    func double(_ key: String, default defaultValue: Double, range: ClosedRange<Double>) throws -> Double {
        guard let raw = fields[key] else { return defaultValue }
        guard case let .number(value) = raw else { throw invalidValue(key, requirement: "a number") }
        guard value.isFinite, range.contains(value) else {
            throw invalidValue(key, requirement: "a number from \(range.lowerBound) to \(range.upperBound)")
        }
        return value
    }

    func temporalDate(_ key: String, calendar: Calendar = .autoupdatingCurrent) throws -> Date? {
        try ChatToolTemporalResolver.date(from: string(key), calendar: calendar)
    }

    func temporalTimePoint(
        _ key: String,
        calendar: Calendar = .autoupdatingCurrent
    ) throws -> ChatToolResolvedTimePoint? {
        try ChatToolTemporalResolver.timePoint(from: string(key), calendar: calendar)
    }

    func requiredTemporalDate(_ key: String, calendar: Calendar = .autoupdatingCurrent) throws -> Date {
        guard let date = try temporalDate(key, calendar: calendar) else { throw missingRequired(key) }
        return date
    }

    func temporalRange(
        startKey: String = "start",
        endKey: String = "end",
        defaultRange: ChatToolTemporalResolver.DefaultRange?,
        calendar: Calendar = .autoupdatingCurrent
    ) throws -> ChatToolTimeRange? {
        try ChatToolTemporalResolver.range(
            start: string(startKey),
            end: string(endKey),
            defaultRange: defaultRange,
            calendar: calendar
        )
    }

    private func missingRequired(_ key: String) -> ChatToolError {
        .invalidArguments(String(format: NSLocalizedString("VALIDATION_REQUIRED_FIELD", value: "%@ is required.", comment: "Tool-use error"), key))
    }

    private func invalidValue(_ key: String, requirement: String) -> ChatToolError {
        .invalidArguments("\(key) must be \(requirement).")
    }
}
