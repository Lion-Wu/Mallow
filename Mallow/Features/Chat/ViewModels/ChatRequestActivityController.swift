//
//  ChatRequestActivityController.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

@MainActor
final class ChatRequestActivityController {
    var onPublishedStateChange: ((_ isLoading: Bool, _ isPriming: Bool) -> Void)?

    private(set) var isLoading = false
    private(set) var isPriming = false
    private(set) var sending = false
    var currentAssistantMessageID: UUID?
    var interruptedAssistantMessageID: UUID?
    var pendingAssistantParentMessageID: UUID?

    var hasActiveTextRequest: Bool {
        sending || isLoading || isPriming
    }

    func publishCurrentState() {
        onPublishedStateChange?(isLoading, isPriming)
    }

    func markActive(pendingParentMessageID: UUID?) {
        updatePublishedState {
            isPriming = true
            isLoading = true
            sending = true
            currentAssistantMessageID = nil
            interruptedAssistantMessageID = nil
            pendingAssistantParentMessageID = pendingParentMessageID
        }
    }

    func markInactive() {
        updatePublishedState {
            isPriming = false
            isLoading = false
            sending = false
        }
    }

    func clearAssistantTracking() {
        currentAssistantMessageID = nil
        interruptedAssistantMessageID = nil
        pendingAssistantParentMessageID = nil
    }

    func keepActiveForRetry() {
        updatePublishedState {
            isLoading = true
            sending = true
            if currentAssistantMessageID == nil {
                isPriming = true
            }
        }
    }

    func markAssistantDeltaStarted() {
        updatePublishedState {
            isPriming = false
            isLoading = true
        }
    }

    private func updatePublishedState(_ mutate: () -> Void) {
        let before = (isLoading, isPriming)
        mutate()
        if (isLoading, isPriming) != before {
            onPublishedStateChange?(isLoading, isPriming)
        }
    }
}
