//
//  ChatEndpointResolving.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation

struct DefaultChatEndpointResolver: Sendable {
    func endpointCandidates(for base: String, preferredProvider: ChatProvider?) -> [ChatAPIEndpointCandidate] {
        ChatAPIEndpointResolver.endpointCandidates(for: base, preferredProvider: preferredProvider)
    }

    func streamingCandidates(
        for base: String,
        providerHint: ChatProvider?,
        styleHint: ChatRequestStyle?
    ) -> [ChatAPIEndpointCandidate] {
        var candidates = endpointCandidates(for: base, preferredProvider: providerHint)

        if let providerHint, providerHint != .unknown {
            let providerMatched = candidates.filter { $0.provider == providerHint }
            if !providerMatched.isEmpty {
                candidates = providerMatched
            }
        }

        if let styleHint {
            let styleMatched = candidates.filter { $0.style == styleHint }
            if !styleMatched.isEmpty {
                candidates = styleMatched
            }
        }

        let preferredStyle = styleHint ?? ChatAPIEndpointResolver.defaultStyleHint(for: base)
        return ChatAPIEndpointResolver.prioritized(candidates, preferredStyle: preferredStyle)
    }
}

enum ChatAPIEndpointResolver {
    static func officialProviderHint(for base: String) -> ChatProvider? {
        ChatEndpointOfficialProviderDetector.providerHint(for: base)
    }

    static func endpointCandidate(
        for base: String,
        formatPreference: ChatAPIFormatPreference
    ) -> ChatAPIEndpointCandidate? {
        guard let provider = formatPreference.providerHint else { return nil }
        return endpointCandidate(
            for: base,
            provider: provider,
            preferredStyle: formatPreference.requestStyleHint
        )
    }

    static func endpointCandidate(
        for base: String,
        provider: ChatProvider,
        preferredStyle: ChatRequestStyle? = nil
    ) -> ChatAPIEndpointCandidate? {
        guard let comps = ChatEndpointBaseURL.normalizedComponents(from: base) else { return nil }
        var candidates: [ChatAPIEndpointCandidate] = []
        appendCandidates(for: provider, base: comps, to: &candidates)
        guard !candidates.isEmpty else { return nil }

        let effectiveStyle = preferredStyle
            ?? explicitStyleHint(from: comps)
            ?? ChatEndpointOfficialProviderDetector.preferredRequestStyle(for: comps)
        return effectiveStyle.flatMap { style in candidates.first { $0.style == style } } ?? candidates.first
    }

    static func autoDetectionCandidates(
        for base: String,
        preferredProvider: ChatProvider? = nil
    ) -> [ChatAPIEndpointCandidate] {
        guard let comps = ChatEndpointBaseURL.normalizedComponents(from: base) else { return [] }
        let candidates = endpointCandidates(for: base, preferredProvider: preferredProvider)
        let preferredStyle = explicitStyleHint(from: comps)
            ?? ChatEndpointOfficialProviderDetector.preferredRequestStyle(for: comps)
        return prioritized(candidates, preferredStyle: preferredStyle)
    }

    static func normalizedAPIBaseKey(_ base: String) -> String? {
        ChatEndpointBaseURL.normalizedAPIBaseKey(base)
    }

    static func endpointCandidates(for base: String, preferredProvider: ChatProvider? = nil) -> [ChatAPIEndpointCandidate] {
        guard let comps = ChatEndpointBaseURL.normalizedComponents(from: base) else { return [] }
        let path = ChatEndpointBaseURL.canonicalPath(comps.path).lowercased()
        let host = (comps.host ?? "").lowercased()

        var order = providerOrder(
            path: path,
            host: host,
            port: comps.port,
            isLocal: ChatEndpointBaseURL.isLocalHost(host),
            preferred: preferredProvider
        )
        switch explicitStyleHint(from: comps) {
        case .anthropicMessages:
            order.insert(.anthropic, at: 0)
        case .lmStudioRESTV1:
            order.insert(.lmStudio, at: 0)
        default:
            break
        }

        var candidates: [ChatAPIEndpointCandidate] = []
        candidates.reserveCapacity(order.count + 2)
        for provider in order {
            appendCandidates(for: provider, base: comps, to: &candidates)
        }
        return candidates
    }

    static func defaultStyleHint(for base: String) -> ChatRequestStyle? {
        guard let comps = ChatEndpointBaseURL.normalizedComponents(from: base) else { return nil }
        return explicitStyleHint(from: comps)
            ?? ChatEndpointOfficialProviderDetector.preferredRequestStyle(for: comps)
    }

    static func prioritized(
        _ candidates: [ChatAPIEndpointCandidate],
        preferredStyle: ChatRequestStyle?
    ) -> [ChatAPIEndpointCandidate] {
        guard let preferredStyle else { return candidates }
        return candidates.enumerated().sorted { lhs, rhs in
            let lhsPreferred = lhs.element.style == preferredStyle
            let rhsPreferred = rhs.element.style == preferredStyle
            if lhsPreferred != rhsPreferred {
                return lhsPreferred && !rhsPreferred
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func explicitStyleHint(from base: URLComponents) -> ChatRequestStyle? {
        let path = ChatEndpointBaseURL.canonicalPath(base.path)
        if path.hasSuffix("/chat/completions") || path.hasSuffix("/v1beta/openai") {
            return .openAIChatCompletions
        }
        if path.hasSuffix("/responses") {
            return .openAIResponses
        }
        if path.hasSuffix("/messages") {
            return .anthropicMessages
        }
        if ChatEndpointOfficialProviderDetector.preferredRequestStyle(for: base) == nil,
           path.hasSuffix("/api/v1/chat") || path.hasSuffix("/api/v1/models") || path.hasSuffix("/api/v1") {
            return .lmStudioRESTV1
        }
        return nil
    }

    private static func providerOrder(
        path: String,
        host: String,
        port: Int?,
        isLocal: Bool,
        preferred: ChatProvider?
    ) -> [ChatProvider] {
        var heuristics: [ChatProvider] = []
        func append(_ provider: ChatProvider, to list: inout [ChatProvider]) {
            guard !list.contains(provider) else { return }
            list.append(provider)
        }

        if ChatEndpointBaseURL.hostMatchesOfficialDomain(host, domain: "anthropic.com") {
            append(.anthropic, to: &heuristics)
        }
        if ChatEndpointOfficialProviderDetector.isKnownOpenAICompatibleHost(host) || path.contains("/v1beta/openai") {
            append(.openAI, to: &heuristics)
        }
        if host.contains("lmstudio") || (isLocal && port == 1234) {
            append(.lmStudio, to: &heuristics)
        }

        var order: [ChatProvider] = []
        if !heuristics.isEmpty {
            heuristics.forEach { append($0, to: &order) }
            if let preferred, preferred != .unknown {
                append(preferred, to: &order)
            }
        } else {
            if let preferred, preferred != .unknown {
                append(preferred, to: &order)
            }
            append(.unknown, to: &order)
            append(.openAI, to: &order)
        }

        append(.unknown, to: &order)
        if isLocal || preferred == .lmStudio || heuristics.contains(.lmStudio) {
            append(.lmStudio, to: &order)
        }
        append(.openAI, to: &order)
        if preferred == .anthropic || heuristics.contains(.anthropic) {
            append(.anthropic, to: &order)
        }
        return order
    }

    private static func appendCandidates(
        for provider: ChatProvider,
        base: URLComponents,
        to list: inout [ChatAPIEndpointCandidate]
    ) {
        switch provider {
        case .lmStudio:
            append(provider: .lmStudio, style: .lmStudioRESTV1, urls: ChatEndpointProviderURLFactory.lmStudioURLs(from: base), to: &list)
            let openAIBase = ChatEndpointProviderURLFactory.lmStudioOpenAICompatibleBase(from: base)
            appendOpenAICompatibleCandidates(provider: .lmStudio, base: openAIBase, to: &list)
        case .anthropic:
            append(provider: .anthropic, style: .anthropicMessages, urls: ChatEndpointProviderURLFactory.anthropicURLs(from: base), to: &list)
        case .openAI, .unknown:
            appendOpenAICompatibleCandidates(provider: provider, base: base, to: &list)
        }
    }

    private static func appendOpenAICompatibleCandidates(
        provider: ChatProvider,
        base: URLComponents,
        to list: inout [ChatAPIEndpointCandidate]
    ) {
        append(provider: provider, style: .openAIResponses, urls: ChatEndpointProviderURLFactory.openAICompatibleURLs(from: base), to: &list)
        append(provider: provider, style: .openAIChatCompletions, urls: ChatEndpointProviderURLFactory.chatCompletionsCompatibleURLs(from: base), to: &list)
    }

    private static func append(
        provider: ChatProvider,
        style: ChatRequestStyle,
        urls: (chat: URL, models: URL)?,
        to list: inout [ChatAPIEndpointCandidate]
    ) {
        guard let urls else { return }
        let candidate = ChatAPIEndpointCandidate(
            provider: provider,
            style: style,
            chatURL: urls.chat,
            modelsURL: urls.models
        )
        guard !list.contains(where: { $0.style == candidate.style && $0.chatURL == candidate.chatURL }) else { return }
        list.append(candidate)
    }
}
