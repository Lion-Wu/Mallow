//
//  SystemUtilityTools.swift
//  Mallow
//
//  Created by Codex on 2026.06.24.
//

import Foundation
import Vision
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

protocol ClipboardToolServing: Sendable {
    func getText(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func setText(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
}

protocol SystemActionToolServing: Sendable {
    func openURL(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
    func currentTime(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
}

struct SystemClipboardTool: ClipboardToolServing {
    private static var writeFailed: ChatToolError {
        .failed(String(localized: "TOOLS_CALL_FAILED", defaultValue: "Tool call failed."))
    }

    func getText(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let mode = arguments.string("mode") ?? "text"
        let offset = try arguments.int("offset", default: 0, range: 0...10_000_000)
        let (version, types, string, image) = await MainActor.run { () -> (Int, [String], String?, Data?) in
            #if canImport(UIKit)
            let board = UIPasteboard.general
            return (board.changeCount, board.types, mode == "text" ? board.string ?? board.url?.absoluteString : nil,
                    mode == "image_text" ? board.image?.pngData() : nil)
            #else
            let board = NSPasteboard.general
            return (board.changeCount, board.types?.map(\.rawValue) ?? [],
                    mode == "text" ? board.string(forType: .string) ?? board.string(forType: .URL) : nil,
                    mode == "image_text" ? board.data(forType: .png) ?? board.data(forType: .tiff) : nil)
            #endif
        }
        guard offset == 0 || arguments.number("version") == Double(version) else { throw ChatToolError.staleItem }
        if let supplied = arguments.number("version"), supplied != Double(version) { throw ChatToolError.staleItem }
        var data: [String: JSONValue] = ["version": .number(Double(version)), "formats": .array(types.map(JSONValue.string))]
        if mode != "formats" {
            let text: String
            if mode == "image_text" {
                guard let image else { throw ChatToolError.invalidArguments(String(localized: "COMMON_UNAVAILABLE", defaultValue: "Not Available")) }
                let request = VNRecognizeTextRequest()
                request.automaticallyDetectsLanguage = true
                try VNImageRequestHandler(data: image).perform([request])
                try Task.checkCancellation()
                text = request.results?.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n") ?? ""
            } else { text = string ?? "" }
            let limited = String(text.dropFirst(offset).prefix(10_000))
            let next = offset + limited.count
            data["text"] = .string(limited)
            data["truncated"] = .bool(next < text.count)
            data["next_offset"] = next < text.count ? .number(Double(next)) : .null
        }
        return ChatToolExecutionPayload(payload: data, summary: data["text"] == .string("")
            ? NSLocalizedString("TOOLS_CLIPBOARD_NO_TEXT", value: "Clipboard did not contain text.", comment: "Tool summary")
            : NSLocalizedString("TOOLS_CLIPBOARD_READ", value: "Clipboard text was read.", comment: "Tool summary"))
    }

    func setText(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let text = try arguments.requiredRawString("text")
        guard text.count <= 10_000 else {
            throw ChatToolError.invalidArguments(NSLocalizedString("TOOLS_CLIPBOARD_TEXT_TOO_LONG", value: "text must contain at most 10000 characters.", comment: "Tool-use error"))
        }
        try Task.checkCancellation()
        let format = arguments.string("format") ?? "text"
        try await MainActor.run {
            var representations = [UTType.utf8PlainText.identifier: Data(text.utf8)]
            if format == "url" {
                guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else {
                    throw ChatToolError.invalidArguments(String(localized: "TOOLS_URL_SCHEME_NOT_ALLOWED", defaultValue: "URL scheme is not allowed."))
                }
                representations[UTType.url.identifier] = url.dataRepresentation
            } else if format == "markdown" {
                let rich = NSAttributedString(try AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                representations[UTType.rtf.identifier] = try rich.data(from: NSRange(location: 0, length: rich.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            }
            try Task.checkCancellation()
            #if canImport(UIKit)
            UIPasteboard.general.setItems([representations])
            #else
            let item = NSPasteboardItem()
            for (type, data) in representations {
                guard item.setData(data, forType: NSPasteboard.PasteboardType(type)) else { throw Self.writeFailed }
            }
            let board = NSPasteboard.general
            board.clearContents()
            guard board.writeObjects([item]) else { throw Self.writeFailed }
            #endif
        }
        return ChatToolExecutionPayload(
            payload: ["character_count": .number(Double(text.count))],
            summary: NSLocalizedString("TOOLS_CLIPBOARD_UPDATED", value: "Clipboard text was updated.", comment: "Tool summary")
        )
    }
}

struct DefaultSystemActionTool: SystemActionToolServing {
    static func mailURL(_ args: ChatToolArgumentReader) throws -> URL {
        let address = try args.requiredString("recipient")
        let subject = args.string("subject") ?? ""
        let invalid = ChatToolError.invalidArguments(String(localized: "TOOLS_URL_SCHEME_NOT_ALLOWED", defaultValue: "URL scheme is not allowed."))
        guard address.wholeMatch(of: /[A-Za-z0-9._+\-]+@[A-Za-z0-9.\-]+/) != nil,
              subject.rangeOfCharacter(from: .newlines) == nil else { throw invalid }
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = address
        parts.queryItems = [URLQueryItem(name: "subject", value: subject), URLQueryItem(name: "body", value: args.string("body") ?? "")]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw invalid }
        return url
    }

    func openURL(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let rawURL = try arguments.requiredString("url")
        guard let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto", "maps"].contains(scheme) else {
            throw ChatToolError.invalidArguments(NSLocalizedString("TOOLS_URL_SCHEME_NOT_ALLOWED", value: "URL scheme is not allowed.", comment: "Tool-use error"))
        }
        try Task.checkCancellation()

        #if canImport(UIKit)
        let opened = try await Self.openUIKitURL(url)
        #elseif canImport(AppKit)
        let opened = try await MainActor.run {
            try Task.checkCancellation()
            return NSWorkspace.shared.open(url)
        }
        #else
        throw ChatToolError.unsupported(NSLocalizedString("TOOLS_URL_UNSUPPORTED", value: "Opening URLs is not available on this platform.", comment: "Tool-use error"))
        #endif

        guard opened else {
            throw ChatToolError.failed(NSLocalizedString("TOOLS_URL_OPEN_FAILED", value: "The system could not open the URL.", comment: "Tool-use error"))
        }
        return ChatToolExecutionPayload(
            payload: ["url": .string(url.absoluteString)],
            summary: NSLocalizedString("TOOLS_URL_OPENED", value: "URL was opened.", comment: "Tool summary")
        )
    }

    #if canImport(UIKit)
    @MainActor
    private static func openUIKitURL(_ url: URL) async throws -> Bool {
        try Task.checkCancellation()
        return await UIApplication.shared.open(url, options: [:])
    }
    #endif

    func currentTime(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let invalid = ChatToolError.invalidArguments(String(localized: "TOOLS_INVALID_TIME", defaultValue: "Check the time and time zone."))
        let timeZone: TimeZone
        if arguments.contains("timezone") {
            guard let zone = TimeZone(identifier: try arguments.requiredString("timezone")) else { throw invalid }
            timeZone = zone
        } else { timeZone = .autoupdatingCurrent }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var now = Date()
        if arguments.contains("instant") {
            let raw = try arguments.requiredString("instant")
            guard raw.firstMatch(of: /(?:Z|[+-]\d\d:\d\d)$/) != nil,
                  let instant = ChatToolTemporalResolver.parseDateTime(raw, calendar: calendar) else { throw invalid }
            now = instant
        }
        let days = try arguments.int("days", default: 0, range: -10_000...10_000)
        if try arguments.bool("weekdays_only") {
            var remaining = abs(days)
            while remaining > 0 {
                try Task.checkCancellation()
                guard let next = calendar.date(byAdding: .day, value: days.signum(), to: now) else { throw invalid }
                now = next
                if (2...6).contains(calendar.component(.weekday, from: now)) { remaining -= 1 }
            }
        } else if days != 0 {
            guard let next = calendar.date(byAdding: .day, value: days, to: now) else { throw invalid }
            now = next
        }
        var payload: [String: JSONValue] = [
            "iso_time": .string(ChatToolTimeFormatter.localISO8601String(from: now, timeZone: timeZone)),
            "local_iso_time": .string(ChatToolTimeFormatter.localISO8601String(from: now, timeZone: timeZone)),
            "utc_iso_time": .string(ChatToolTimeFormatter.utcISO8601String(from: now)),
            "local_date": .string(ChatToolTimeFormatter.localDateString(from: now, calendar: calendar)),
            "local_time": .string(ChatToolTimeFormatter.localClockString(from: now, calendar: calendar)),
            "locale": .string(Locale.autoupdatingCurrent.identifier),
            "iso_weekday": .number(Double((calendar.component(.weekday, from: now) + 5) % 7 + 1)),
            "year": .number(Double(calendar.component(.year, from: now))),
            "month": .number(Double(calendar.component(.month, from: now))),
            "day": .number(Double(calendar.component(.day, from: now))),
            "hour": .number(Double(calendar.component(.hour, from: now))),
            "minute": .number(Double(calendar.component(.minute, from: now))),
            "second": .number(Double(calendar.component(.second, from: now)))
        ]
        payload.merge(ChatToolTimeFormatter.timeZonePayloadFields(for: now, timeZone: timeZone)) { current, _ in current }
        return ChatToolExecutionPayload(
            payload: payload,
            summary: NSLocalizedString("TOOLS_TIME_READ", value: "Current time was read.", comment: "Tool summary")
        )
    }
}
