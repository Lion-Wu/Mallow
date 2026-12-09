//
//  ChatRequestThinkingConfigurationApplier.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

struct ChatRequestThinkingConfigurationApplier: Sendable {
    func apply(
        to requestBody: inout [String: Any],
        endpoint: ChatAPIEndpointCandidate,
        settings: APIAdvancedSettings,
        thinkingCapability: ModelThinkingCapability?,
        thinkingOption: ModelThinkingOption?
    ) {
        if endpoint.style == .anthropicMessages {
            applyAnthropic(to: &requestBody, settings: settings, capability: thinkingCapability, option: thinkingOption)
            return
        }
        guard let option = thinkingOption, option != .serverDefault else { return }
        if let capability = thinkingCapability, !capability.isConfigurable {
            return
        }

        switch endpoint.style {
        case .lmStudioRESTV1:
            requestBody["reasoning"] = option == .none ? "off" : option.rawValue

        case .openAIResponses:
            requestBody["reasoning"] = ["effort": openAIReasoningEffort(for: option)]

        case .openAIChatCompletions:
            if let requestParameter = thinkingCapability?.requestParameter {
                switch requestParameter {
                case .reasoningEffort:
                    requestBody["reasoning_effort"] = openAIReasoningEffort(for: option)
                case .reasoning:
                    requestBody["reasoning"] = ["effort": openAIReasoningEffort(for: option)]
                case .thinking:
                    requestBody["thinking"] = ["type": option.isDisabled ? "disabled" : "enabled"]
                }
                return
            }
            if endpoint.provider != .anthropic {
                requestBody["reasoning_effort"] = openAIReasoningEffort(for: option)
            }

        case .anthropicMessages:
            break
        }
    }

    private func openAIReasoningEffort(for option: ModelThinkingOption) -> String {
        option == .off ? "none" : option.rawValue
    }

    private func applyAnthropic(
        to requestBody: inout [String: Any],
        settings: APIAdvancedSettings,
        capability: ModelThinkingCapability?,
        option: ModelThinkingOption?
    ) {
        guard capability?.options.isEmpty != true else { return }
        let modes = capability?.anthropicThinkingModes ?? []
        let mode: String?
        if !settings.anthropicThinkingModeOverride.isEmpty {
            mode = settings.anthropicThinkingModeOverride
        } else if option?.isDisabled == true, modes.contains("disabled") {
            mode = "disabled"
        } else if let option, option.isEffortLevel,
                  modes.contains("adaptive"),
                  capability?.anthropicEfforts?.contains(option) == true {
            mode = "adaptive"
        } else if option == .on, modes.contains("enabled") {
            mode = "enabled"
        } else if option == .on, modes.contains("adaptive") {
            mode = "adaptive"
        } else {
            mode = nil
        }
        if let mode {
            var thinking: [String: Any] = ["type": mode]
            if mode == "enabled" {
                let maximum = requestBody["max_tokens"] as? Int ?? APIAdvancedSettings.anthropicDefaultMaxTokens
                thinking["budget_tokens"] = settings.anthropicThinkingBudgetEnabled
                    ? settings.anthropicThinkingBudget : maximum - 1
            }
            requestBody["thinking"] = thinking
        }
        guard mode == "adaptive" else { return }
        if settings.anthropicThinkingModeOverride == "adaptive", !settings.anthropicEffortOverride.isEmpty {
            requestBody["output_config"] = ["effort": settings.anthropicEffortOverride]
        } else if let option, option.isEffortLevel,
                  capability?.anthropicEfforts?.contains(option) == true {
            requestBody["output_config"] = ["effort": option.rawValue]
        }
    }
}
