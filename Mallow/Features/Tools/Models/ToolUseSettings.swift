//
//  ToolUseSettings.swift
//  Mallow
//
//  Created by Codex on 2026.06.22.
//

import Foundation

enum ToolAuthorizationMode: String, Codable, CaseIterable, Sendable {
    case askEveryTime
    case readOnly
    case readWrite
}

struct ToolUseSettings: Codable, Equatable, Sendable {
    var isEnabled: Bool
    var enabledGroups: Set<String>

    func isGroupEnabled(_ id: String) -> Bool {
        enabledGroups.contains(id) || (id == "time" && requiresTimeTool)
    }

    mutating func setGroup(_ id: String, enabled: Bool) {
        if enabled { enabledGroups.insert(id) } else { enabledGroups.remove(id) }
    }

    var authorizationMode: ToolAuthorizationMode
    var allowHighRiskToolAutoExecution: Bool
    var useProviderContinuationIDs: Bool
    var openAIResponsesStatefulEndpointURLs: [String]

    init(
        isEnabled: Bool = false,
        enabledGroups: Set<String> = [],
        authorizationMode: ToolAuthorizationMode = .readOnly,
        allowHighRiskToolAutoExecution: Bool = false,
        useProviderContinuationIDs: Bool = true,
        openAIResponsesStatefulEndpointURLs: [String] = ToolUseSettings.defaultOpenAIResponsesStatefulEndpointURLs
    ) {
        self.isEnabled = isEnabled
        self.enabledGroups = enabledGroups
        self.authorizationMode = authorizationMode
        self.allowHighRiskToolAutoExecution = allowHighRiskToolAutoExecution
        self.useProviderContinuationIDs = useProviderContinuationIDs
        self.openAIResponsesStatefulEndpointURLs = Self.normalizedOpenAIResponsesStatefulEndpointURLs(openAIResponsesStatefulEndpointURLs)
    }

    static let defaultOpenAIResponsesStatefulEndpointURLs = [
        "https://api.openai.com/v1/responses"
    ]

    static let defaults = ToolUseSettings()

    func resettingDeveloperRequestPolicyToDefaults() -> ToolUseSettings {
        var next = self
        let defaults = Self.defaults
        next.useProviderContinuationIDs = defaults.useProviderContinuationIDs
        next.openAIResponsesStatefulEndpointURLs = defaults.openAIResponsesStatefulEndpointURLs
        return next
    }

    var requiresTimeTool: Bool {
        ChatToolRegistry.builtIn.registrations.contains {
            enabledGroups.contains($0.group.id) && $0.definition.generalRuleRequirements.contains(.dateTime)
        }
    }

    func useProviderContinuationIDs(for endpoint: ChatAPIEndpointCandidate) -> Bool {
        switch endpoint.style {
        case .lmStudioRESTV1:
            return useProviderContinuationIDs
        case .openAIResponses:
            return isOpenAIResponsesStatefulChatEnabled(for: endpoint)
        case .openAIChatCompletions, .anthropicMessages:
            return false
        }
    }

    mutating func enableOpenAIResponsesStatefulChat(for endpoint: ChatAPIEndpointCandidate) {
        guard let key = Self.providerContinuationIDPreferenceKey(for: endpoint) else { return }
        var urls = Self.normalizedOpenAIResponsesStatefulEndpointURLs(openAIResponsesStatefulEndpointURLs)
        guard !urls.contains(key) else { return }
        urls.append(key)
        openAIResponsesStatefulEndpointURLs = urls
    }

    mutating func removeOpenAIResponsesStatefulEndpointURL(_ endpointURL: String) {
        let normalized = Self.normalizedEndpointURL(endpointURL)
        openAIResponsesStatefulEndpointURLs = Self.normalizedOpenAIResponsesStatefulEndpointURLs(openAIResponsesStatefulEndpointURLs)
            .filter { $0 != normalized }
    }

    func isOpenAIResponsesStatefulChatEnabled(for endpoint: ChatAPIEndpointCandidate) -> Bool {
        guard let key = Self.providerContinuationIDPreferenceKey(for: endpoint) else { return false }
        return Self.normalizedOpenAIResponsesStatefulEndpointURLs(openAIResponsesStatefulEndpointURLs).contains(key)
    }

    static func providerContinuationIDPreferenceKey(for endpoint: ChatAPIEndpointCandidate) -> String? {
        guard supportsProviderContinuationIDPreference(for: endpoint) else { return nil }
        return normalizedEndpointURL(endpoint.chatURL)
    }

    static func supportsProviderContinuationIDPreference(for endpoint: ChatAPIEndpointCandidate) -> Bool {
        endpoint.provider == .openAI && endpoint.style == .openAIResponses
    }

    static func normalizedOpenAIResponsesStatefulEndpointURLs(_ urls: [String]) -> [String] {
        var seen = Set<String>()
        var normalized: [String] = []
        for url in urls {
            let key = normalizedEndpointURL(url)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            normalized.append(key)
        }
        return normalized
    }

    private static func normalizedEndpointURL(_ rawURL: String) -> String {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            return trimmed.lowercased()
        }
        return normalizedEndpointURL(url)
    }

    private static func normalizedEndpointURL(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.lowercased()
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.query = nil
        components.fragment = nil
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        components.path = path.isEmpty ? "" : "/" + path
        return components.url?.absoluteString ?? url.absoluteString.lowercased()
    }
}

enum ChatToolAuthorizationPolicy {
    enum Decision: Equatable {
        case allow
        case ask
    }

    static func decision(for definition: ChatToolDefinition, settings: ToolUseSettings) -> Decision {
        if definition.requiresHighRiskAutoExecution && !settings.allowHighRiskToolAutoExecution {
            return .ask
        }

        switch settings.authorizationMode {
        case .askEveryTime:
            return .ask
        case .readOnly:
            return (definition.operationKind == .read || definition.operationKind == .display) ? .allow : .ask
        case .readWrite:
            return .allow
        }
    }
}

enum ToolUseSettingsCodec {
    static func encode(_ settings: ToolUseSettings) -> String? {
        var normalized = settings
        normalized.openAIResponsesStatefulEndpointURLs = ToolUseSettings.normalizedOpenAIResponsesStatefulEndpointURLs(
            settings.openAIResponsesStatefulEndpointURLs
        )
        guard let data = try? JSONEncoder().encode(normalized) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func decode(from raw: String?, fallback: ToolUseSettings = .defaults) -> ToolUseSettings {
        guard let raw,
              let data = raw.data(using: .utf8),
              var decoded = try? JSONDecoder().decode(ToolUseSettings.self, from: data) else {
            return fallback
        }
        decoded.openAIResponsesStatefulEndpointURLs = ToolUseSettings.normalizedOpenAIResponsesStatefulEndpointURLs(
            decoded.openAIResponsesStatefulEndpointURLs
        )
        return decoded
    }
}
