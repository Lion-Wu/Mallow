//
//  TTSPresetApplyService.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import Foundation

struct TTSPresetApplyRequest: Equatable, Sendable {
    let serverAddress: String
    let gptWeightsPath: String
    let sovitsWeightsPath: String
}

struct TTSPresetApplyRetryStatus: Equatable, Sendable {
    let retryAttempt: Int
    let lastErrorDescription: String

    init(nextAttempt: Int, errorDescription: String) {
        self.retryAttempt = max(1, nextAttempt - 1)
        self.lastErrorDescription = errorDescription
    }
}

enum TTSPresetApplyStage: Equatable, Sendable {
    case gptWeights
    case sovitsWeights

    var endpointPath: String {
        switch self {
        case .gptWeights:
            return "/set_gpt_weights"
        case .sovitsWeights:
            return "/set_sovits_weights"
        }
    }

    func weightsPath(from request: TTSPresetApplyRequest) -> String {
        switch self {
        case .gptWeights:
            return request.gptWeightsPath
        case .sovitsWeights:
            return request.sovitsWeightsPath
        }
    }
}

enum TTSPresetApplyError: LocalizedError, Sendable {
    case invalidServerAddress(stage: TTSPresetApplyStage)
    case requestFailed(stage: TTSPresetApplyStage, statusCode: Int?, errorDescription: String)

    var settingsMessage: String {
        switch self {
        case .invalidServerAddress(.gptWeights):
            return NSLocalizedString(
                "PRESET_GPT_INVALID_SERVER_ADDRESS", value: "Invalid server address for GPT weights",
                comment: "Shown when the GPT weights endpoint cannot be constructed"
            )
        case .invalidServerAddress(.sovitsWeights):
            return NSLocalizedString(
                "PRESET_SOVITS_INVALID_SERVER_ADDRESS", value: "Invalid server address for SoVITS weights",
                comment: "Shown when the SoVITS weights endpoint cannot be constructed"
            )
        case let .requestFailed(.gptWeights, statusCode?, _):
            return String(
                format: NSLocalizedString(
                    "PRESET_GPT_WEIGHTS_HTTP_ERROR", value: "Couldn’t set GPT weights (HTTP %d)",
                    comment: "Shown when setting GPT weights fails with an HTTP status."
                ),
                statusCode
            )
        case let .requestFailed(.sovitsWeights, statusCode?, _):
            return String(
                format: NSLocalizedString(
                    "PRESET_SOVITS_WEIGHTS_HTTP_ERROR", value: "Couldn’t set SoVITS weights (HTTP %d)",
                    comment: "Shown when setting SoVITS weights fails with an HTTP status."
                ),
                statusCode
            )
        case let .requestFailed(.gptWeights, nil, errorDescription):
            return String(
                format: NSLocalizedString(
                    "PRESET_GPT_WEIGHTS_ERROR", value: "Couldn’t set GPT weights: %@",
                    comment: "Shown when setting GPT weights fails with an error."
                ),
                errorDescription
            )
        case let .requestFailed(.sovitsWeights, nil, errorDescription):
            return String(
                format: NSLocalizedString(
                    "PRESET_SOVITS_WEIGHTS_ERROR", value: "Couldn’t set SoVITS weights: %@",
                    comment: "Shown when setting SoVITS weights fails with an error."
                ),
                errorDescription
            )
        }
    }

    var errorDescription: String? {
        settingsMessage
    }
}

struct TTSPresetApplyService: Sendable {
    typealias RetryStateHandler = @Sendable (TTSPresetApplyRetryStatus?) async -> Void
    typealias ConnectionReporter = @Sendable (ServerConnectionObservation) async -> Void

    static let defaultRetryPolicy = NetworkRetryPolicy(
        maxAttempts: 4,
        baseDelay: 0.5,
        maxDelay: 4.0,
        backoffFactor: 1.6,
        jitterRatio: 0.2
    )

    let retryPolicy: NetworkRetryPolicy

    init(retryPolicy: NetworkRetryPolicy = Self.defaultRetryPolicy) {
        self.retryPolicy = retryPolicy
    }

    static func endpointURL(
        serverAddress: String,
        endpointPath: String,
        weightsPath: String
    ) -> URL? {
        let raw = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let normalized = raw.contains("://") ? raw : "http://\(raw)"
        let base = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var comps = URLComponents(string: base + endpointPath)
        comps?.queryItems = [URLQueryItem(name: "weights_path", value: weightsPath)]
        return comps?.url
    }

    func endpointURL(for request: TTSPresetApplyRequest, stage: TTSPresetApplyStage) -> URL? {
        Self.endpointURL(
            serverAddress: request.serverAddress,
            endpointPath: stage.endpointPath,
            weightsPath: stage.weightsPath(from: request)
        )
    }

    func apply(
        _ request: TTSPresetApplyRequest,
        connectionReporter: ConnectionReporter? = nil,
        onRetryStateChange: RetryStateHandler? = nil
    ) async throws {
        try await applyStage(.gptWeights, request: request, connectionReporter: connectionReporter, onRetryStateChange: onRetryStateChange)
        try await applyStage(.sovitsWeights, request: request, connectionReporter: connectionReporter, onRetryStateChange: onRetryStateChange)
    }

    private func applyStage(
        _ stage: TTSPresetApplyStage,
        request: TTSPresetApplyRequest,
        connectionReporter: ConnectionReporter?,
        onRetryStateChange: RetryStateHandler?
    ) async throws {
        guard let url = endpointURL(for: request, stage: stage) else {
            throw TTSPresetApplyError.invalidServerAddress(stage: stage)
        }

        do {
            _ = try await fetchWithRetry(
                url, baseURL: request.serverAddress,
                connectionReporter: connectionReporter, onRetryStateChange: onRetryStateChange
            )
            await onRetryStateChange?(nil)
        } catch let statusError as HTTPStatusError {
            throw TTSPresetApplyError.requestFailed(
                stage: stage,
                statusCode: statusError.statusCode,
                errorDescription: statusError.localizedDescription
            )
        } catch {
            throw TTSPresetApplyError.requestFailed(
                stage: stage,
                statusCode: nil,
                errorDescription: error.localizedDescription
            )
        }
    }

    private func fetchWithRetry(
        _ url: URL,
        baseURL: String,
        connectionReporter: ConnectionReporter?,
        onRetryStateChange: RetryStateHandler?
    ) async throws -> Data {
        try await NetworkRetry.run(
            policy: retryPolicy,
            onRetry: { nextAttempt, _, error in
                await onRetryStateChange?(TTSPresetApplyRetryStatus(
                    nextAttempt: nextAttempt,
                    errorDescription: error.localizedDescription
                ))
            },
            operation: {
                let request = URLRequest(
                    url: url,
                    timeoutInterval: NetworkRequestTimeouts.standardResponse
                )
                let data: Data
                let resp: URLResponse
                do {
                    (data, resp) = try await NetworkSessions.standard.data(for: request)
                } catch {
                    if let error = error as? URLError {
                        await connectionReporter?(ServerConnectionObservation(baseURL: baseURL, errorCode: error.code))
                    }
                    throw error
                }
                if resp is HTTPURLResponse {
                    await connectionReporter?(ServerConnectionObservation(baseURL: baseURL))
                }
                if let http = resp as? HTTPURLResponse,
                   !(200...299).contains(http.statusCode) {
                    let preview = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let snippet = preview.isEmpty ? nil : String(preview.prefix(180))
                    throw HTTPStatusError(statusCode: http.statusCode, bodyPreview: snippet)
                }
                return data
            }
        )
    }
}
