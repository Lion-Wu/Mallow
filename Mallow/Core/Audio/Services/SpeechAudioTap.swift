//
//  SpeechAudioTap.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

#if os(iOS) || os(macOS) || os(visionOS)

import AVFoundation
import Foundation
import Speech

/// Feeds audio buffers into the recognition request and reports speech activity.
final class SpeechAudioTap: @unchecked Sendable {
    private let requestLock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private let motionAudioSource: VoiceMicrophoneAudioSource
    private var speechActive = false
    // Linear amplitude with hysteresis to avoid repeated resets in background noise.
    private let speechThreshold: Float = 0.006
    private let silenceThreshold: Float = 0.003
    var speechActivityHandler: (@Sendable (Bool) -> Void)?

    init(
        request: SFSpeechAudioBufferRecognitionRequest,
        motionAudioSource: VoiceMicrophoneAudioSource
    ) {
        self.request = request
        self.motionAudioSource = motionAudioSource
    }

    func replaceRecognitionRequest(
        _ request: SFSpeechAudioBufferRecognitionRequest?
    ) {
        requestLock.lock()
        self.request = request
        requestLock.unlock()
    }

    func handle(buffer: AVAudioPCMBuffer) {
        let rms = motionAudioSource.append(buffer)

        requestLock.lock()
        request?.append(buffer)
        // Preserve every active sample for the recognizer's duration and sample count.
        // During silence only the transition needs to cross the actor boundary.
        let isSpeaking = rms >= speechThreshold
        let becameSilent = speechActive && rms < silenceThreshold
        if isSpeaking || becameSilent { speechActive = isSpeaking }
        requestLock.unlock()

        if isSpeaking || becameSilent { speechActivityHandler?(isSpeaking) }
    }
}

#endif
