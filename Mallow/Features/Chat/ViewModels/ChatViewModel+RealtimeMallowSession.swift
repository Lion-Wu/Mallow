//
//  ChatViewModel+RealtimeMallowSession.swift
//  Mallow
//
//  Created by OpenAI Codex on 2026/06/13.
//

import Combine
import Foundation

extension ChatViewModel: RealtimeMallowSession {
    var supportsRealtimeVoiceImageInput: Bool {
        currentModelSupportsImageInput()
    }

    var isRealtimeMallowLoading: Bool {
        isLoading || isToolContinuationLoading
    }

    var isRealtimeMallowPriming: Bool {
        isPriming
    }

    var realtimeVoiceAssistantSnapshot: RealtimeVoiceAssistantSnapshot? {
        makeRealtimeVoiceAssistantSnapshot()
    }

    private func makeRealtimeVoiceAssistantSnapshot(
        messageID: UUID? = nil,
        contentFingerprint: ContentFingerprint? = nil
    ) -> RealtimeVoiceAssistantSnapshot? {
        let messages = orderedMessagesCached()
        guard let message = messages.last, !message.isUser else { return nil }
        if let messageID, message.id != messageID { return nil }
        let placements = realtimeVoiceToolActivityPlacements(for: message)
        return RealtimeVoiceAssistantSnapshot(
            messageID: message.id,
            contentFingerprint: contentFingerprint ?? ContentFingerprint.make(message.renderFingerprintSource),
            toolActivities: placements.map(\.activity),
            toolActivityPlacements: placements,
            isStreaming: isLoading && message.isActive
        )
    }

    var realtimeVoiceLoadingStatePublisher: AnyPublisher<Bool, Never> {
        Publishers.CombineLatest3(
            $isLoading.removeDuplicates(),
            $isPriming.removeDuplicates(),
            $isToolContinuationLoading.removeDuplicates()
        )
        .map { $0 || $1 || $2 }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }

    var realtimeVoiceRequestFailurePublisher: AnyPublisher<ChatRequestFailure, Never> {
        requestDidFail.eraseToAnyPublisher()
    }

    var realtimeVoiceContentProgressPublisher: AnyPublisher<RealtimeVoiceAssistantSnapshot, Never> {
        messageContentDidChange
            .compactMap { [weak self] update in
                self?.makeRealtimeVoiceAssistantSnapshot(
                    messageID: update.messageID,
                    contentFingerprint: update.fingerprint
                )
            }
            .eraseToAnyPublisher()
    }

    var realtimeVoiceRetryStatusPublisher: AnyPublisher<RealtimeVoiceTextRetryStatus, Never> {
        Publishers.CombineLatest3(
            $isRetrying.removeDuplicates(),
            $retryAttempt.removeDuplicates(),
            $retryLastError.removeDuplicates()
        )
        .map { isRetrying, attempt, lastError in
            RealtimeVoiceTextRetryStatus(
                isRetrying: isRetrying,
                attempt: attempt,
                lastError: lastError
            )
        }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }

    var realtimeVoiceLongWaitNoticePublisher: AnyPublisher<ChatStreamLongWaitNotice?, Never> {
        $longWaitNotice.removeDuplicates().eraseToAnyPublisher()
    }

    func cancelRealtimeVoiceRequest() {
        cancelCurrentRequest()
    }

    func retryRealtimeVoiceLongWaitingText() -> Bool {
        retryLongWaitingStream()
    }

    func retryRealtimeVoiceFailedText() -> Bool {
        retryInterruptedAssistantStreamAfterFailure()
    }

    func resolveRealtimeVoiceToolAuthorization(requestID: String, allowed: Bool) {
        resolveToolAuthorization(requestID: requestID, allowed: allowed)
    }

    private func realtimeVoiceToolActivityPlacements(for message: ChatMessage) -> [ChatToolActivityPlacement] {
        var merged = message.toolActivityPlacements
        for placement in messageToolActivityPlacements[message.id] ?? [] {
            merged.upsert(placement)
        }
        return merged
    }
}
