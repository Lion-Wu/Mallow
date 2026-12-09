//
//  SettingsPresetApplyController.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

struct TTSPresetApplyStatus: Equatable {
    var isApplying = false
    var isRetrying = false
    var retryAttempt = 0
    var retryLastError: String?
    var lastError: String?
    var lastAppliedAt: Date?
    var lastSucceeded = false

    static let idle = TTSPresetApplyStatus()

    func starting() -> TTSPresetApplyStatus {
        TTSPresetApplyStatus(isApplying: true)
    }

    func updatingRetry(_ retryStatus: TTSPresetApplyRetryStatus?) -> TTSPresetApplyStatus {
        var next = self
        next.isRetrying = retryStatus != nil
        next.retryAttempt = retryStatus?.retryAttempt ?? 0
        next.retryLastError = retryStatus?.lastErrorDescription
        return next
    }

    func recordingFailure(_ message: String, at date: Date) -> TTSPresetApplyStatus {
        var next = updatingRetry(nil)
        next.isApplying = false
        next.lastError = message
        next.lastAppliedAt = date
        next.lastSucceeded = false
        return next
    }

    func recordingSuccess(at date: Date) -> TTSPresetApplyStatus {
        var next = updatingRetry(nil)
        next.isApplying = false
        next.lastError = nil
        next.lastAppliedAt = date
        next.lastSucceeded = true
        return next
    }
}

@MainActor
final class SettingsPresetApplyController {
    var onStatusChange: ((TTSPresetApplyStatus) -> Void)?
    var connectionReporter: @MainActor @Sendable (ServerConnectionObservation) -> Void = { _ in }

    private let presetApplyService: TTSPresetApplyService
    private let now: @Sendable () -> Date
    private(set) var status: TTSPresetApplyStatus
    private var didApplyOnLaunch = false
    private var generation = UUID()
    private var activeTask: Task<Void, Never>?

    init(
        presetApplyService: TTSPresetApplyService = TTSPresetApplyService(),
        initialStatus: TTSPresetApplyStatus = .idle,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.presetApplyService = presetApplyService
        self.status = initialStatus
        self.now = now
    }

    func applyOnLaunchIfNeeded(makeRequest: () -> TTSPresetApplyRequest?) async {
        guard !didApplyOnLaunch else { return }
        didApplyOnLaunch = true
        await apply(makeRequest())
    }

    func apply(_ request: TTSPresetApplyRequest?) async {
        guard let request, activeTask == nil, !status.isApplying else { return }

        let generation = generation
        let task = Task { [weak self] in
            guard !Task.isCancelled, let self else { return }
            self.update(self.status.starting())

            do {
                let report = self.connectionReporter
                try await self.presetApplyService.apply(
                    request,
                    connectionReporter: { await report($0) }
                ) { [weak self] retryStatus in
                    await MainActor.run {
                        guard let self, self.generation == generation else { return }
                        self.update(self.status.updatingRetry(retryStatus))
                    }
                }
            } catch let applyError as TTSPresetApplyError {
                guard self.generation == generation else { return }
                self.update(self.status.recordingFailure(applyError.settingsMessage, at: self.now()))
                return
            } catch {
                guard self.generation == generation else { return }
                self.update(self.status.recordingFailure(error.localizedDescription, at: self.now()))
                return
            }

            guard self.generation == generation else { return }
            self.update(self.status.recordingSuccess(at: self.now()))
        }
        activeTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if self.generation == generation { activeTask = nil }
    }

    func reset() {
        generation = UUID()
        activeTask?.cancel()
        activeTask = nil
        didApplyOnLaunch = false
        update(.idle)
    }

    private func update(_ nextStatus: TTSPresetApplyStatus) {
        status = nextStatus
        onStatusChange?(nextStatus)
    }
}
