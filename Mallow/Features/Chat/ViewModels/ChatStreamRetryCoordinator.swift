//
//  ChatStreamRetryCoordinator.swift
//  Mallow
//
//  Created by Codex on 2026.06.13.
//

import Foundation

struct ChatStreamRetryState: Equatable, Sendable {
    var isRetrying: Bool
    var retryAttempt: Int
    var retryLastError: String?

    init(
        isRetrying: Bool = false,
        retryAttempt: Int = 0,
        retryLastError: String? = nil
    ) {
        self.isRetrying = isRetrying
        self.retryAttempt = retryAttempt
        self.retryLastError = retryLastError
    }
}

struct ChatStreamRetryPlan: Equatable, Sendable {
    let state: ChatStreamRetryState
    let delay: TimeInterval
}

@MainActor
final class ChatStreamRetryCoordinator {
    var onStateChange: ((ChatStreamRetryState) -> Void)?

    let retryPolicy: NetworkRetryPolicy
    private(set) var state: ChatStreamRetryState
    private var retryTask: Task<Void, Never>?

    init(
        retryPolicy: NetworkRetryPolicy = NetworkRetryPolicy(
            // NetworkRetryPolicy counts the initial request, so 4 means 3 automatic retries.
            maxAttempts: 4,
            baseDelay: 0.8,
            maxDelay: 18.0,
            backoffFactor: 1.6,
            jitterRatio: 0.2
        ),
        state: ChatStreamRetryState = ChatStreamRetryState()
    ) {
        self.retryPolicy = retryPolicy
        self.state = state
    }

    deinit {
        retryTask?.cancel()
    }

    func publishCurrentState() {
        onStateChange?(state)
    }

    func shouldAutoRetry(after error: Error) -> Bool {
        guard retryPolicy.shouldContinue(afterAttempt: state.retryAttempt + 1) else { return false }
        if NetworkRetryability.isCancellation(error) { return false }
        if let err = error as? ChatNetworkError {
            switch err {
            case .invalidURL, .invalidRequestHistory, .unsupportedImageInput, .modelInformationUnavailable, .emptyResponse:
                return false
            case .timeout:
                return true
            case .serverError(let statusCode, _):
                guard let statusCode else { return false }
                return NetworkRetryability.shouldRetry(HTTPStatusError(statusCode: statusCode, bodyPreview: nil))
            }
        }
        return NetworkRetryability.shouldRetry(error)
    }

    func planRetry(after error: Error, errorText: String) -> ChatStreamRetryPlan {
        let retryAttempt = max(0, state.retryAttempt) + 1
        let nextState = ChatStreamRetryState(
            isRetrying: true,
            retryAttempt: retryAttempt,
            retryLastError: errorText.isEmpty ? error.localizedDescription : errorText
        )
        applyState(nextState)
        return ChatStreamRetryPlan(
            state: nextState,
            delay: retryPolicy.delay(forRetryCount: retryAttempt)
        )
    }

    func scheduleRetry(after delay: TimeInterval, retryAction: @escaping @MainActor () -> Void) {
        cancelScheduledRetry()
        retryTask = Task { @MainActor in
            await NetworkRetry.sleep(seconds: delay)
            guard !Task.isCancelled else { return }
            retryAction()
        }
    }

    func cancelScheduledRetry() {
        retryTask?.cancel()
        retryTask = nil
    }

    func clearStateAfterProgressIfNeeded() {
        guard state.isRetrying else { return }
        applyState(ChatStreamRetryState(
            isRetrying: false,
            retryAttempt: state.retryAttempt,
            retryLastError: nil
        ))
    }

    func reset() {
        cancelScheduledRetry()
        applyState(ChatStreamRetryState())
    }

    private func applyState(_ newState: ChatStreamRetryState) {
        guard newState != state else { return }
        state = newState
        onStateChange?(newState)
    }
}
