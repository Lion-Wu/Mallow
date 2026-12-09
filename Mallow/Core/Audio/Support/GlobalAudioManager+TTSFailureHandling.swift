//
//  GlobalAudioManager+TTSFailureHandling.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

enum TTSFailureDisposition: Equatable {
    case transient
    case content
    case fatal
}

struct TTSRequestIssue: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case longWait
        case failed
    }

    let kind: Kind
    let requestContext: TTSRequestContext
    let message: String

    var segmentIndex: Int {
        requestContext.index
    }
}

@MainActor
extension GlobalAudioManager {
    func handleTTSFailure(
        _ disposition: TTSFailureDisposition,
        context: TTSRequestContext,
        lastErrorMessage: String
    ) {
        if disposition != .fatal,
           scheduleTTSAutoRetry(context: context, lastErrorMessage: lastErrorMessage) {
            return
        }

        clearTTSAutoRetry(for: context.index)
        ttsRequestIssue = TTSRequestIssue(
            kind: .failed,
            requestContext: context,
            message: lastErrorMessage
        )
        _ = parkPlaybackAtTerminalTTSFailureIfNeeded()
        refreshPlaybackLoadState()
    }

    @discardableResult
    private func scheduleTTSAutoRetry(
        context: TTSRequestContext,
        lastErrorMessage: String
    ) -> Bool {
        let index = context.index
        let retryCount = (ttsRetryCounts[index] ?? 0) + 1
        guard ttsRetryPolicy.shouldContinue(afterAttempt: retryCount) else {
            return false
        }

        ttsRetryCounts[index] = max(0, retryCount)
        ttsRetryingIndexes.insert(index)
        let trimmedError = lastErrorMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        syncTTSRetryProgress(lastErrorMessage: trimmedError.isEmpty ? retryLastError : trimmedError)

        let delay = ttsRetryPolicy.delay(forRetryCount: retryCount)

        cancelScheduledTTSAutoRetry(for: index)
        ttsRetryTasks[index] = Task { [weak self] in
            await NetworkRetry.sleep(seconds: delay)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.currentGenerationID == context.generationID else { return }
                if index < self.audioChunks.count, self.audioChunks[index] != nil {
                    self.clearTTSAutoRetry(for: index)
                    return
                }
                self.ttsRetryTasks[index] = nil
                self.sendTTSRequest(
                    for: context.segmentText,
                    index: index,
                    advanceSequenceOnSuccess: context.advanceSequenceOnSuccess,
                    prioritizeIfDeferred: true
                )
            }
        }
        return true
    }

    @discardableResult
    func parkPlaybackAtTerminalTTSFailureIfNeeded() -> Bool {
        guard ttsRequestIssue?.kind == .failed,
              !audioPlaybackSnapshot.hasPlayableAudioRemaining else {
            return false
        }

        isAudioPlaying = false
        isBuffering = false
        if isRealtimeMode {
            isLoading = false
        }
        stopAudioTimer()
        stopStallWatchdog()
        refreshPlaybackLoadState()
        return true
    }

    @discardableResult
    func retryCurrentTTSRequestIssue() -> Bool {
        guard let issue = ttsRequestIssue,
              issue.requestContext.generationID == currentGenerationID else {
            return false
        }
        let context = issue.requestContext
        if issue.kind == .longWait {
            guard let request = activeDataRequests.removeValue(forKey: context.index) else { return false }
            request.cancel()
            inFlightIndexes.remove(context.index)
        }
        guard !inFlightIndexes.contains(context.index),
              ttsRetryTasks[context.index] == nil else {
            return false
        }

        clearTTSAutoRetry(for: context.index)
        ttsRequestIssue = nil
        sendTTSRequest(
            for: context.segmentText,
            index: context.index,
            advanceSequenceOnSuccess: context.advanceSequenceOnSuccess,
            prioritizeIfDeferred: true
        )
        refreshPlaybackLoadState()
        return inFlightIndexes.contains(context.index) || ttsRetryTasks[context.index] != nil
    }

    func cancelScheduledTTSAutoRetry(for index: Int) {
        ttsRetryTasks.removeValue(forKey: index)?.cancel()
    }

    func clearTTSAutoRetry(for index: Int) {
        cancelScheduledTTSAutoRetry(for: index)
        ttsRetryCounts.removeValue(forKey: index)
        ttsRetryingIndexes.remove(index)
        syncTTSRetryProgress(lastErrorMessage: ttsRetryingIndexes.isEmpty ? nil : retryLastError)
    }

    func resetTTSAutoRetryState() {
        ttsRetryCounts.removeAll()
        ttsRetryingIndexes.removeAll()
        syncTTSRetryProgress(lastErrorMessage: nil)
    }

    private func syncTTSRetryProgress(lastErrorMessage: String?) {
        isRetrying = !ttsRetryingIndexes.isEmpty
        retryAttempt = ttsRetryingIndexes.compactMap { ttsRetryCounts[$0] }.max() ?? 0
        retryLastError = lastErrorMessage
    }
}
