//
//  GlobalAudioManager+PlaybackSession.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import AVFoundation
import Foundation
import OSLog

@MainActor
extension GlobalAudioManager {
    // MARK: - Entry (Full-text mode)

    func startProcessing(text: String) {
        guard let configuration = beginPlaybackSession(isRealtime: false) else { return }
        let generationID = currentGenerationID
        let activation = activateSystemPlaybackSession()
        let streamingEnabled = configuration.usesStreamingSegments
        let worker = segmentationWorker

        playbackStartupTask = Task { [weak self] in
            let activated = await activation.value
            guard let self, !Task.isCancelled,
                  self.currentGenerationID == generationID else { return }
            guard activated else {
                self.playbackStartupTask = nil
                return
            }
            let segments: [String]
            if streamingEnabled {
                segments = await worker.splitTextIntoMeaningfulSegments(text)
            } else {
                segments = [text]
            }

            guard !Task.isCancelled, self.currentGenerationID == generationID else { return }
            self.playbackStartupTask = nil
            self.prepareSegmentsForPlayback(segments)
        }
    }

    // MARK: - Realtime Pipeline

    /// Starts a realtime voice stream. Segments are appended later via `appendRealtimeSegment`.
    func startRealtimeStream() {
        guard beginPlaybackSession(isRealtime: true) != nil else { return }
        let generationID = currentGenerationID
        let activation = activateSystemPlaybackSession()
        playbackStartupTask = Task { [weak self] in
            let activated = await activation.value
            guard let self, !Task.isCancelled,
                  self.currentGenerationID == generationID else { return }
            self.playbackStartupTask = nil
            guard activated else { return }
            self.processRealtimeQueueIfNeeded()
            self.concludeRealtimeIfIdle()
        }
    }

    private func beginPlaybackSession(isRealtime: Bool) -> TTSSynthesisConfiguration? {
        let configuration = makeTTSConfiguration(isRealtime: isRealtime)
        isRealtimeMode = isRealtime
        realtimeFinalized = false
        resetPlayer(releasingAudioSession: false)
        currentTTSConfiguration = configuration
        isShowingAudioPlayer = true

        guard let configuration else {
            refreshPlaybackLoadState()
            deactivateSystemPlaybackSession()
            surfaceTTSIssue(invalidTTSConfigurationMessage())
            return nil
        }

        isLoading = true
        isPlaybackRequested = true
        refreshPlaybackLoadState()
        return configuration
    }

    /// Appends a segment to be converted to speech. Realtime mode enqueues the work, while
    /// regular mode sends it immediately.
    func appendRealtimeSegment(_ text: String) {
        guard isRealtimeMode else { return }
        guard currentTTSConfiguration != nil else {
            surfaceTTSIssue(invalidTTSConfigurationMessage())
            return
        }
        let idx = textSegments.count
        textSegments.append(text)
        audioChunks.append(nil)
        audioMotionTimelines.append(nil)
        chunkDurations.append(0)
        refreshPlaybackLoadState()
        enqueueRealtimeIndex(idx)
    }

    /// Marks the realtime stream as complete. Playback ends naturally once all buffers finish.
    func finishRealtimeStream() {
        guard isRealtimeMode else { return }
        realtimeFinalized = true
        refreshPlaybackLoadState()
        concludeRealtimeIfIdle()
    }

    // MARK: - Play/Pause

    func togglePlayback() {
        let playbackRequestedOrActive = isPlaybackRequested || isAudioPlaying

        if !playbackRequestedOrActive && playbackFinished() {
            currentPlayingIndex = 0
            currentTime = 0
        }

        if !playbackRequestedOrActive {
            isPlaybackRequested = true
            if playbackFinished() {
                isPlaybackRequested = false
                isAudioPlaying = false
                return
            }
            if currentPlayingIndex < audioChunks.count {
                playAudioChunk(at: currentPlayingIndex, fromTime: currentTime, shouldPlay: true)
            } else {
                enterBufferingState(playbackRequested: true, stopTimer: false)
            }
        } else {
            isPlaybackRequested = false
            isAudioPlaying = false
            audioPlayer?.pause()
            stopAudioTimer()
            stopStallWatchdog()
            isBuffering = false
            isLoading = false
            outputAudioLevels = .silent
            #if os(iOS) || os(visionOS)
            shouldResumeAfterSystemInterruption = false
            interruptedGenerationID = nil
            #endif
        }
    }

    #if os(iOS) || os(visionOS)
    func handleAudioSessionInterruption(typeValue: UInt?, optionsValue: UInt?) {
        guard let typeValue,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
        switch type {
        case .began:
            let wasActive = isPlaybackRequested || isAudioPlaying || isBuffering
            guard wasActive else { return }
            if isRealtimeMode {
                shouldResumeAfterSystemInterruption = false
                interruptedGenerationID = nil
                resetPlayer(releasingAudioSession: false)
            } else {
                shouldResumeAfterSystemInterruption = true
                interruptedGenerationID = currentGenerationID
                pausePlaybackForSystemEvent()
            }
        case .ended:
            defer {
                shouldResumeAfterSystemInterruption = false
                interruptedGenerationID = nil
            }
            guard shouldResumeAfterSystemInterruption,
                  interruptedGenerationID == currentGenerationID,
                  !isRealtimeMode,
                  let optionsValue,
                  AVAudioSession.InterruptionOptions(rawValue: optionsValue).contains(.shouldResume),
                  !(isPlaybackRequested || isAudioPlaying),
                  !playbackFinished() else { return }
            togglePlayback()
        @unknown default:
            break
        }
    }

    func handleAudioSessionRouteChange(reasonValue: UInt?) {
        guard let reasonValue,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue),
              reason == .oldDeviceUnavailable else { return }
        // Always cancel any pending post-interruption auto-resume when an output
        // route (such as headphones) disconnects, even if playback is already paused
        // during a phone call or system interruption.
        shouldResumeAfterSystemInterruption = false
        interruptedGenerationID = nil
        guard isPlaybackRequested || isAudioPlaying || isBuffering else { return }
        if isRealtimeMode {
            resetPlayer(releasingAudioSession: false)
        } else {
            pausePlaybackForSystemEvent()
        }
    }

    private func pausePlaybackForSystemEvent() {
        isPlaybackRequested = false
        isAudioPlaying = false
        audioPlayer?.pause()
        stopAudioTimer()
        stopStallWatchdog()
        isBuffering = false
        isLoading = false
        outputAudioLevels = .silent
    }
    #endif

    // MARK: - Seek

    func forward15Seconds() {
        seek(to: currentTime + 15, shouldPlay: isPlaybackRequested || isAudioPlaying)
    }

    func backward15Seconds() {
        seek(to: currentTime - 15, shouldPlay: isPlaybackRequested || isAudioPlaying)
    }

    func seek(to time: TimeInterval, shouldPlay: Bool = false) {
        let maxKnown = max(totalDuration, startTime(forSegment: chunkDurations.count))
        guard maxKnown > 0.0005 else { return }

        let newT = max(0, min(time, maxKnown))
        cancelPlaybackPreparation()
        currentTime = newT

        if playbackFinished() {
            currentTime = totalDuration
            finishPlayback()
            return
        }

        let target = findSegmentIndex(for: newT)

        if target != currentPlayingIndex {
            audioPlayer?.stop()
            audioPlayer = nil
            currentPlayingIndex = target
        }

        if audioChunk(at: target) != nil {
            playAudioChunk(at: target, fromTime: newT, shouldPlay: shouldPlay)
        } else {
            isSeeking = true
            seekTime = newT
            enterBufferingState(playbackRequested: shouldPlay, updateAudioPlaying: shouldPlay)
            if target < textSegments.count {
                if isRealtimeMode {
                    enqueueRealtimeIndex(target)
                } else if ttsRequestIssue == nil,
                          !inFlightIndexes.contains(target),
                          ttsRetryTasks[target] == nil {
                    sendTTSRequest(for: textSegments[target], index: target)
                }
            }
        }
    }

    // MARK: - Reset / Close

    func closeAudioPlayer() {
        resetPlayer()
        isShowingAudioPlayer = false
        isLoading = false
        isRealtimeMode = false
        realtimeFinalized = false
    }

    func resetPlayer(releasingAudioSession: Bool = true) {
        // Invalidate every producer before clearing the slots it can write into.
        currentGenerationID = UUID()
        playbackStartupTask?.cancel()
        playbackStartupTask = nil
        cancelPlaybackPreparation()
        activeDataRequests.values.forEach { $0.cancel() }
        activeDataRequests.removeAll()
        ttsRequestIssue = nil
        activeAppleSpeechSessions.values.forEach { $0.cancel() }
        activeAppleSpeechSessions.removeAll()
        inFlightIndexes.removeAll()
        pendingRealtimeIndexes.removeAll()
        ttsRetryTasks.values.forEach { $0.cancel() }
        ttsRetryTasks.removeAll()
        resetTTSAutoRetryState()
        playbackNoticeDismissTask?.cancel()
        playbackNoticeDismissTask = nil
        playbackNoticeMessage = nil
        currentTTSConfiguration = nil

        audioPlayer?.stop()
        audioPlayer = nil

        stopAudioTimer()
        stopStallWatchdog()

        textSegments.removeAll()
        audioChunks.removeAll()
        audioMotionTimelines.removeAll()
        chunkDurations.removeAll()
        totalDuration = 0

        currentChunkIndex = 0
        currentPlayingIndex = 0
        currentTime = 0
        isPlaybackRequested = false
        isAudioPlaying = false
        isBuffering = false
        isSeeking = false
        seekTime = nil
        isPlaybackFullyLoaded = true
        errorMessage = nil
        outputAudioLevels = .silent

        lastObservedPlaybackTime = 0
        lastProgressTimestamp = Date()
        #if os(iOS) || os(visionOS)
        shouldResumeAfterSystemInterruption = false
        interruptedGenerationID = nil
        #endif

        if releasingAudioSession {
            deactivateSystemPlaybackSession()
        }
    }

    private func prepareSegmentsForPlayback(_ segments: [String]) {
        textSegments = segments
        let count = segments.count
        audioChunks = Array(repeating: nil, count: count)
        audioMotionTimelines = Array(repeating: nil, count: count)
        chunkDurations = Array(repeating: 0, count: count)
        totalDuration = 0
        currentChunkIndex = 0
        currentPlayingIndex = 0
        refreshPlaybackLoadState()

        guard !segments.isEmpty else {
            isLoading = false
            isPlaybackRequested = false
            isAudioPlaying = false
            isPlaybackFullyLoaded = true
            deactivateSystemPlaybackSession()
            return
        }
        sendNextSegment()
    }

    /// Session transitions form one ordered chain, including close/restart while
    /// an asynchronous activation is still in progress.
    @discardableResult
    func activateSystemPlaybackSession() -> Task<Bool, Never> {
        let previous = playbackSessionTask
        let generationID = currentGenerationID
        let operation = Task { [weak self] in
            _ = await previous?.value
            guard let self, self.currentGenerationID == generationID else { return false }
            do {
                try await self.playbackWorker.activateSession()
                self.ownsSystemPlaybackSession = true
                return true
            } catch {
                // Cleanup belongs to this operation, before any later session
                // transition can run or hand the session over to recording.
                await self.releaseSystemPlaybackSession()
                guard self.currentGenerationID == generationID else { return false }
                self.currentTTSConfiguration = nil
                self.isRealtimeMode = false
                self.isLoading = false
                self.isPlaybackRequested = false
                self.isAudioPlaying = false
                self.refreshPlaybackLoadState()
                let message = String(
                    format: NSLocalizedString(
                        "AUDIO_SESSION_SETUP_FAILED", value: "Unable to set up audio session: %@",
                        comment: "Shown when the playback audio session cannot be activated"
                    ),
                    error.localizedDescription
                )
                self.surfaceTTSNotice(message, autoDismiss: 12)
                return false
            }
        }
        playbackSessionTask = operation
        return operation
    }

    @discardableResult
    func deactivateSystemPlaybackSession() -> Task<Bool, Never> {
        let previous = playbackSessionTask
        let operation = Task { [weak self] in
            _ = await previous?.value
            await self?.releaseSystemPlaybackSession()
            return false
        }
        playbackSessionTask = operation
        return operation
    }

    private func releaseSystemPlaybackSession() async {
        guard ownsSystemPlaybackSession else { return }
        do {
            guard try await playbackWorker.deactivateSession() else { return }
            ownsSystemPlaybackSession = false
        } catch {
            Logger(
                subsystem: Bundle.main.bundleIdentifier ?? "Mallow",
                category: "AudioSession"
            ).error(
                "Failed to deactivate playback audio session: \(error.localizedDescription, privacy: .public)"
            )
        }
    }
}
