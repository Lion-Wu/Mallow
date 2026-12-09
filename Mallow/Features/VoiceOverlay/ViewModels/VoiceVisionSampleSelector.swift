//
//  VoiceVisionSampleSelector.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation

enum VoiceVisionSampleSelector {
    static let maxStoredSamples = 72

    static func selectedAttachments(
        from samples: [VoiceVisionCaptureSample],
        startedAt: Date?,
        now: Date = Date(),
        isAvailable: Bool
    ) -> [ChatImageAttachment] {
        guard isAvailable, !samples.isEmpty else { return [] }

        let duration = utteranceDuration(samples: samples, startedAt: startedAt, now: now)
        let desiredCount = desiredAttachmentCount(forDuration: duration)
        let selectedSamples = visuallyDiverseSamples(samples, limit: desiredCount)
        return selectedSamples.map(\.attachment)
    }

    static func estimatedAttachmentCount(
        from samples: [VoiceVisionCaptureSample],
        startedAt: Date?,
        now: Date = Date(),
        isAvailable: Bool
    ) -> Int {
        guard isAvailable, !samples.isEmpty else { return 0 }
        let duration = utteranceDuration(samples: samples, startedAt: startedAt, now: now)
        let desiredCount = desiredAttachmentCount(forDuration: duration)
        return min(samples.count, desiredCount)
    }

    static func evenlyDownsampled(
        _ samples: [VoiceVisionCaptureSample],
        limit: Int
    ) -> [VoiceVisionCaptureSample] {
        guard samples.count > limit else { return samples }
        guard limit > 1 else { return [samples[samples.count / 2]] }

        var result: [VoiceVisionCaptureSample] = []
        result.reserveCapacity(limit)
        for index in 0..<limit {
            let fraction = Double(index) / Double(limit - 1)
            let sampleIndex = Int(round(fraction * Double(samples.count - 1)))
            result.append(samples[min(max(0, sampleIndex), samples.count - 1)])
        }
        return result
    }

    static func desiredAttachmentCount(forDuration duration: TimeInterval) -> Int {
        desiredAttachmentCount(
            forDuration: duration,
            maximumCount: VoiceVisionCaptureTuning.maximumAttachmentCount
        )
    }

    static func desiredAttachmentCount(
        forDuration duration: TimeInterval,
        maximumCount: Int
    ) -> Int {
        guard maximumCount > 1 else { return max(0, maximumCount) }

        let duration = max(0, duration)
        guard duration < VoiceVisionCaptureTuning.attachmentCountSaturationDuration else {
            return maximumCount
        }

        let progress = duration / VoiceVisionCaptureTuning.attachmentCountSaturationDuration
        let attachmentSteps = maximumCount - 1
        let curveStrength = max(1.0, Double(attachmentSteps) * 1.5)
        let curvedProgress = log1p(curveStrength * progress) / log1p(curveStrength)
        let curvedCount = 1 + Int(round(Double(attachmentSteps) * curvedProgress))
        return max(1, min(maximumCount, curvedCount))
    }

    static func normalizedMIMEType(_ mimeType: String?) -> String {
        let normalized = mimeType?
            .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalized == "image/jpg" {
            return "image/jpeg"
        }
        if let normalized, !normalized.isEmpty {
            return normalized
        }
        return "image/jpeg"
    }

    private static func utteranceDuration(
        samples: [VoiceVisionCaptureSample],
        startedAt: Date?,
        now: Date
    ) -> TimeInterval {
        let start = startedAt ?? samples.first?.capturedAt ?? now
        return max(1, now.timeIntervalSince(start))
    }

    private static func visuallyDiverseSamples(
        _ samples: [VoiceVisionCaptureSample],
        limit: Int
    ) -> [VoiceVisionCaptureSample] {
        guard !samples.isEmpty else { return [] }
        guard limit > 0 else { return [] }

        #if os(iOS) || os(macOS)
        let fingerprintedSamples = samples.enumerated().compactMap { index, sample -> FingerprintedSample? in
            guard let fingerprint = sample.visualFingerprint else { return nil }
            return FingerprintedSample(index: index, sample: sample, fingerprint: fingerprint)
        }
        guard fingerprintedSamples.count == samples.count else {
            return evenlyDownsampled(samples, limit: limit)
        }

        var selected: [FingerprintedSample] = [fingerprintedSamples[fingerprintedSamples.count - 1]]
        let cappedLimit = min(limit, fingerprintedSamples.count)
        while selected.count < cappedLimit {
            let next = fingerprintedSamples
                .filter { candidate in !selected.contains(where: { $0.index == candidate.index }) }
                .map { candidate -> (sample: FingerprintedSample, distance: Double) in
                    let distance = selected
                        .map { VoiceVisionVisualFingerprint.visualDistance(candidate.fingerprint, $0.fingerprint) }
                        .min() ?? .greatestFiniteMagnitude
                    return (candidate, distance)
                }
                .max { lhs, rhs in
                    if lhs.distance == rhs.distance {
                        return lhs.sample.index < rhs.sample.index
                    }
                    return lhs.distance < rhs.distance
                }

            guard let next, next.distance >= VoiceVisionCaptureTuning.selectionDistinctThreshold else {
                break
            }
            selected.append(next.sample)
        }

        return selected
            .sorted { $0.index < $1.index }
            .map(\.sample)
        #else
        return evenlyDownsampled(samples, limit: limit)
        #endif
    }

    #if os(iOS) || os(macOS)
    private struct FingerprintedSample {
        let index: Int
        let sample: VoiceVisionCaptureSample
        let fingerprint: VoiceVisionVisualFingerprint
    }
    #endif
}
