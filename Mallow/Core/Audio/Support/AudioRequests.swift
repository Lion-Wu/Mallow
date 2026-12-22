//
//  AudioRequests.swift
//  Mallow
//
//  Created by Lion Wu on 2025/9/21.
//

import AVFoundation
import Foundation

struct TTSRequestContext: Equatable, Sendable {
    let segmentText: String
    let index: Int
    let generationID: UUID
    let advanceSequenceOnSuccess: Bool
}

@MainActor
extension GlobalAudioManager {

    // MARK: - Configuration
    func makeTTSConfiguration(isRealtime: Bool) -> TTSSynthesisConfiguration? {
        let snapshot = currentTTSSettingsSnapshot()
        if snapshot.provider.usesAppleSpeechSynthesizer {
            let voiceIdentifier: String?
            switch snapshot.provider {
            case .appleSpeech:
                voiceIdentifier = snapshot.appleSpeechVoiceIdentifier
            case .personalVoice:
                guard let selectedVoice = snapshot.personalVoiceIdentifier,
                      !selectedVoice.isEmpty else {
                    return nil
                }
                voiceIdentifier = selectedVoice
            case .gptSoVITS:
                voiceIdentifier = nil
            }
            return TTSSynthesisConfiguration(
                provider: snapshot.provider,
                appleSpeechVoiceIdentifier: voiceIdentifier,
                usesStreamingSegments: snapshot.enableStreaming
            )
        }

        let serverAddress = snapshot.serverAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !serverAddress.isEmpty else { return nil }
        let normalized = serverAddress.contains("://") ? serverAddress : "http://\(serverAddress)"
        guard var comps = URLComponents(string: normalized) else { return nil }
        var path = comps.path
        while path.hasSuffix("/") { path.removeLast() }
        comps.path = path + "/tts"
        guard let url = comps.url else { return nil }

        let splitMethod = (isRealtime || snapshot.enableStreaming) ? "cut0" : snapshot.autoSplit
        return TTSSynthesisConfiguration(
            serverAddress: serverAddress,
            url: url,
            textLanguage: snapshot.textLanguage,
            referenceAudioPath: snapshot.referenceAudioPath,
            promptText: snapshot.promptText,
            promptLanguage: snapshot.promptLanguage,
            textSplitMethod: splitMethod,
            mediaType: mediaType,
            usesStreamingSegments: snapshot.enableStreaming
        )
    }

    func invalidTTSConfigurationMessage() -> String {
        let snapshot = currentTTSSettingsSnapshot()
        if snapshot.provider == .personalVoice {
            return NSLocalizedString(
                "VOICE_PERSONAL_UNAVAILABLE_OR_UNAUTHORIZED", value: "Apple Personal Voice is not authorized or available.",
                comment: "Shown when Apple Personal Voice synthesis cannot start"
            )
        }
        return String(
            format: NSLocalizedString("VOICE_TTS_URL_INVALID", value: "Unable to construct voice server URL from %@", comment: "Shown when the TTS endpoint URL cannot be built"),
            snapshot.serverAddress
        )
    }

    // MARK: - Request Queue (used only in full-text mode)
    func sendNextSegment() {
        guard currentChunkIndex < textSegments.count else { return }
        guard !isRealtimeMode else { return } // Realtime mode does not recurse through the queue.
        let idx = currentChunkIndex
        sendTTSRequest(for: textSegments[idx], index: idx, advanceSequenceOnSuccess: true)
    }

    func sendTTSRequest(
        for segmentText: String,
        index: Int,
        advanceSequenceOnSuccess: Bool = false,
        prioritizeIfDeferred: Bool = false
    ) {
        guard !inFlightIndexes.contains(index) else { return }
        if index < audioChunks.count, audioChunks[index] != nil {
            clearTTSAutoRetry(for: index)
            if !isRealtimeMode,
               advanceSequenceOnSuccess,
               index == currentChunkIndex {
                currentChunkIndex = index + 1
                refreshPlaybackLoadState()
                sendNextSegment()
            } else {
                refreshPlaybackLoadState()
                if isRealtimeMode { processRealtimeQueueIfNeeded() }
            }
            return
        }
        if isRealtimeMode, hasActiveRealtimeSynthesisWork() {
            if ttsRetryTasks[index] == nil {
                queueRealtimeIndex(index, atFront: prioritizeIfDeferred)
            } else {
                refreshPlaybackLoadState()
            }
            return
        }
        cancelScheduledTTSAutoRetry(for: index)

        let context = TTSRequestContext(
            segmentText: segmentText,
            index: index,
            generationID: currentGenerationID,
            advanceSequenceOnSuccess: advanceSequenceOnSuccess
        )

        guard let configuration = makeTTSConfiguration(isRealtime: isRealtimeMode) else {
            handleTTSFailure(.fatal, context: context, lastErrorMessage: invalidTTSConfigurationMessage())
            return
        }
        currentTTSConfiguration = configuration
        inFlightIndexes.insert(index)
        refreshPlaybackLoadState()

        if configuration.provider.usesAppleSpeechSynthesizer {
            startAppleSpeechSynthesis(context: context, configuration: configuration)
            return
        }

        let request: URLRequest
        do {
            request = try TTSRequestBuilder.makeRequest(for: segmentText, configuration: configuration)
        } catch {
            inFlightIndexes.remove(index)
            handleTTSFailure(.fatal, context: context, lastErrorMessage: error.localizedDescription)
            refreshPlaybackLoadState()
            concludeRealtimeIfIdle()
            return
        }

        let requestID = UUID()
        let connectionReporter = connectionReporter
        let transport = NetworkDataRequest(
            id: requestID,
            request: request,
            session: ttsSession,
            queue: ttsNetworkQueue,
            onLongWait: { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self,
                          self.activeDataRequests[index]?.id == requestID else { return }
                    self.ttsRequestIssue = TTSRequestIssue(
                        kind: .longWait,
                        requestContext: context,
                        message: NSLocalizedString(
                            "VOICE_LOADING_AUDIO_DELAYED", value: "Connected, but audio is not ready yet. You can keep waiting or retry.",
                            comment: "Non-fatal wait for a complete generated audio segment"
                        )
                    )
                }
            },
            onResponse: { response in
                guard response is HTTPURLResponse else { return }
                connectionReporter(ServerConnectionObservation(baseURL: configuration.serverAddress))
            }
        ) { [weak self] data, resp, error in
            if let error = error as? URLError {
                connectionReporter(ServerConnectionObservation(
                    baseURL: configuration.serverAddress, errorCode: error.code
                ))
            }
            guard let self else { return }
            DispatchQueue.main.async {
                guard self.activeDataRequests[index]?.id == requestID else { return }
                self.activeDataRequests.removeValue(forKey: index)
                guard context.generationID == self.currentGenerationID else { return }
                if self.ttsRequestIssue?.kind == .longWait,
                   self.ttsRequestIssue?.segmentIndex == index {
                    self.ttsRequestIssue = nil
                }

                defer { self.finishInFlightTTSRequest(at: index) }

                if let err = error as NSError? {
                    if err.domain == NSURLErrorDomain && err.code == NSURLErrorCancelled {
                        return
                    }
                    let message = self.formatTTSNetworkError(err, serverAddress: configuration.serverAddress)
                    self.handleTTSFailure(.transient, context: context, lastErrorMessage: message)
                    return
                }

                if let failure = TTSHTTPResponseValidator.failure(for: resp, data: data) {
                    self.handleTTSFailure(failure.disposition, context: context, lastErrorMessage: failure.message)
                    return
                }

                self.acceptSynthesizedAudio(data, context: context)
            }
        }
        activeDataRequests[index] = transport
        transport.start()
    }

    private func startAppleSpeechSynthesis(
        context: TTSRequestContext,
        configuration: TTSSynthesisConfiguration
    ) {
        let requestID = UUID()
        let session = AppleSpeechSynthesisSession.start(
            text: context.segmentText,
            voiceIdentifier: configuration.appleSpeechVoiceIdentifier,
            provider: configuration.provider
        ) { [weak self] result in
            guard let self else { return }
            self.activeAppleSpeechSessions.removeValue(forKey: requestID)
            guard context.generationID == self.currentGenerationID else { return }

            defer { self.finishInFlightTTSRequest(at: context.index) }

            switch result {
            case .success(let data):
                self.acceptSynthesizedAudio(data, context: context)
            case .failure(.cancelled):
                return
            case .failure(let error):
                self.handleTTSFailure(error.disposition, context: context, lastErrorMessage: error.localizedDescription)
            }
        }
        activeAppleSpeechSessions[requestID] = session
    }

    private func finishInFlightTTSRequest(at index: Int) {
        inFlightIndexes.remove(index)
        refreshPlaybackLoadState()
        if isRealtimeMode {
            processRealtimeQueueIfNeeded()
        }
        concludeRealtimeIfIdle()
    }

    private func acceptSynthesizedAudio(_ data: Data, context: TTSRequestContext) {
        let index = context.index
        guard !data.isEmpty else {
            handleTTSFailure(
                .transient,
                context: context,
                lastErrorMessage: NSLocalizedString("AUDIO_ERROR_NO_DATA", value: "No data received", comment: "Shown when the TTS server returns an empty body")
            )
            return
        }

        let duration: TimeInterval
        do {
            duration = max(0, try AVAudioPlayer(data: data).duration)
        } catch {
            handleTTSFailure(
                .content,
                context: context,
                lastErrorMessage: NSLocalizedString("AUDIO_ERROR_UNPLAYABLE", value: "Received audio data could not be played.", comment: "Shown when AVAudioPlayer fails to read TTS audio data")
            )
            return
        }

        clearTTSAutoRetry(for: index)
        if ttsRequestIssue?.segmentIndex == index {
            ttsRequestIssue = nil
        }
        audioChunks[index] = data
        audioMotionTimelines[index] = nil
        chunkDurations[index] = duration
        if isRealtimeMode {
            scheduleAudioMotionTimeline(
                for: data,
                at: index,
                generationID: context.generationID
            )
        }
        recalcTotalDuration()
        refreshPlaybackLoadState()

        if playbackFinished() {
            finishPlayback()
            return
        }

        if index == currentPlayingIndex {
            let resumeTime: TimeInterval? = seekTime ?? (isBuffering ? currentTime : nil)
            playAudioChunk(at: index, fromTime: resumeTime, shouldPlay: isPlaybackRequested)
            seekTime = nil
        }

        if index == currentPlayingIndex + 1 {
            prepareNextAudioChunk(at: index)
        }

        if !isRealtimeMode,
           context.advanceSequenceOnSuccess,
           index == currentChunkIndex {
            currentChunkIndex = index + 1
            refreshPlaybackLoadState()
            sendNextSegment()
        }
    }
}
