//
//  GlobalAudioManager.swift
//  Mallow
//
//  Created by Lion Wu on 2024.09.29.
//

import Foundation
import AVFoundation
import Combine
import Observation

@MainActor
@Observable
final class AudioPlaybackProgress {
    var currentTime: TimeInterval = 0
    var totalDuration: TimeInterval = 0
    var isPlaybackFullyLoaded: Bool = true
    var isBuffering: Bool = false
    var isRetrying: Bool = false
    var retryAttempt: Int = 0
    var retryLastError: String?
}

struct TTSSynthesisConfiguration: Equatable {
    let provider: TTSProvider
    let serverAddress: String
    let url: URL?
    let textLanguage: String
    let referenceAudioPath: String
    let promptText: String
    let promptLanguage: String
    let textSplitMethod: String
    let mediaType: String
    let usesStreamingSegments: Bool
    let appleSpeechVoiceIdentifier: String?

    init(
        serverAddress: String,
        url: URL,
        textLanguage: String,
        referenceAudioPath: String,
        promptText: String,
        promptLanguage: String,
        textSplitMethod: String,
        mediaType: String,
        usesStreamingSegments: Bool
    ) {
        self.provider = .gptSoVITS
        self.serverAddress = serverAddress
        self.url = url
        self.textLanguage = textLanguage
        self.referenceAudioPath = referenceAudioPath
        self.promptText = promptText
        self.promptLanguage = promptLanguage
        self.textSplitMethod = textSplitMethod
        self.mediaType = mediaType
        self.usesStreamingSegments = usesStreamingSegments
        self.appleSpeechVoiceIdentifier = nil
    }

    init(
        provider: TTSProvider,
        appleSpeechVoiceIdentifier: String?,
        usesStreamingSegments: Bool
    ) {
        precondition(provider.usesAppleSpeechSynthesizer)
        self.provider = provider
        self.serverAddress = ""
        self.url = nil
        self.textLanguage = ""
        self.referenceAudioPath = ""
        self.promptText = ""
        self.promptLanguage = ""
        self.textSplitMethod = ""
        self.mediaType = "caf"
        self.usesStreamingSegments = usesStreamingSegments
        self.appleSpeechVoiceIdentifier = appleSpeechVoiceIdentifier
    }
}

@MainActor
final class GlobalAudioManager: NSObject, ObservableObject, AVAudioPlayerDelegate {
    // MARK: - Public State
    @Published var isShowingAudioPlayer: Bool = false
    @Published var isAudioPlaying: Bool = false
    @Published var isPlaybackRequested: Bool = false
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    @Published var playbackNoticeMessage: String?
    @Published var ttsRequestIssue: TTSRequestIssue?

    /// Observed exclusively by `AudioPlayerView` so 60–120Hz progress ticks never
    /// invalidate `ChatView`, `VoiceMessageView`, or other `GlobalAudioManager` observers.
    let playbackProgress = AudioPlaybackProgress()

    var currentTime: TimeInterval {
        get { playbackProgress.currentTime }
        set {
            guard newValue == 0 ? playbackProgress.currentTime != 0 : abs(newValue - playbackProgress.currentTime) >= 0.0005 else {
                return
            }
            playbackProgress.currentTime = newValue
        }
    }

    var totalDuration: TimeInterval {
        get { playbackProgress.totalDuration }
        set {
            guard newValue == 0 ? playbackProgress.totalDuration != 0 : abs(newValue - playbackProgress.totalDuration) >= 0.0005 else {
                return
            }
            playbackProgress.totalDuration = newValue
        }
    }

    var isPlaybackFullyLoaded: Bool {
        get { playbackProgress.isPlaybackFullyLoaded }
        set {
            guard newValue != playbackProgress.isPlaybackFullyLoaded else { return }
            playbackProgress.isPlaybackFullyLoaded = newValue
        }
    }

    var isBuffering: Bool {
        get { playbackProgress.isBuffering }
        set {
            guard newValue != playbackProgress.isBuffering else { return }
            playbackProgress.isBuffering = newValue
            isBufferingSubject.send(newValue)
        }
    }

    var isRetrying: Bool {
        get { playbackProgress.isRetrying }
        set {
            guard newValue != playbackProgress.isRetrying else { return }
            playbackProgress.isRetrying = newValue
            isRetryingSubject.send(newValue)
        }
    }

    var retryAttempt: Int {
        get { playbackProgress.retryAttempt }
        set {
            guard newValue != playbackProgress.retryAttempt else { return }
            playbackProgress.retryAttempt = newValue
            retryAttemptSubject.send(newValue)
        }
    }

    var retryLastError: String? {
        get { playbackProgress.retryLastError }
        set {
            guard newValue != playbackProgress.retryLastError else { return }
            playbackProgress.retryLastError = newValue
            retryLastErrorSubject.send(newValue)
        }
    }

    // Realtime output level (0...1) for speaking animations.
    var outputAudioLevels = VoiceAudioLevels.silent {
        didSet {
            outputMotionAudioSource.store(outputAudioLevels)
        }
    }
    let outputMotionAudioSource = VoiceAudioLevelStore()
    private let isBufferingSubject = CurrentValueSubject<Bool, Never>(false)
    private let isRetryingSubject = CurrentValueSubject<Bool, Never>(false)
    private let retryAttemptSubject = CurrentValueSubject<Int, Never>(0)
    private let retryLastErrorSubject = CurrentValueSubject<String?, Never>(nil)

    var isBufferingPublisher: AnyPublisher<Bool, Never> {
        isBufferingSubject.eraseToAnyPublisher()
    }

    var isRetryingPublisher: AnyPublisher<Bool, Never> {
        isRetryingSubject.eraseToAnyPublisher()
    }

    var retryAttemptPublisher: AnyPublisher<Int, Never> {
        retryAttemptSubject.eraseToAnyPublisher()
    }

    var retryLastErrorPublisher: AnyPublisher<String?, Never> {
        retryLastErrorSubject.eraseToAnyPublisher()
    }

    // MARK: - Players & Timers
    var audioPlayer: AVAudioPlayer?
    var nextAudioPlayer: AVAudioPlayer?
    let playbackWorker = AudioPlaybackWorker()
    var playbackSessionTask: Task<Bool, Never>?
    var playbackStartupTask: Task<Void, Never>?
    var playbackPreparationTask: Task<Void, Never>?
    var nextPlaybackPreparationTask: Task<Void, Never>?
    var audioDisplayDriver: AudioDisplayLinkDriver?

    // Watchdog
    var stallWatchdog: Timer?
    var lastObservedPlaybackTime: TimeInterval = 0
    var lastProgressTimestamp: Date = .init()
    #if os(iOS) || os(visionOS)
    private nonisolated(unsafe) var audioSessionObservers: [NSObjectProtocol] = []
    var shouldResumeAfterSystemInterruption = false
    var interruptedGenerationID: UUID?
    #endif

    // MARK: - Segmented Buffer
    var textSegments: [String] = []
    var audioChunks: [Data?] = []
    var audioMotionTimelines: [VoiceAudioTimeline?] = []
    var chunkDurations: [TimeInterval] = []

    var currentChunkIndex: Int = 0
    var currentPlayingIndex: Int = 0

    var activeDataRequests: [Int: NetworkDataRequest] = [:]
    var activeAppleSpeechSessions: [UUID: AppleSpeechSynthesisSession] = [:]
    var inFlightIndexes: Set<Int> = []
    var ttsRetryTasks: [Int: Task<Void, Never>] = [:]
    var ttsRetryCounts: [Int: Int] = [:]
    var ttsRetryingIndexes: Set<Int> = []
    let ttsRetryPolicy = NetworkRetryPolicy(
        maxAttempts: 4,
        baseDelay: 0.6,
        maxDelay: 12.0,
        backoffFactor: 1.6,
        jitterRatio: 0.2
    )

    // MARK: - Seek State
    var seekTime: TimeInterval?
    var isSeeking: Bool = false

    // MARK: - Config
    private let ttsSettingsSnapshotProvider: @MainActor () -> TTSSettingsSnapshot
    private let noticePublisher: AppErrorCenter?
    var connectionReporter: @Sendable (ServerConnectionObservation) -> Void = { _ in }
    var playbackNoticeDismissTask: Task<Void, Never>?
    var mediaType: String = "wav"
    var currentTTSConfiguration: TTSSynthesisConfiguration?
    var ownsSystemPlaybackSession = false

    // MARK: - Constants
    let endEpsilon: TimeInterval = 0.03

    // MARK: - Helpers
    let segmentationWorker = TextSegmentationWorker.shared

    // Regenerated for every playback cycle to invalidate stale callbacks after cancellation.
    var currentGenerationID = UUID()

    // Track whether realtime streaming is active and whether the stream has been finalized.
    @Published var isRealtimeMode: Bool = false
    var realtimeFinalized: Bool = false

    // Queue for realtime mode to ensure only one network request is in-flight at a time.
    var pendingRealtimeIndexes: [Int] = []

    // Dedicated URLSession for TTS requests so we can tune timeouts and cancellation without polluting shared state.
    let ttsNetworkQueue = DispatchQueue(label: "Mallow.TTS.network", qos: .userInitiated)
    lazy var ttsSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = .infinity
        config.timeoutIntervalForResource = .infinity
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = ttsNetworkQueue
        return URLSession(configuration: config, delegate: nil, delegateQueue: delegateQueue)
    }()

    init(
        ttsSettingsSnapshotProvider: @escaping @MainActor () -> TTSSettingsSnapshot = {
            TTSSettingsSnapshot.defaults
        },
        noticePublisher: AppErrorCenter? = nil
    ) {
        self.ttsSettingsSnapshotProvider = ttsSettingsSnapshotProvider
        self.noticePublisher = noticePublisher
        super.init()
        #if os(iOS) || os(visionOS)
        installAudioSessionObservers()
        #endif
    }

    deinit {
        #if os(iOS) || os(visionOS)
        let center = NotificationCenter.default
        for observer in audioSessionObservers {
            center.removeObserver(observer)
        }
        #endif
    }

    #if os(iOS) || os(visionOS)
    private func installAudioSessionObservers() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        let interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsValue = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioSessionInterruption(typeValue: typeValue, optionsValue: optionsValue)
            }
        }
        let routeChangeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let reasonValue = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioSessionRouteChange(reasonValue: reasonValue)
            }
        }
        audioSessionObservers = [interruptionObserver, routeChangeObserver]
    }
    #endif

    func currentTTSSettingsSnapshot() -> TTSSettingsSnapshot {
        ttsSettingsSnapshotProvider()
    }

    func audioChunk(at index: Int) -> Data? {
        audioChunks.indices.contains(index) ? audioChunks[index] : nil
    }

    func chunkDuration(at index: Int) -> TimeInterval {
        chunkDurations.indices.contains(index) ? chunkDurations[index] : 0
    }

    func refreshPlaybackLoadState() {
        let hasTrackedAudioWork =
            !textSegments.isEmpty ||
            !audioChunks.isEmpty ||
            !inFlightIndexes.isEmpty ||
            !pendingRealtimeIndexes.isEmpty ||
            isLoading ||
            isRealtimeMode

        guard hasTrackedAudioWork else {
            isPlaybackFullyLoaded = true
            return
        }

        let hasMissingAudio = !audioChunks.allSatisfy { $0 != nil }
        let hasOutstandingRequests = !inFlightIndexes.isEmpty || !ttsRetryTasks.isEmpty

        if isRealtimeMode {
            isPlaybackFullyLoaded = realtimeFinalized &&
                !hasMissingAudio &&
                !hasOutstandingRequests &&
                pendingRealtimeIndexes.isEmpty
            return
        }

        if textSegments.isEmpty && audioChunks.isEmpty {
            isPlaybackFullyLoaded = !isLoading && !hasOutstandingRequests
            return
        }

        isPlaybackFullyLoaded = !hasMissingAudio &&
            !hasOutstandingRequests &&
            currentChunkIndex >= textSegments.count
    }

    // MARK: - Realtime queue helpers
    func queueRealtimeIndex(_ index: Int, atFront: Bool = false) {
        guard !inFlightIndexes.contains(index) else { return }
        guard ttsRetryTasks[index] == nil else { return }
        guard ttsRequestIssue?.segmentIndex != index else { return }
        guard index >= 0, index < textSegments.count, audioChunk(at: index) == nil else {
            refreshPlaybackLoadState()
            return
        }
        if let existing = pendingRealtimeIndexes.firstIndex(of: index) {
            if atFront && existing != pendingRealtimeIndexes.startIndex {
                pendingRealtimeIndexes.remove(at: existing)
                pendingRealtimeIndexes.insert(index, at: pendingRealtimeIndexes.startIndex)
            }
        } else if atFront {
            pendingRealtimeIndexes.insert(index, at: pendingRealtimeIndexes.startIndex)
        } else {
            pendingRealtimeIndexes.append(index)
        }
        refreshPlaybackLoadState()
    }

    func hasActiveRealtimeSynthesisWork() -> Bool {
        playbackStartupTask != nil ||
            !inFlightIndexes.isEmpty ||
            !ttsRetryTasks.isEmpty ||
            ttsRequestIssue != nil
    }

    func hasPendingTTSSynthesisWork() -> Bool {
        hasActiveRealtimeSynthesisWork() ||
            (isRealtimeMode && !pendingRealtimeIndexes.isEmpty)
    }

    func enqueueRealtimeIndex(_ index: Int) {
        guard index >= 0, index < textSegments.count else { return }
        if !isRealtimeMode {
            // Non-realtime mode sends the request immediately.
            sendTTSRequest(for: textSegments[index], index: index)
            return
        }
        let hasActiveWork = hasActiveRealtimeSynthesisWork()
        if !hasActiveWork && pendingRealtimeIndexes.isEmpty {
            sendTTSRequest(for: textSegments[index], index: index)
        } else {
            queueRealtimeIndex(index)
            if !hasActiveWork {
                processRealtimeQueueIfNeeded()
            }
        }
    }

    func processRealtimeQueueIfNeeded() {
        guard isRealtimeMode, !hasActiveRealtimeSynthesisWork() else { return }
        while !pendingRealtimeIndexes.isEmpty {
            let next = pendingRealtimeIndexes.removeFirst()
            if next >= 0, next < textSegments.count {
                sendTTSRequest(for: textSegments[next], index: next)
                return
            }
        }
        refreshPlaybackLoadState()
    }

    /// Ends realtime mode cleanly when no audio was produced or all work finished.
    func concludeRealtimeIfIdle() {
        guard isRealtimeMode, realtimeFinalized else { return }
        let noPending = !hasPendingTTSSynthesisWork()
        let hasAnyAudio = audioChunks.contains { $0 != nil }
        guard noPending else { return }

        if !hasAnyAudio {
            stopAudioTimer()
            stopStallWatchdog()
            isLoading = false
            isPlaybackRequested = false
            isAudioPlaying = false
            isPlaybackFullyLoaded = true
            isShowingAudioPlayer = false
            outputAudioLevels = .silent
            deactivateSystemPlaybackSession()
            return
        }

        if playbackFinished() {
            isLoading = false
            finishPlayback()
        }
    }

    // MARK: - Error surfacing

    func surfaceTTSIssue(_ message: String, autoDismiss: TimeInterval = 10) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        errorMessage = trimmed
        // Realtime voice owns presentation of playback/configuration failures.
        guard !isRealtimeMode else { return }
        let title: String
        if currentTTSConfiguration?.provider == .personalVoice {
            title = NSLocalizedString("VOICE_PERSONAL_UNAVAILABLE", value: "Apple Personal Voice unavailable", comment: "Shown when Apple Personal Voice synthesis fails")
        } else if currentTTSConfiguration?.provider == .appleSpeech {
            title = NSLocalizedString("VOICE_SPEECH_UNAVAILABLE", value: "Apple Speech unavailable", comment: "Shown when Apple's built-in speech synthesis fails")
        } else {
            title = NSLocalizedString("VOICE_TTS_SERVER_UNAVAILABLE", value: "Voice server unavailable", comment: "Shown when the TTS server cannot be reached or replied with an error")
        }
        noticePublisher?.publish(
            title: title,
            message: trimmed,
            category: .tts,
            autoDismiss: autoDismiss
        )
    }

    func surfaceTTSNotice(_ message: String, autoDismiss: TimeInterval = 8) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        playbackNoticeMessage = trimmed
        noticePublisher?.publish(
            title: NSLocalizedString("VOICE_PLAYBACK_ISSUE", value: "Voice Playback Issue", comment: "Fallback title when TTS or audio playback fails"),
            message: trimmed,
            category: isRealtimeMode ? .realtimeVoice : .tts,
            autoDismiss: autoDismiss
        )

        playbackNoticeDismissTask?.cancel()
        playbackNoticeDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(autoDismiss))
            guard !Task.isCancelled, self?.playbackNoticeMessage == trimmed else { return }
            self?.playbackNoticeMessage = nil
            self?.playbackNoticeDismissTask = nil
        }
    }

    func formatTTSNetworkError(_ error: NSError, serverAddress: String? = nil) -> String {
        guard error.domain == NSURLErrorDomain else { return error.localizedDescription }
        let address = serverAddress ?? currentTTSConfiguration?.serverAddress ?? currentTTSSettingsSnapshot().serverAddress
        let code = URLError.Code(rawValue: error.code)
        switch code {
        case .cannotConnectToHost, .cannotFindHost:
            return String(format: NSLocalizedString("VOICE_TTS_CONNECTION_FAILED", value: "Unable to connect to the voice server at %@", comment: "Shown when the TTS host cannot be reached"), address)
        case .notConnectedToInternet:
            return NSLocalizedString("VOICE_TTS_OFFLINE", value: "No internet connection for voice server requests.", comment: "Shown when the device is offline and TTS cannot be reached")
        case .networkConnectionLost:
            return NSLocalizedString("VOICE_TTS_CONNECTION_LOST", value: "Connection to the voice server was lost during playback.", comment: "Shown when the TTS stream drops mid-playback")
        case .timedOut:
            return NSLocalizedString("VOICE_TTS_TIMEOUT", value: "The voice server did not respond in time.", comment: "Shown when the TTS request times out")
        default:
            return error.localizedDescription
        }
    }
}
