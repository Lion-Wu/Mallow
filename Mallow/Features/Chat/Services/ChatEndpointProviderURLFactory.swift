//
//  ChatEndpointProviderURLFactory.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

enum ChatEndpointBaseURL {
    static func normalizedComponents(from base: String) -> URLComponents? {
        var sanitized = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sanitized.isEmpty else { return nil }

        if !sanitized.contains("://") {
            sanitized = "http://\(sanitized)"
        }
        while sanitized.hasSuffix("/") {
            sanitized.removeLast()
        }
        guard var components = URLComponents(string: sanitized),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        components.scheme = scheme
        components.host = host.lowercased()
        return components
    }

    static func normalizedAPIBaseKey(_ base: String) -> String? {
        guard var comps = normalizedComponents(from: base) else { return nil }
        comps.path = canonicalPath(comps.path)
        return comps.url?.absoluteString
    }

    static func canonicalPath(_ path: String) -> String {
        var value = path
        while value.hasSuffix("/") {
            value.removeLast()
        }
        return value == "/" ? "" : value
    }

    static func joinPath(_ base: String, _ suffix: String) -> String {
        let normalizedBase = canonicalPath(base)
        if normalizedBase.isEmpty {
            return suffix.hasPrefix("/") ? suffix : "/\(suffix)"
        }
        return suffix.hasPrefix("/") ? normalizedBase + suffix : normalizedBase + "/" + suffix
    }

    static func isLocalHost(_ host: String) -> Bool {
        let normalized = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized == "localhost" || normalized == "127.0.0.1" || normalized == "::1"
            || normalized.hasSuffix(".local")
            || isPrivateIPv4Host(normalized) || isPrivateIPv6Host(normalized)
    }

    static func hostMatchesOfficialDomain(_ host: String, domain: String) -> Bool {
        host == domain || host.hasSuffix(".\(domain)")
    }

    private static func isPrivateIPv4Host(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (octets[0], octets[1]) {
        case (10, _), (172, 16...31), (192, 168), (169, 254), (127, _):
            return true
        default:
            return false
        }
    }

    private static func isPrivateIPv6Host(_ host: String) -> Bool {
        guard host.contains(":") else { return false }
        let normalized = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        return normalized == "::1" || normalized.hasPrefix("fc") || normalized.hasPrefix("fd") || normalized.hasPrefix("fe80:")
    }
}

enum ChatEndpointOfficialProviderDetector {
    private static let responsesDomains = ["openai.com", "openrouter.ai", "x.ai", "perplexity.ai", "openai.azure.com"]
    private static let chatCompletionsDomains = ["googleapis.com", "deepseek.com", "mistral.ai", "together.ai"]

    static func providerHint(for base: String) -> ChatProvider? {
        guard let comps = ChatEndpointBaseURL.normalizedComponents(from: base) else { return nil }
        let host = (comps.host ?? "").lowercased()
        if ChatEndpointBaseURL.hostMatchesOfficialDomain(host, domain: "anthropic.com") {
            return .anthropic
        }
        return isKnownOpenAICompatibleHost(host) ? .openAI : nil
    }

    static func preferredRequestStyle(for base: URLComponents) -> ChatRequestStyle? {
        let host = (base.host ?? "").lowercased()
        if ChatEndpointBaseURL.hostMatchesOfficialDomain(host, domain: "anthropic.com") {
            return .anthropicMessages
        }
        if matchesAny(host, domains: responsesDomains) {
            return .openAIResponses
        }
        if matchesAny(host, domains: chatCompletionsDomains) {
            return .openAIChatCompletions
        }
        return nil
    }

    static func isKnownOpenAICompatibleHost(_ host: String) -> Bool {
        let normalized = host.lowercased()
        return matchesAny(normalized, domains: responsesDomains) || matchesAny(normalized, domains: chatCompletionsDomains)
    }

    private static func matchesAny(_ host: String, domains: [String]) -> Bool {
        domains.contains { ChatEndpointBaseURL.hostMatchesOfficialDomain(host, domain: $0) }
    }
}

enum ChatEndpointProviderURLFactory {
    static func openAICompatibleURLs(from base: URLComponents) -> (chat: URL, models: URL)? {
        openAIStyleURLs(from: base, chatSuffix: "/responses", allowDeepSeekRoot: false)
    }

    static func chatCompletionsCompatibleURLs(from base: URLComponents) -> (chat: URL, models: URL)? {
        let path = ChatEndpointBaseURL.canonicalPath(base.path)
        let host = (base.host ?? "").lowercased()
        if ChatEndpointBaseURL.hostMatchesOfficialDomain(host, domain: "googleapis.com") {
            return googleOpenAICompatibleChatCompletionsURLs(from: base, path: path)
        }
        return openAIStyleURLs(from: base, chatSuffix: "/chat/completions", allowDeepSeekRoot: true)
    }

    private static func openAIStyleURLs(
        from base: URLComponents,
        chatSuffix: String,
        allowDeepSeekRoot: Bool
    ) -> (chat: URL, models: URL)? {
        let path = ChatEndpointBaseURL.canonicalPath(base.path)
        let host = (base.host ?? "").lowercased()
        let chatPath: String
        let modelsPath: String

        if let providerBasePath = officialOpenAICompatibleBasePath(for: host, path: path),
           path == providerBasePath || path.isEmpty {
            chatPath = providerBasePath + chatSuffix
            modelsPath = providerBasePath + "/models"
        } else if let stripped = strippingAnySuffix(path, suffixes: ["/chat/completions", "/responses", "/messages", "/models", "/chat"]) {
            chatPath = stripped + chatSuffix
            modelsPath = stripped + "/models"
        } else if allowDeepSeekRoot, path.isEmpty, ChatEndpointBaseURL.hostMatchesOfficialDomain(host, domain: "deepseek.com") {
            chatPath = chatSuffix
            modelsPath = "/models"
        } else if path.hasSuffix("/v1") || path.hasSuffix("/v1beta/openai") {
            chatPath = path + chatSuffix
            modelsPath = path + "/models"
        } else {
            chatPath = ChatEndpointBaseURL.joinPath(path, "/v1" + chatSuffix)
            modelsPath = ChatEndpointBaseURL.joinPath(path, "/v1/models")
        }

        return urls(from: base, chatPath: chatPath, modelsPath: modelsPath)
    }

    static func lmStudioOpenAICompatibleBase(from base: URLComponents) -> URLComponents {
        guard ChatEndpointOfficialProviderDetector.preferredRequestStyle(for: base) == nil else { return base }
        let path = ChatEndpointBaseURL.canonicalPath(base.path)
        if let prefix = strippingAnySuffix(path, suffixes: ["/api/v1/chat", "/api/v1/models", "/api/v1"]) {
            var components = base
            components.path = prefix + "/v1"
            return components
        }
        return base
    }

    static func lmStudioURLs(from base: URLComponents) -> (chat: URL, models: URL)? {
        let path = ChatEndpointBaseURL.canonicalPath(base.path)
        let nativeBasePath: String
        if let stripped = strippingAnySuffix(path, suffixes: ["/api/v1/chat", "/api/v1/models"]) {
            nativeBasePath = stripped + "/api/v1"
        } else if path.hasSuffix("/api/v1") {
            nativeBasePath = path
        } else if let prefix = strippingAnySuffix(path, suffixes: ["/v1/chat/completions", "/v1/responses", "/v1/models", "/v1"]) {
            nativeBasePath = ChatEndpointBaseURL.joinPath(prefix, "/api/v1")
        } else {
            nativeBasePath = ChatEndpointBaseURL.joinPath(path, "/api/v1")
        }
        return urls(from: base, chatPath: nativeBasePath + "/chat", modelsPath: nativeBasePath + "/models")
    }

    static func anthropicURLs(from base: URLComponents) -> (chat: URL, models: URL)? {
        let path = ChatEndpointBaseURL.canonicalPath(base.path)
        let chatPath: String
        let modelsPath: String

        if path.hasSuffix("/messages") {
            chatPath = path
            modelsPath = String(path.dropLast("/messages".count)) + "/models"
        } else if path.hasSuffix("/v1/models") {
            modelsPath = path
            chatPath = String(path.dropLast("/models".count)) + "/messages"
        } else if path.hasSuffix("/v1") {
            chatPath = path + "/messages"
            modelsPath = path + "/models"
        } else {
            chatPath = ChatEndpointBaseURL.joinPath(path, "/v1/messages")
            modelsPath = ChatEndpointBaseURL.joinPath(path, "/v1/models")
        }

        return urls(from: base, chatPath: chatPath, modelsPath: modelsPath)
    }

    private static func officialOpenAICompatibleBasePath(for host: String, path: String) -> String? {
        guard ChatEndpointBaseURL.hostMatchesOfficialDomain(host, domain: "openai.azure.com") else { return nil }
        let defaultBasePath = "/openai/v1"
        if path.isEmpty { return defaultBasePath }
        return path.hasSuffix(defaultBasePath) ? path : nil
    }

    private static func googleOpenAICompatibleChatCompletionsURLs(
        from base: URLComponents,
        path: String
    ) -> (chat: URL, models: URL)? {
        let compatibilityBase: String
        if let stripped = strippingAnySuffix(path, suffixes: ["/chat/completions", "/models"]) {
            compatibilityBase = stripped
        } else if path.hasSuffix("/openai") {
            compatibilityBase = path
        } else if path.hasSuffix("/v1beta") || path.hasSuffix("/v1") {
            compatibilityBase = path + "/openai"
        } else {
            compatibilityBase = ChatEndpointBaseURL.joinPath(path, "/v1beta/openai")
        }

        return urls(
            from: base,
            chatPath: compatibilityBase + "/chat/completions",
            modelsPath: compatibilityBase + "/models"
        )
    }

    private static func strippingAnySuffix(_ path: String, suffixes: [String]) -> String? {
        for suffix in suffixes where path.hasSuffix(suffix) {
            return String(path.dropLast(suffix.count))
        }
        return nil
    }

    private static func urls(
        from base: URLComponents,
        chatPath: String,
        modelsPath: String
    ) -> (chat: URL, models: URL)? {
        var comps = base
        comps.path = chatPath
        guard let chatURL = comps.url else { return nil }
        comps.path = modelsPath
        guard let modelsURL = comps.url else { return nil }
        return (chatURL, modelsURL)
    }
}
