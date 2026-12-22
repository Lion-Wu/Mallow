//
//  TailLinesText.swift
//  Mallow
//
//  Created by Lion Wu on 2025/9/21.
//

import SwiftUI
import CoreText

#if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
import UIKit
// Keep the typealias internal to avoid access-level mismatches with helpers below.
typealias PlatformNativeFont = UIFont
#elseif os(macOS)
import AppKit
// Match the access level used on other platforms.
typealias PlatformNativeFont = NSFont
#endif

struct PlatformFontSpec: Equatable {
    let size: CGFloat
    let isMonospaced: Bool

    var native: PlatformNativeFont {
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        return isMonospaced ? .monospacedSystemFont(ofSize: size, weight: .regular)
                            : .systemFont(ofSize: size)
        #else
        return isMonospaced ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
                            : NSFont.systemFont(ofSize: size)
        #endif
    }

    var ctFont: CTFont { CTFontCreateWithName(native.fontName as CFString, size, nil) }
}

struct TailVisualTextWindow: Equatable {
    let text: String
    let sourceStartOffset: Int

    static let empty = TailVisualTextWindow(text: "", sourceStartOffset: 0)

    var sourceEndOffset: Int {
        sourceStartOffset + text.count
    }

    func rebasedPlacements(
        _ placements: [ChatToolActivityPlacement]
    ) -> [ChatToolActivityPlacement] {
        placements.compactMap { placement in
            guard placement.offset >= sourceStartOffset,
                  placement.offset <= sourceEndOffset else {
                return nil
            }
            return ChatToolActivityPlacement(
                activity: placement.activity,
                scope: placement.scope,
                offset: placement.offset - sourceStartOffset,
                assistantSegmentAnchor: placement.assistantSegmentAnchor
            )
        }
    }
}

func computeTailVisualTextWindow(
    text: String,
    width: CGFloat,
    lines: Int,
    font: PlatformFontSpec,
    computeSourceStartOffset: Bool = true
) -> TailVisualTextWindow {
    guard !text.isEmpty, width > 1, lines > 0 else { return .empty }

    let utf16 = text.utf16
    let total = utf16.count
    var windowLen = min(2048, total)
    let maxLen = min(32768, total)
    let hasTrailingNewline = text.unicodeScalars.last.map(CharacterSet.newlines.contains) ?? false
    let attrs: [CFString: Any] = [kCTFontAttributeName: font.ctFont]

    var lastResult = TailVisualTextWindow.empty
    while true {
        let rawUTF16Start = utf16.index(utf16.endIndex, offsetBy: -windowLen, limitedBy: utf16.startIndex) ?? utf16.startIndex
        // Align to a valid Character boundary so we never split a composed grapheme cluster.
        var cursor = rawUTF16Start
        while cursor > utf16.startIndex && cursor.samePosition(in: text) == nil {
            cursor = utf16.index(before: cursor)
        }
        let chunkStart = cursor.samePosition(in: text) ?? text.startIndex
        let chunkString = String(text[chunkStart...])
        let chunk = chunkString as NSString

        // Materialize the small window before layout to avoid costly bridged string access.
        let measuredString = NSMutableString(string: chunk)
        // CoreText needs a following character to count a terminal empty line.
        // At other boundaries a sentinel can create a soft-wrapped line that
        // the displayed text does not contain, dropping a real preview row.
        if hasTrailingNewline {
            measuredString.append("\u{2060}")
        }
        guard let attrStr = CFAttributedStringCreate(nil, measuredString as CFString, attrs as CFDictionary) else {
            return lastResult
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attrStr)

        let path = CGMutablePath()
        path.addRect(CGRect(x: 0, y: 0, width: width, height: 10_000))
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        let linesCF = CTFrameGetLines(frame)
        let count = CFArrayGetCount(linesCF)

        if count == 0 { return .empty }

        let take = min(lines, count)
        var firstLoc = Int.max
        var lastMax = 0
        for i in (count - take)..<count {
            let unmanaged = CFArrayGetValueAtIndex(linesCF, i)
            let line = unsafeBitCast(unmanaged, to: CTLine.self)
            let r = CTLineGetStringRange(line)
            let loc = r.location
            let len = r.length
            firstLoc = min(firstLoc, loc)
            lastMax = max(lastMax, loc + len)
        }
        let first = firstLoc == Int.max ? 0 : firstLoc
        let tailRange = NSIntersectionRange(
            NSRange(location: first, length: max(0, lastMax - first)),
            NSRange(location: 0, length: chunk.length)
        )
        let safeTailRange = chunk.rangeOfComposedCharacterSequences(for: tailRange)
        guard let localRange = Range(safeTailRange, in: chunkString) else {
            return lastResult
        }
        let startOffset: Int
        if computeSourceStartOffset {
            let globalStart = utf16.index(chunkStart, offsetBy: safeTailRange.location)
            startOffset = text.distance(from: text.startIndex, to: globalStart)
        } else {
            startOffset = 0
        }
        lastResult = TailVisualTextWindow(
            text: String(chunkString[localRange]),
            sourceStartOffset: startOffset
        )

        if count >= lines || windowLen >= maxLen || windowLen >= total {
            break
        }

        windowLen = min(maxLen, min(total, windowLen * 2))
    }

    return lastResult
}
