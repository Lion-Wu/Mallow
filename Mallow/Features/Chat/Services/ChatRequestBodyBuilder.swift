//
//  ChatRequestBodyBuilder.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation

struct ChatRequestRoundMetadata: Sendable {
    let requestedModel: String
    let previousResponseID: String?
    let requestedThinking: [String: JSONValue]?

    init(requestBody: [String: Any]?, fallbackModel: String) {
        requestedModel = requestBody?["model"] as? String ?? fallbackModel
        previousResponseID = requestBody?["previous_response_id"] as? String
        requestedThinking = requestBody?
            .filter { ChatGenerationRound.thinkingParameterKeys.contains($0.key) }
            .mapValues(JSONValue.normalized)
    }
}

struct ChatRequestBodyBuilder: Sendable {
    private let advancedConfigurationApplier: ChatRequestAdvancedConfigurationApplier
    private let thinkingConfigurationApplier: ChatRequestThinkingConfigurationApplier

    init(
        advancedConfigurationApplier: ChatRequestAdvancedConfigurationApplier = ChatRequestAdvancedConfigurationApplier(),
        thinkingConfigurationApplier: ChatRequestThinkingConfigurationApplier = ChatRequestThinkingConfigurationApplier()
    ) {
        self.advancedConfigurationApplier = advancedConfigurationApplier
        self.thinkingConfigurationApplier = thinkingConfigurationApplier
    }

    func buildRequestBodyDictionary(
        model: String,
        messagePayload: [[String: Any]],
        developerPrompt: String?,
        endpoint: ChatAPIEndpointCandidate,
        apiAdvancedSettings: APIAdvancedSettings,
        toolUseSettings: ToolUseSettings = .defaults,
        toolDefinitions: [ChatToolDefinition],
        previousResponseID: String? = nil,
        thinkingCapability: ModelThinkingCapability?,
        thinkingOption: ModelThinkingOption?
    ) -> [String: Any] {
        let settings = apiAdvancedSettings.sanitized
        let effectivePreviousResponseID = toolUseSettings.useProviderContinuationIDs(for: endpoint)
            ? ChatRequestBodyProviderEncoder.normalizedPreviousResponseID(previousResponseID, endpoint: endpoint)
            : nil
        var requestBody = ChatRequestBodyProviderEncoder.makeBaseRequestBody(
            model: model,
            messagePayload: messagePayload,
            developerPrompt: developerPrompt,
            endpoint: endpoint,
            apiAdvancedSettings: settings,
            previousResponseID: effectivePreviousResponseID
        )
        if endpoint.style == .anthropicMessages, !settings.anthropicMaxTokensEnabled,
           let maximum = thinkingCapability?.maxOutputTokens {
            requestBody["max_tokens"] = maximum
        }
        advancedConfigurationApplier.apply(to: &requestBody, endpoint: endpoint, settings: settings)
        thinkingConfigurationApplier.apply(
            to: &requestBody,
            endpoint: endpoint,
            settings: settings,
            thinkingCapability: thinkingCapability,
            thinkingOption: thinkingOption
        )
        ChatToolSchemaEncoder.applyToolSchemas(
            to: &requestBody,
            endpoint: endpoint,
            definitions: toolDefinitions,
            previousResponseID: effectivePreviousResponseID
        )
        ChatToolResultMessageEncoder.applyResponsesPreviousResponseID(
            effectivePreviousResponseID,
            to: &requestBody,
            endpoint: endpoint
        )
        return requestBody
    }

    func buildRequestBodyData(
        model: String,
        messagePayload: [[String: Any]],
        developerPrompt: String?,
        endpoint: ChatAPIEndpointCandidate,
        apiAdvancedSettings: APIAdvancedSettings,
        toolUseSettings: ToolUseSettings = .defaults,
        toolDefinitions: [ChatToolDefinition],
        previousResponseID: String? = nil,
        thinkingCapability: ModelThinkingCapability?,
        thinkingOption: ModelThinkingOption?
    ) throws -> Data {
        let requestBody = buildRequestBodyDictionary(
            model: model,
            messagePayload: messagePayload,
            developerPrompt: developerPrompt,
            endpoint: endpoint,
            apiAdvancedSettings: apiAdvancedSettings,
            toolUseSettings: toolUseSettings,
            toolDefinitions: toolDefinitions,
            previousResponseID: previousResponseID,
            thinkingCapability: thinkingCapability,
            thinkingOption: thinkingOption
        )
        return try JSONSerialization.data(withJSONObject: requestBody, options: [.sortedKeys])
    }
}
