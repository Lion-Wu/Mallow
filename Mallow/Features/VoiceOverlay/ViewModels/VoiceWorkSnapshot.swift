//
//  VoiceWorkSnapshot.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

enum VoiceWorkPresentationPhase: Equatable, Sendable {
    case idle
    case loading
    case speaking
}

struct VoiceWorkSnapshot: Equatable, Sendable {
    static let idle = VoiceWorkSnapshot()

    var isRealtimeMode = false
    var isAudioLoading = false
    var isAudioPlaying = false
    var isPlaybackRequested = false
    var hasAudioRequests = false
    var isChatLoading = false
    var isChatPriming = false
    var isWaitingForToolAuthorization = false

    var hasVoiceWork: Bool {
        isRealtimeMode || hasActiveVoiceWork
    }

    var hasActiveVoiceWork: Bool {
        isPlaybackRequested || isAudioLoading || isAudioPlaying || hasAudioRequests
    }

    var hasNetworkWork: Bool {
        hasAudioRequests || isChatLoading || isChatPriming || isWaitingForToolAuthorization
    }

    var presentationPhase: VoiceWorkPresentationPhase {
        if isAudioPlaying {
            return .speaking
        }
        if isChatLoading || isChatPriming || hasActiveVoiceWork {
            return .loading
        }
        return .idle
    }

    var blocksListeningStart: Bool {
        hasActiveVoiceWork || isChatLoading || isChatPriming
    }

    var blocksAutoResume: Bool {
        hasActiveVoiceWork
    }

    func loadingStallTimeout(defaultTimeout: TimeInterval, activeAudioRequestTimeout: TimeInterval) -> TimeInterval {
        guard !isWaitingForToolAuthorization else { return .infinity }
        return hasAudioRequests ? activeAudioRequestTimeout : defaultTimeout
    }
}

extension VoiceWorkSnapshot {
    init(
        audio: AudioPlaybackSnapshot,
        isChatLoading: Bool,
        isChatPriming: Bool,
        isWaitingForToolAuthorization: Bool = false
    ) {
        self.init(
            isRealtimeMode: audio.isRealtimeMode,
            isAudioLoading: audio.isLoading,
            isAudioPlaying: audio.isAudioPlaying,
            isPlaybackRequested: audio.isPlaybackRequested,
            hasAudioRequests: audio.hasAudioRequests,
            isChatLoading: isChatLoading,
            isChatPriming: isChatPriming,
            isWaitingForToolAuthorization: isWaitingForToolAuthorization
        )
    }
}
