//
//  SettingsModelCatalogController.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

struct SettingsModelCatalogState {
    static let empty = SettingsModelCatalogState()

    var availableModels: [String] = []
    var isLoadingModels = false
    var isRetryingModels = false
    var modelRetryAttempt = 0
    var modelRetryLastError: String? = nil
    var chatServerErrorMessage: String? = nil
    var lastFetchedModelMetadata: [ModelInfo] = []
    var lastModelFetchEndpoint: ChatAPIEndpointCandidate? = nil

    static func loading(from current: SettingsModelCatalogState) -> SettingsModelCatalogState {
        var next = current
        next.clearRetry()
        next.isLoadingModels = true
        next.chatServerErrorMessage = nil
        return next
    }

    static func validationFailure(
        from current: SettingsModelCatalogState,
        message: String
    ) -> SettingsModelCatalogState {
        var next = current
        next.clearRetry()
        next.isLoadingModels = false
        next.chatServerErrorMessage = message
        return next
    }

    static func retrying(
        from current: SettingsModelCatalogState,
        candidate: ChatAPIEndpointCandidate,
        nextAttempt: Int,
        error: Error
    ) -> SettingsModelCatalogState {
        var next = current
        next.isRetryingModels = true
        next.modelRetryAttempt = max(1, nextAttempt - 1)
        next.modelRetryLastError = "\(candidate.provider.displayName): \(error.localizedDescription)"
        return next
    }

    static func detected(
        from current: SettingsModelCatalogState,
        result: ModelCatalogFetchResult
    ) -> SettingsModelCatalogState {
        var next = current
        next.clearRetry()
        next.isLoadingModels = false
        next.availableModels = result.modelIDs
        next.lastFetchedModelMetadata = result.models
        next.lastModelFetchEndpoint = result.endpoint
        next.chatServerErrorMessage = result.models.isEmpty
            ? String(
                format: NSLocalizedString(
                    "MODEL_LIST_EMPTY_RESPONSE", value: "No models returned from %@",
                    comment: "Shown when a provider endpoint responds successfully but with an empty models list"
                ),
                result.endpoint.provider.displayName
            )
            : nil
        return next
    }

    static func failure(
        from current: SettingsModelCatalogState,
        error: Error
    ) -> SettingsModelCatalogState {
        let underlyingError = (error as? ModelCatalogFetchError)?.lastError ?? error
        let message: String
        if let statusError = underlyingError as? HTTPStatusError {
            message = String(
                format: NSLocalizedString(
                    "CHAT_SERVER_HTTP_ERROR", value: "Text server responded with status %d.",
                    comment: "Displayed when the chat server returns an error"
                ),
                statusError.statusCode
            )
        } else {
            message = String(
                format: NSLocalizedString("NETWORK_REQUEST_FAILED_DETAIL", value: "Request failed: %@", comment: "Model list request failed"),
                underlyingError.localizedDescription
            )
        }
        return validationFailure(from: current, message: message)
    }

    private mutating func clearRetry() {
        isRetryingModels = false
        modelRetryAttempt = 0
        modelRetryLastError = nil
    }
}

struct SettingsModelCatalogRequest {
    var apiURL: String
    var apiKey: String
    var formatPreference: ChatAPIFormatPreference
    var detectedProvider: ChatProvider?
    var detectedStyle: ChatRequestStyle? = nil
}

@MainActor
final class SettingsModelCatalogController {
    var connectionReporter: @MainActor (ServerConnectionObservation) -> Void = { _ in }
    private let modelCatalogFetchCoordinator: ModelCatalogFetchCoordinator
    private let noticePublisher: AppErrorCenter?
    private var activeRequestID = UUID()
    private(set) var requestedCatalog: ChatModelCatalogReadiness?
    private var task: Task<Void, Never>?
    private var modelWaitNoticeTask: Task<Void, Never>?

    init(
        modelCatalogFetchCoordinator: ModelCatalogFetchCoordinator = ModelCatalogFetchCoordinator(),
        noticePublisher: AppErrorCenter? = nil
    ) {
        self.modelCatalogFetchCoordinator = modelCatalogFetchCoordinator
        self.noticePublisher = noticePublisher
    }

    func cancel() {
        activeRequestID = UUID()
        task?.cancel()
        task = nil
        modelWaitNoticeTask?.cancel()
        modelWaitNoticeTask = nil
        requestedCatalog = nil
        noticePublisher?.clear(category: .modelCatalog)
    }

    func fetch(
        request: SettingsModelCatalogRequest,
        currentState: SettingsModelCatalogState,
        applyState: @escaping @MainActor (SettingsModelCatalogState) -> Void,
        applyDetection: @escaping @MainActor (ModelCatalogFetchResult) -> Void
    ) {
        requestedCatalog = ChatModelCatalogReadiness(
            apiURL: request.apiURL,
            apiKey: request.apiKey,
            formatPreference: request.formatPreference,
            modelIDs: []
        )
        let requestID = UUID()
        activeRequestID = requestID
        task?.cancel()
        modelWaitNoticeTask?.cancel()
        noticePublisher?.clear(category: .modelCatalog)
        modelWaitNoticeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(NetworkRequestTimeouts.connection))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, self.activeRequestID == requestID else { return }
            self.noticePublisher?.publishCritical(
                title: NSLocalizedString("CHAT_SEND_UNAVAILABLE", value: "Unable to Send Messages", comment: "Model catalog unavailable notice title"),
                message: NSLocalizedString(
                    "MODEL_LIST_NOT_LOADED", value: "Models have not been loaded. You cannot send messages until models are available. Check the server connection and refresh the model list in Settings.",
                    comment: "Shown when no model catalog is available after the server connection timeout"
                ),
                category: .modelCatalog
            )
        }

        let loadingState = SettingsModelCatalogState.loading(from: currentState)
        applyState(loadingState)

        let apiURL = request.apiURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiURL.isEmpty else {
            applyState(SettingsModelCatalogState.validationFailure(
                from: loadingState,
                message: NSLocalizedString(
                    "NETWORK_SERVER_URL_INVALID", value: "Server URL is empty or invalid.",
                    comment: "Shown when the model list URL is missing"
                )
            ))
            return
        }

        let endpointCandidates = modelCatalogFetchCoordinator.modelDetectionCandidates(
            for: apiURL,
            formatPreference: request.formatPreference,
            detectedProvider: request.detectedProvider,
            detectedStyle: request.detectedStyle
        )
        guard !endpointCandidates.isEmpty else {
            applyState(SettingsModelCatalogState.validationFailure(
                from: loadingState,
                message: NSLocalizedString(
                    "NETWORK_INVALID_SERVER_URL", value: "Invalid Server URL",
                    comment: "Shown when the model list URL cannot be parsed"
                )
            ))
            return
        }

        task = Task { [weak self, requestID, endpointCandidates, apiURL, request, loadingState] in
            guard let self else { return }
            do {
                let result = try await self.modelCatalogFetchCoordinator.fetchFirstAvailableCatalog(
                    from: endpointCandidates,
                    apiKey: request.apiKey,
                    initialRetryPolicy: ModelCatalogFetchCoordinator.retryPolicy,
                    probeRetryPolicy: ModelCatalogFetchCoordinator.retryPolicy,
                    onCandidateStart: { [weak self, requestID, loadingState] in
                        await MainActor.run {
                            guard let self, self.activeRequestID == requestID else { return }
                            applyState(loadingState)
                        }
                    },
                    onConnectionResult: { [weak self, requestID] errorCode in
                        let observation = ServerConnectionObservation(baseURL: apiURL, errorCode: errorCode)
                        await MainActor.run {
                            guard let self, self.activeRequestID == requestID else { return }
                            self.connectionReporter(observation)
                        }
                    },
                    onRetry: { [weak self, requestID, loadingState] candidate, nextAttempt, _, error in
                        await MainActor.run {
                            guard let self, self.activeRequestID == requestID else { return }
                            applyState(SettingsModelCatalogState.retrying(
                                from: loadingState,
                                candidate: candidate,
                                nextAttempt: nextAttempt,
                                error: error
                            ))
                        }
                    }
                )

                guard activeRequestID == requestID else { return }
                applyState(SettingsModelCatalogState.detected(from: loadingState, result: result))
                applyDetection(result)
                if !result.modelIDs.isEmpty {
                    modelWaitNoticeTask?.cancel()
                    modelWaitNoticeTask = nil
                    noticePublisher?.clear(category: .modelCatalog)
                }
            } catch {
                guard activeRequestID == requestID else { return }
                applyState(SettingsModelCatalogState.failure(from: loadingState, error: error))
            }
        }
    }

    deinit {
        modelWaitNoticeTask?.cancel()
    }
}
