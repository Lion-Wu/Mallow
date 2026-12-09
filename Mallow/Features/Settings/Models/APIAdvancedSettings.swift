//
//  APIAdvancedSettings.swift
//  Mallow
//
//  Created by Lion Wu on 2024.09.29.
//

import Foundation

struct APIAdvancedSettings: Codable, Equatable, Sendable {
    static let defaults = APIAdvancedSettings()
    static let anthropicDefaultMaxTokens = 32_000

    var openAIResponsesMaxOutputTokens: Int = 0
    var openAIResponsesSampling: APIAdvancedSamplingSettings = .defaults
    var openAIChatMaxCompletionTokens: Int = 0
    var openAIChatSampling: APIAdvancedSamplingSettings = .defaults
    var lmStudioMaxTokens: Int = 0
    var lmStudioSampling: APIAdvancedSamplingSettings = .defaults
    var anthropicMaxTokens: Int = Self.anthropicDefaultMaxTokens
    var anthropicSampling: APIAdvancedSamplingSettings = .defaults
    var anthropicMaxTokensEnabled: Bool = false
    var anthropicThinkingModeOverride: String = ""
    var anthropicThinkingBudgetEnabled: Bool = false
    var anthropicThinkingBudget: Int = Self.anthropicDefaultMaxTokens - 1
    var anthropicEffortOverride: String = ""

    var sanitized: APIAdvancedSettings {
        var copy = self
        copy.openAIResponsesMaxOutputTokens = max(0, openAIResponsesMaxOutputTokens)
        copy.openAIResponsesSampling = openAIResponsesSampling.sanitized
        copy.openAIChatMaxCompletionTokens = max(0, openAIChatMaxCompletionTokens)
        copy.openAIChatSampling = openAIChatSampling.sanitized
        copy.lmStudioMaxTokens = max(0, lmStudioMaxTokens)
        copy.lmStudioSampling = lmStudioSampling.sanitized
        return copy
    }
}

struct APIAdvancedSamplingSettings: Codable, Equatable, Sendable {
    static let defaults = APIAdvancedSamplingSettings()

    var temperatureEnabled: Bool = false
    var temperature: Double = 1
    var topPEnabled: Bool = false
    var topP: Double = 1
    var topKEnabled: Bool = false
    var topK: Int = 0
    var minPEnabled: Bool = false
    var minP: Double = 0
    var topAEnabled: Bool = false
    var topA: Double = 0
    var presencePenaltyEnabled: Bool = false
    var presencePenalty: Double = 0
    var frequencyPenaltyEnabled: Bool = false
    var frequencyPenalty: Double = 0
    var repetitionPenaltyEnabled: Bool = false
    var repetitionPenalty: Double = 1
    var seedEnabled: Bool = false
    var seed: Int = 0
    var contextLengthEnabled: Bool = false
    var contextLength: Int = 0
    var jsonModeEnabled: Bool = false
    var structuredOutputsEnabled: Bool = false
    var logprobsEnabled: Bool = false
    var topLogprobsEnabled: Bool = false
    var topLogprobs: Int = 0
    var verbosityEnabled: Bool = false
    var verbosity: String = "medium"

    var sanitized: APIAdvancedSamplingSettings {
        var copy = self
        copy.temperature = temperature.clamped(to: 0...2)
        copy.topP = topP.clamped(to: 0...1)
        copy.topK = max(0, topK)
        copy.minP = minP.clamped(to: 0...1)
        copy.topA = topA.clamped(to: 0...1)
        copy.presencePenalty = presencePenalty.clamped(to: -2...2)
        copy.frequencyPenalty = frequencyPenalty.clamped(to: -2...2)
        copy.repetitionPenalty = repetitionPenalty.clamped(to: 0...2)
        copy.seed = max(0, seed)
        copy.contextLength = max(0, contextLength)
        copy.topLogprobs = max(0, min(topLogprobs, 20))
        copy.verbosity = Self.sanitizedVerbosity(verbosity)
        return copy
    }

    private static func sanitizedVerbosity(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "low": "low"
        case "high": "high"
        case "max": "max"
        default: "medium"
        }
    }
}

enum APIAdvancedSettingsCodec {
    static func decode(
        from json: String?,
        fallback: APIAdvancedSettings = .defaults
    ) -> APIAdvancedSettings {
        guard let json, !json.isEmpty, let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(APIAdvancedSettings.self, from: data) else {
            return fallback.sanitized
        }
        return decoded.sanitized
    }

    static func encode(_ settings: APIAdvancedSettings) -> String? {
        guard let data = try? JSONEncoder().encode(settings.sanitized) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
