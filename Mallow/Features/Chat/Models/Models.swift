//
//  Models.swift
//  Mallow
//
//  Created by Lion Wu on 2024.09.22.
//

import Foundation

enum ChatProvider: String, Codable, Sendable {
    case openAI = "openai"
    case anthropic = "anthropic"
    case lmStudio = "lmstudio"
    case unknown = "unknown"

    var displayName: String {
        switch self {
        case .openAI:
            NSLocalizedString("PROVIDER_OPENAI", value: "OpenAI", comment: "Provider display name")
        case .anthropic:
            NSLocalizedString("PROVIDER_ANTHROPIC", value: "Anthropic", comment: "Provider display name")
        case .lmStudio:
            NSLocalizedString("PROVIDER_LM_STUDIO", value: "LM Studio", comment: "Provider display name")
        case .unknown:
            NSLocalizedString("COMMON_UNKNOWN", value: "Unknown", comment: "Provider display name")
        }
    }
}

enum ChatRequestStyle: String, Codable, Sendable {
    case openAIResponses
    case openAIChatCompletions
    case lmStudioRESTV1
    case anthropicMessages

    var toolCallingTransport: ChatToolCallingTransport {
        switch self {
        case .openAIResponses:
            return .openAIResponsesAPI
        case .openAIChatCompletions:
            return .openAIChatCompletionsAPI
        case .anthropicMessages:
            return .anthropicMessagesAPI
        case .lmStudioRESTV1:
            return .promptProtocol
        }
    }
}

enum ChatToolCallingTransport: Equatable, Sendable {
    case openAIResponsesAPI
    case openAIChatCompletionsAPI
    case anthropicMessagesAPI
    case promptProtocol
}

enum ChatAPIFormatPreference: String, Codable, CaseIterable, Sendable {
    case automatic
    case openAIResponses
    case openAIChatCompletions
    case anthropic
    case lmStudio

    var providerHint: ChatProvider? {
        switch self {
        case .automatic:
            return nil
        case .openAIResponses, .openAIChatCompletions:
            return .openAI
        case .anthropic:
            return .anthropic
        case .lmStudio:
            return .lmStudio
        }
    }

    var requestStyleHint: ChatRequestStyle? {
        switch self {
        case .automatic:
            return nil
        case .openAIResponses:
            return .openAIResponses
        case .openAIChatCompletions:
            return .openAIChatCompletions
        case .anthropic:
            return .anthropicMessages
        case .lmStudio:
            return .lmStudioRESTV1
        }
    }

    var displayName: String {
        switch self {
        case .automatic:
            NSLocalizedString("COMMON_AUTOMATIC", value: "Automatic", comment: "Automatic API format preference")
        case .openAIResponses:
            NSLocalizedString("API_FORMAT_OPENAI_RESPONSES", value: "OpenAI Responses", comment: "API format preference")
        case .openAIChatCompletions:
            NSLocalizedString("API_FORMAT_OPENAI_CHAT_COMPLETIONS", value: "OpenAI Chat Completions", comment: "API format preference")
        case .anthropic, .lmStudio:
            providerHint?.displayName
                ?? NSLocalizedString("COMMON_AUTOMATIC", value: "Automatic", comment: "Automatic API format preference")
        }
    }
}

struct ChatAPIFormatOption: Identifiable, Sendable {
    let preference: ChatAPIFormatPreference
    var id: String { preference.rawValue }
    var displayName: String { preference.displayName }
}

enum ChatProviderDescriptorRegistry {
    static let apiFormatOptions: [ChatAPIFormatOption] = ChatAPIFormatPreference.allCases.map(ChatAPIFormatOption.init)
}

struct ChatAPIEndpointCandidate: Hashable, Sendable {
    let provider: ChatProvider
    let style: ChatRequestStyle
    let chatURL: URL
    let modelsURL: URL

    var toolCallingTransport: ChatToolCallingTransport {
        style.toolCallingTransport
    }
}
