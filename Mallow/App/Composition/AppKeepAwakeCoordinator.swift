//
//  AppKeepAwakeCoordinator.swift
//  Mallow
//
//  Created by OpenAI Codex on 2026/06/13.
//

import Combine
import Foundation

#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class AppKeepAwakeCoordinator {
    private var cancellable: AnyCancellable?
    private var keepAwakeActivity: NSObjectProtocol?
    private var isKeepingAwake = false

    init(
        chatSessionsViewModel: ChatSessionsViewModel,
        audioManager: GlobalAudioManager,
        voiceOverlayViewModel: MallowOverlayViewModel
    ) {
        let textActive = chatSessionsViewModel.$hasActiveTextRequests.removeDuplicates()

        let audioActive = Publishers.CombineLatest4(
            audioManager.$isAudioPlaying,
            audioManager.$isLoading,
            audioManager.isBufferingPublisher.removeDuplicates(),
            audioManager.isRetryingPublisher.removeDuplicates()
        )
        .map { $0 || $1 || $2 || $3 }
        .removeDuplicates()

        let voiceActive = Publishers.CombineLatest3(
            voiceOverlayViewModel.$isPresented,
            voiceOverlayViewModel.$state,
            audioManager.$isRealtimeMode
        )
        .map { presented, state, realtime in
            if case .error = state { return realtime }
            return presented || realtime
        }
        .removeDuplicates()

        cancellable = Publishers.CombineLatest3(textActive, audioActive, voiceActive)
            .map { $0 || $1 || $2 }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] active in
                self?.applyKeepAwake(active)
            }
    }

    private func applyKeepAwake(_ active: Bool) {
        guard active != isKeepingAwake else { return }
        isKeepingAwake = active

#if os(macOS)
        if active {
            if keepAwakeActivity == nil {
                keepAwakeActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.idleSystemSleepDisabled, .idleDisplaySleepDisabled],
                    reason: "Mallow active"
                )
            }
        } else if let activity = keepAwakeActivity {
            ProcessInfo.processInfo.endActivity(activity)
            keepAwakeActivity = nil
        }
#elseif canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = active
#endif
    }
}
