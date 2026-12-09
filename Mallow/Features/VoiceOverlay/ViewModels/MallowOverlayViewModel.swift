//
//  MallowOverlayViewModel.swift
//  Mallow
//
//  Created by Lion Wu on 2025/9/21.
//

import Foundation
import Combine
import SwiftUI

enum RealtimeVoiceServiceSource: String, Identifiable, Sendable {
    case text
    case voice

    var id: String { rawValue }
}

enum RealtimeVoiceServiceStatusKind: Equatable, Sendable {
    case longWait
    case retrying(attempt: Int)
    case failed
}

struct RealtimeVoiceServiceStatus: Equatable, Identifiable, Sendable {
    let source: RealtimeVoiceServiceSource
    let kind: RealtimeVoiceServiceStatusKind
    let message: String

    var id: RealtimeVoiceServiceSource { source }
}

@MainActor
final class MallowOverlayViewModel: ObservableObject {

    enum OverlayState: Equatable {
        case connecting
        case listening
        case loading
        case speaking
        case error(String)
    }

    @Published var isPresented: Bool = false
    @Published var state: OverlayState = .listening
    @Published var selectedLanguage: SpeechInputManager.DictationLanguage
    @Published var visionCaptureCoordinator = VoiceVisionCaptureCoordinator() {
        didSet {
            if hasDetectedSpeechForCurrentVisionCapture,
               !visionCaptureCoordinator.state.isPresented || !visionCaptureCoordinator.state.isRecording {
                hasDetectedSpeechForCurrentVisionCapture = false
            }
        }
    }
    @Published var hasDetectedSpeechForCurrentVisionCapture = false
    @Published var realtimeAssistantSnapshot: RealtimeVoiceAssistantSnapshot?
    @Published var textServiceStatus: RealtimeVoiceServiceStatus?
    @Published var voiceServiceStatus: RealtimeVoiceServiceStatus?
    var isSendSuppressed: Bool = false

    var isVisionCapturePresented: Bool { visionCaptureCoordinator.state.isPresented }
    var visionCaptureResetID: UUID { visionCaptureCoordinator.state.resetID }
    var isVisionCaptureSamplingActive: Bool {
        visionCaptureCoordinator.state.isPresented
            && visionCaptureCoordinator.state.isRecording
            && hasDetectedSpeechForCurrentVisionCapture
    }

    var availableLanguages: [SpeechInputManager.DictationLanguage] {
        SpeechInputManager.DictationLanguage.allCases
    }

    var isVisionCaptureAvailable: Bool {
        activeChatSession?.supportsRealtimeVoiceImageInput == true
    }

    let speechInputManager: SpeechInputManager
    let audioManager: GlobalAudioManager
    let errorCenter: AppErrorCenter
    let settingsManager: SettingsManager
    let reachabilityMonitor: ServerReachabilityMonitor
    var cancellables: Set<AnyCancellable> = []
    var sessionCancellables: Set<AnyCancellable> = []
    var onRecognizedFinal: ((String, [ChatImageAttachment]) -> Void)?
    weak var activeChatSession: (any RealtimeMallowSession)?
    var autoResumeEnabled = false
    var recordingStartCoordinator = VoiceRecordingStartCoordinator()
    var isStartingRecording: Bool { recordingStartCoordinator.isStartingRecording }
    let loadingWatchdog = VoiceLoadingWatchdog()
    var connectivityTask: Task<Void, Never>?
    var connectivityAttemptID: UUID?
    let overlayAnimation = Animation.spring(response: 0.4, dampingFraction: 0.85)

    var inputMotionAudioSource: VoiceMicrophoneAudioSource {
        speechInputManager.inputMotionAudioSource
    }

    var outputMotionAudioSource: VoiceAudioLevelStore {
        audioManager.outputMotionAudioSource
    }

    var serviceStatuses: [RealtimeVoiceServiceStatus] {
        [textServiceStatus, voiceServiceStatus].compactMap { $0 }
    }

    var hasTerminalServiceFailure: Bool {
        serviceStatuses.contains { $0.kind == .failed }
    }

    init(
        speechInputManager: SpeechInputManager,
        audioManager: GlobalAudioManager,
        errorCenter: AppErrorCenter,
        settingsManager: SettingsManager,
        reachabilityMonitor: ServerReachabilityMonitor
    ) {
        self.speechInputManager = speechInputManager
        self.audioManager = audioManager
        self.errorCenter = errorCenter
        self.settingsManager = settingsManager
        self.reachabilityMonitor = reachabilityMonitor
        self.selectedLanguage = speechInputManager.currentLanguage
        bindState()
    }

    func presentSession(chatSession: (any RealtimeMallowSession)? = nil, onFinal: @escaping (String, [ChatImageAttachment]) -> Void) {
        activeChatSession = chatSession
        bindSession(chatSession: chatSession)
        onRecognizedFinal = onFinal
        autoResumeEnabled = false
        isSendSuppressed = false
        resetVisionCaptureSamples()
        inputMotionAudioSource.reset()
        outputMotionAudioSource.store(.silent)
        clearTransientPresentationState()
        state = .connecting
        withAnimation(overlayAnimation) {
            isPresented = true
        }
        beginConnectivityPreflight()
    }

    func dismiss() {
        autoResumeEnabled = false
        cancelActiveTasksAndWork()
        withAnimation(overlayAnimation) {
            isPresented = false
        }
        state = .listening
        clearTransientPresentationState()
        dismissVisionCapture()
        inputMotionAudioSource.reset()
        outputMotionAudioSource.store(.silent)
        onRecognizedFinal = nil
        speechInputManager.stopRecording(finalize: false)
        sessionCancellables.removeAll()
        activeChatSession = nil
    }

    func handleCircleTap() {
        guard isPresented else { return }
        if retryPendingServices() { return }

        switch state {
        case .connecting:
            // Don't let a tap bypass the initial connectivity preflight.
            return
        case .listening:
            handleListeningTap()
        case .error:
            attemptReconnect()
        case .loading, .speaking:
            interruptActiveWorkAndRestartListening()
        }
    }

    func handleCircleLongPressBegan() {
        guard isPresented else { return }
        guard state == .listening else { return }
        isSendSuppressed = true
        speechInputManager.setHoldToSpeakActive(true)
        if !speechInputManager.isRecording {
            startListening()
        }
    }

    func handleCircleLongPressEnded() {
        guard isPresented else { return }
        isSendSuppressed = false
        speechInputManager.setHoldToSpeakActive(false)
        if speechInputManager.isRecording {
            speechInputManager.stopRecording(finalize: true)
            return
        }

        // If the user released before the microphone finished starting, cancel the in-flight start
        // so we don't begin recording after the gesture ends.
        if isStartingRecording {
            cancelStartTasks()
            speechInputManager.stopRecording(finalize: true)
        }
    }

    func performHoldToTalkAccessibilityAction() {
        if speechInputManager.isHoldToSpeakActive || isStartingRecording {
            handleCircleLongPressEnded()
        } else {
            handleCircleLongPressBegan()
        }
    }

    func updateLanguage(_ language: SpeechInputManager.DictationLanguage) {
        guard selectedLanguage != language else { return }
        // Defer the publish to avoid mutating @Published properties during view updates.
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.selectedLanguage = language
            self.speechInputManager.currentLanguage = language
            if self.isPresented {
                self.restartListening()
            }
        }
    }

    func refreshRealtimeAssistantSnapshot() {
        realtimeAssistantSnapshot = activeChatSession?.realtimeVoiceAssistantSnapshot
    }

    func resolveRealtimeVoiceToolAuthorization(requestID: String, allowed: Bool) {
        activeChatSession?.resolveRealtimeVoiceToolAuthorization(requestID: requestID, allowed: allowed)
        refreshRealtimeAssistantSnapshot()
    }

    func cancelActiveTasksAndWork(stopRecording: Bool = false) {
        activeChatSession?.cancelRealtimeVoiceRequest()
        closeAudioIfVoiceWorkIsActive()
        cancelStartTasks()
        stopLoadingWatchdog()
        cancelConnectivityTask()
        isSendSuppressed = false
        speechInputManager.setHoldToSpeakActive(false)
        if stopRecording {
            speechInputManager.stopRecording(finalize: false)
        }
    }

    func clearTransientPresentationState(clearAssistantSnapshot: Bool = true) {
        if clearAssistantSnapshot {
            realtimeAssistantSnapshot = nil
        }
        textServiceStatus = nil
        voiceServiceStatus = nil
    }
}
