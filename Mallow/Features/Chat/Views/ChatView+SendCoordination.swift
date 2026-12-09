//
//  ChatView+SendCoordination.swift
//  Mallow
//
//  Created by OpenAI Codex on 2026/06/14.
//

import SwiftUI

#if os(iOS) || os(macOS) || os(visionOS)
extension ChatView {
    private var canSendCurrentDraft: Bool {
        !viewModel.userMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || viewModel.hasPendingImageAttachments
    }

    private var hasOtherActivityForVoiceModeStart: Bool {
        chatSessionsViewModel.hasActiveTextRequests || audioManager.audioPlaybackSnapshot.hasVoiceWork
    }

    @discardableResult
    func sendIfPossible() -> Bool {
        guard canSendCurrentDraft else { return false }
        guard viewModel.ensureModelReadyForSending() else { return false }
        if viewModel.isLoading || viewModel.isPriming || viewModel.isToolContinuationLoading {
            return queueCurrentDraftIfPossible()
        }
        if viewModel.shouldWarnAboutUnsupportedImageInputBeforeSending() {
            activeAlert = .unsupportedImageSend
            return false
        }
        return performSend(ignoringUnsupportedImageInputs: false)
    }

    @discardableResult
    func queueCurrentDraftIfPossible() -> Bool {
        guard canSendCurrentDraft else { return false }
        guard viewModel.enqueueCurrentDraft() else { return false }
        triggerTextHaptic(.lightTap)
        return true
    }

    @discardableResult
    func performSend(ignoringUnsupportedImageInputs: Bool) -> Bool {
        expectAssistantResponseHaptics = true
        didTriggerResponseStartHaptic = false
        requestScrollToBottomAfterSend()
        guard viewModel.sendMessage(ignoringUnsupportedImageInputs: ignoringUnsupportedImageInputs) else {
            resetResponseHaptics()
            cancelScrollToBottomAfterSend()
            return false
        }
        triggerTextHaptic(.lightTap)
        return true
    }

    func publishNothingToSendAfterDroppingImages() {
        errorCenter.publish(
            title: NSLocalizedString("CHAT_NOTHING_TO_SEND", value: "Nothing to send", comment: "Shown when sending is skipped because no text remains after removing unsupported image inputs"),
            message: NSLocalizedString("CHAT_IMAGES_IGNORED", value: "All selected images were ignored because this model only accepts text input.", comment: "Shown when selected images are dropped for a text-only model"),
            category: .textModel
        )
    }

    @discardableResult
    func performRealtimeVoiceSend(_ text: String, imageAttachments: [ChatImageAttachment]) -> Bool {
        expectAssistantResponseHaptics = true
        didTriggerResponseStartHaptic = false
        requestScrollToBottomAfterSend()
        guard viewModel.sendRealtimeVoiceMessage(text, imageAttachments: imageAttachments) else {
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                viewModel.userMessage = text
            }
            imageImportDriver.appendPendingImageAttachments(
                imageAttachments,
                viewModel: viewModel,
                errorCenter: errorCenter,
                focusInput: { isInputFocused = true }
            )
            resetResponseHaptics()
            cancelScrollToBottomAfterSend()
            if viewModel.isLoading || viewModel.isPriming || viewModel.isToolContinuationLoading {
                _ = queueCurrentDraftIfPossible()
            } else if viewModel.isModelReady, viewModel.shouldWarnAboutUnsupportedImageInputBeforeSending() {
                activeAlert = .unsupportedImageSend
            }
            return false
        }
        triggerTextHaptic(.lightTap)
        return true
    }

    @discardableResult
    func sendQueuedDraftImmediately(_ draftID: UUID, ignoringUnsupportedImageInputs: Bool = false) -> Bool {
        guard viewModel.ensureModelReadyForSending() else { return false }
        if !ignoringUnsupportedImageInputs,
           let draft = viewModel.queuedDraft(id: draftID),
           viewModel.shouldWarnAboutUnsupportedImageInput(for: draft) {
            viewModel.requestUnsupportedImageConfirmationForQueuedDraft(id: draftID)
            return false
        }
        expectAssistantResponseHaptics = true
        didTriggerResponseStartHaptic = false
        requestScrollToBottomAfterSend()
        guard viewModel.sendQueuedDraftNow(
            id: draftID,
            ignoringUnsupportedImageInputs: ignoringUnsupportedImageInputs
        ) else {
            resetResponseHaptics()
            cancelScrollToBottomAfterSend()
            return false
        }
        triggerTextHaptic(.lightTap)
        return true
    }

    func interruptAllActivitiesForVoiceModeStart() {
        chatSessionsViewModel.cancelAllActiveTextRequests(autostartQueuedDrafts: false)
        if audioManager.audioPlaybackSnapshot.hasVoiceWork {
            audioManager.closeAudioPlayer()
        }
    }

    func openRealtimeVoiceOverlay() {
        guard !voiceOverlayVM.isPresented else { return }
        if hasOtherActivityForVoiceModeStart {
            activeAlert = .startVoiceModeInterrupt
            return
        }
        startRealtimeVoiceOverlay()
    }

    func startRealtimeVoiceOverlay() {
        guard !voiceOverlayVM.isPresented else { return }
        guard viewModel.ensureModelReadyForSending() else { return }
        AppHaptics.trigger(.selection)
        resetResponseHaptics()
        voiceOverlayVM.presentSession(chatSession: viewModel) { text, imageAttachments in
            _ = performRealtimeVoiceSend(text, imageAttachments: imageAttachments)
        }
    }
}
#endif
