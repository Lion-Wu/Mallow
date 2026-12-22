//
//  AudioPlayback.swift
//  Mallow
//
//  Created by Lion Wu on 2025/9/21.
//

import Foundation
import AVFoundation

@MainActor
extension GlobalAudioManager {
    // MARK: - Segment Time Helpers
    func findSegmentIndex(for time: TimeInterval) -> Int {
        TTSPlaybackState.findSegmentIndex(for: time, in: chunkDurations)
    }

    func startTime(forSegment idx: Int) -> TimeInterval {
        TTSPlaybackState.startTime(forSegment: idx, in: chunkDurations)
    }

    func playbackFinished() -> Bool {
        playbackFinished(at: currentTime)
    }

    func playbackFinished(at playbackTime: TimeInterval) -> Bool {
        guard !isRealtimeMode || realtimeFinalized else { return false }
        let allLoaded = audioChunks.allSatisfy { $0 != nil }
        if !isRealtimeMode,
           !audioChunks.isEmpty,
           allLoaded,
           totalDuration <= endEpsilon,
           currentChunkIndex >= textSegments.count {
            return true
        }
        return totalDuration > 0 &&
            allLoaded &&
            playbackTime >= max(0, totalDuration - endEpsilon)
    }

    func recalcTotalDuration() {
        totalDuration = chunkDurations.reduce(0) { $0 + max(0, $1) }
    }

    func enterBufferingState(
        playbackRequested: Bool,
        stopTimer: Bool = true,
        updateAudioPlaying: Bool = true,
        updateLoadingAlways: Bool = false
    ) {
        isPlaybackRequested = playbackRequested
        isBuffering = playbackRequested
        if updateAudioPlaying { isAudioPlaying = false }
        if stopTimer { stopAudioTimer() }
        startStallWatchdog()
        if updateLoadingAlways || isRealtimeMode {
            isLoading = playbackRequested
        }
    }

    // MARK: - Finish
    func finishPlayback() {
        currentPlayingIndex = max(0, audioChunks.count - 1)
        currentTime = max(currentTime, totalDuration)
        isPlaybackRequested = false
        isAudioPlaying = false
        isBuffering = false
        isSeeking = false
        seekTime = nil

        cancelPlaybackPreparation()
        audioPlayer?.stop()
        audioPlayer = nil

        stopAudioTimer()
        stopStallWatchdog()
        deactivateSystemPlaybackSession()
    }

    // MARK: - Prepare/Play
    func cancelPlaybackPreparation() {
        playbackPreparationTask?.cancel()
        playbackPreparationTask = nil
        nextPlaybackPreparationTask?.cancel()
        nextPlaybackPreparationTask = nil
        nextAudioPlayer?.stop()
        nextAudioPlayer = nil
    }

    func prepareNextAudioChunk(at index: Int) {
        nextPlaybackPreparationTask?.cancel()
        nextPlaybackPreparationTask = nil
        guard index == currentPlayingIndex + 1,
              let data = audioChunk(at: index) else { return }
        let generationID = currentGenerationID
        let activation = playbackSessionTask
        nextPlaybackPreparationTask = Task { [weak self] in
            guard await activation?.value == true,
                  let self, !Task.isCancelled,
                  self.currentGenerationID == generationID else { return }
            do {
                let player = try await self.playbackWorker.preparePlayer(data: data)
                guard !Task.isCancelled, self.currentGenerationID == generationID,
                      index == self.currentPlayingIndex + 1 else { return }
                player.delegate = self
                self.nextAudioPlayer = player
                self.nextPlaybackPreparationTask = nil
            } catch {
                // Prefetch is optional. The current segment reports preparation
                // failures through the normal playback path when it is requested.
                guard !Task.isCancelled, self.currentGenerationID == generationID else { return }
                self.nextPlaybackPreparationTask = nil
            }
        }
    }

    func playAudioChunk(at index: Int, fromTime t: TimeInterval? = nil, shouldPlay: Bool = true) {
        cancelPlaybackPreparation()
        guard index >= 0, index < audioChunks.count else {
            if !shouldPlay { isPlaybackRequested = false }
            isBuffering = false
            return
        }
        guard let data = audioChunk(at: index) else {
            enterBufferingState(playbackRequested: shouldPlay)
            return
        }
        guard !playbackFinished() else {
            finishPlayback()
            return
        }

        audioPlayer?.stop()
        audioPlayer = nil
        currentPlayingIndex = index
        enterBufferingState(playbackRequested: shouldPlay, updateLoadingAlways: true)

        let generationID = currentGenerationID
        let activation = activateSystemPlaybackSession()
        playbackPreparationTask = Task { [weak self] in
            let activated = await activation.value
            guard let self, !Task.isCancelled,
                  self.currentGenerationID == generationID else { return }
            guard activated else {
                self.playbackPreparationTask = nil
                return
            }
            do {
                let player = try await self.playbackWorker.preparePlayer(data: data)
                guard !Task.isCancelled, self.currentGenerationID == generationID else { return }
                self.playbackPreparationTask = nil
                player.delegate = self
                let segStart = self.startTime(forSegment: index)
                let localTime = min(max(0, (t ?? segStart) - segStart), max(0, player.duration))
                if localTime >= max(0, player.duration - self.endEpsilon),
                   self.playbackFinished(at: segStart + localTime) {
                    self.finishPlayback()
                    return
                }
                player.currentTime = localTime
                self.audioPlayer = player
                self.isSeeking = false
                self.isBuffering = false
                self.isLoading = false

                if shouldPlay && self.isPlaybackRequested {
                    guard player.play() else {
                        self.isBuffering = true
                        self.isAudioPlaying = false
                        if self.isRealtimeMode { self.isLoading = true }
                        return
                    }
                    self.lastObservedPlaybackTime = player.currentTime
                    self.lastProgressTimestamp = Date()
                    self.startAudioTimer()
                    self.startStallWatchdog()
                    self.isAudioPlaying = true
                }
                self.prepareNextAudioChunk(at: index + 1)
            } catch {
                guard !Task.isCancelled, self.currentGenerationID == generationID else { return }
                self.playbackPreparationTask = nil
                let message = String(format: NSLocalizedString("AUDIO_ERROR_PLAYBACK_START", value: "Failed to start audio playback: %@", comment: "Shown when AVAudioPlayer fails to start"), error.localizedDescription)
                self.surfaceTTSIssue(message, autoDismiss: 12)
                self.isBuffering = self.isPlaybackRequested
                self.isAudioPlaying = false
                self.isLoading = self.isPlaybackRequested
            }
        }
    }
}

/// Prepares each player away from the UI, then transfers its sole ownership to
/// the main actor. No player is accessed concurrently by both actors.
actor AudioPlaybackWorker {
    func preparePlayer(data: Data) throws -> sending AVAudioPlayer {
        try Task.checkCancellation()
        let player = try AVAudioPlayer(data: data)
        guard player.prepareToPlay() else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try Task.checkCancellation()
        return player
    }

    func activateSession() async throws {
        #if os(iOS) || os(visionOS)
        let session = AVAudioSession.sharedInstance()
        let needsConfiguration = session.category != .playback
            || session.mode != .default || !session.categoryOptions.isEmpty
        if needsConfiguration {
            try session.setCategory(.playback, mode: .default, options: [])
        }
        if #available(iOS 27.0, visionOS 27.0, *) {
            guard try await session.activate(options: []) else {
                throw AudioSessionActivationError.rejected
            }
        } else {
            try session.setActive(true, options: [])
        }
        #endif
    }

    func deactivateSession() async throws -> Bool {
        #if os(iOS) || os(visionOS)
        let session = AVAudioSession.sharedInstance()
        if #available(iOS 27.0, visionOS 27.0, *) {
            return try await session.deactivate(options: .notifyOthersOnDeactivation)
        } else {
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
        return true
    }
}

#if os(iOS) || os(visionOS)
enum AudioSessionActivationError: LocalizedError {
    case rejected

    var errorDescription: String? {
        NSLocalizedString(
            "AUDIO_SESSION_NOT_ACTIVATED", value: "The system did not activate the audio session.",
            comment: "Speech recognition audio-session activation error"
        )
    }
}
#endif
