//
//  AudioTimers.swift
//  Mallow
//
//  Created by Lion Wu on 2025/9/21.
//

import Foundation
import AVFoundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
final class AudioDisplayLinkDriver {
    private let onTick: () -> Void
    private var fallbackTimer: Timer?

#if canImport(UIKit) || canImport(AppKit)
    private var displayLink: CADisplayLink?
    private var proxy: AudioDisplayLinkProxy?
#endif

    init(onTick: @escaping () -> Void) {
        self.onTick = onTick
    }

    func start() {
        stop()

#if canImport(UIKit)
        let proxy = AudioDisplayLinkProxy { [weak self] in
            self?.onTick()
        }
        let displayLink = CADisplayLink(target: proxy, selector: #selector(AudioDisplayLinkProxy.handleDisplayLink))
        #if os(visionOS)
        displayLink.preferredFramesPerSecond = 60
        #else
        displayLink.preferredFramesPerSecond = max(UIScreen.main.maximumFramesPerSecond, 60)
        #endif
        displayLink.add(to: .main, forMode: .common)
        self.proxy = proxy
        self.displayLink = displayLink
#elseif canImport(AppKit)
        let proxy = AudioDisplayLinkProxy { [weak self] in
            self?.onTick()
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            startFallbackTimer()
            return
        }
        let displayLink = screen.displayLink(target: proxy, selector: #selector(AudioDisplayLinkProxy.handleDisplayLink))
        displayLink.add(to: .main, forMode: .common)
        self.proxy = proxy
        self.displayLink = displayLink
#else
        startFallbackTimer()
#endif
    }

    func stop() {
#if canImport(UIKit) || canImport(AppKit)
        displayLink?.invalidate()
        displayLink = nil
        proxy = nil
#endif
        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }

    private func startFallbackTimer() {
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.onTick()
            }
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        fallbackTimer = timer
    }
}

#if canImport(UIKit) || canImport(AppKit)
@MainActor
final class AudioDisplayLinkProxy: NSObject {
    private let onTick: () -> Void

    init(onTick: @escaping () -> Void) {
        self.onTick = onTick
    }

    @objc func handleDisplayLink() {
        onTick()
    }
}
#endif

@MainActor
extension GlobalAudioManager {

    // MARK: - Timers
    func startAudioTimer() {
        stopAudioTimer()
        let driver = AudioDisplayLinkDriver { [weak self] in
            self?.handleAudioTick()
        }
        audioDisplayDriver = driver
        driver.start()
    }

    func stopAudioTimer() {
        audioDisplayDriver?.stop()
        audioDisplayDriver = nil
        outputAudioLevels = .silent
    }

    private func handleAudioTick() {
        guard let p = audioPlayer, !isBuffering else { return }

        if isRealtimeMode {
            let levels: VoiceAudioLevels
            if audioMotionTimelines.indices.contains(currentPlayingIndex),
               let timeline = audioMotionTimelines[currentPlayingIndex] {
                levels = timeline.levels(at: p.currentTime)
            } else {
                if !p.isMeteringEnabled { p.isMeteringEnabled = true }
                p.updateMeters()
                let power = p.averagePower(forChannel: 0)
                let linear = max(0, min(1, pow(10.0, power / 20.0)))
                let rms = Float(min(1, max(0, (linear - 0.007) * 8.7)))
                levels = VoiceAudioLevels(rms: rms, low: rms, mid: rms, high: rms)
            }
            outputAudioLevels = levels
        }

        let segStart = startTime(forSegment: currentPlayingIndex)
        let newTime = segStart + p.currentTime

        if playbackFinished(at: newTime) {
            currentTime = totalDuration
            finishPlayback()
            return
        }

        if newTime + 0.0005 >= currentTime {
            currentTime = newTime
        }

        if p.isPlaying && abs(p.currentTime - lastObservedPlaybackTime) >= 0.01 {
            lastObservedPlaybackTime = p.currentTime
            lastProgressTimestamp = Date()
        }
    }

    func scheduleAudioMotionTimeline(
        for data: Data,
        at index: Int,
        generationID: UUID
    ) {
        let fileExtension = currentTTSConfiguration?.mediaType ?? mediaType
        Task.detached(priority: .userInitiated) { [weak self] in
            let timeline = VoiceAudioTimelineDecoder.decode(
                data: data,
                fileExtension: fileExtension
            )
            await MainActor.run {
                guard let self else { return }
                guard self.currentGenerationID == generationID else { return }
                guard index >= self.currentPlayingIndex, self.audioMotionTimelines.indices.contains(index) else {
                    return
                }
                self.audioMotionTimelines[index] = timeline
            }
        }
    }

    func startStallWatchdog() {
        stopStallWatchdog()
        stallWatchdog = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }

                if self.playbackFinished() {
                    self.finishPlayback()
                    return
                }

                if self.isBuffering {
                    let elapsed = Date().timeIntervalSince(self.lastProgressTimestamp)
                    if elapsed > 8 {
                        let idx = self.currentPlayingIndex
                        if idx < self.textSegments.count,
                           (idx >= self.audioChunks.count || self.audioChunks[idx] == nil) {
                            if self.isRealtimeMode {
                                self.enqueueRealtimeIndex(idx)
                            } else if self.ttsRequestIssue == nil,
                                      !self.inFlightIndexes.contains(idx),
                                      self.ttsRetryTasks[idx] == nil {
                                self.sendTTSRequest(for: self.textSegments[idx], index: idx)
                            }
                        }
                        self.lastProgressTimestamp = Date()
                    }
                    return
                }

                if self.isAudioPlaying, let p = self.audioPlayer {
                    let elapsedNoProgress = Date().timeIntervalSince(self.lastProgressTimestamp)
                    let isNotAdvancing = abs(p.currentTime - self.lastObservedPlaybackTime) < 0.01
                    let isNotPlaying = !p.isPlaying

                    if (isNotPlaying || isNotAdvancing) && elapsedNoProgress > 2 {
                        let segStart = self.startTime(forSegment: self.currentPlayingIndex)
                        let projectedGlobal = segStart + p.currentTime
                        if self.playbackFinished(at: projectedGlobal) {
                            self.finishPlayback()
                            return
                        }

                        p.stop()
                        let resumeGlobal = max(segStart, self.currentTime)
                        self.playAudioChunk(at: self.currentPlayingIndex,
                                                fromTime: resumeGlobal,
                                                shouldPlay: self.isAudioPlaying)
                        self.lastProgressTimestamp = Date()
                    }
                }
            }
        }
        if let t = stallWatchdog {
            t.tolerance = 0.2
            RunLoop.current.add(t, forMode: .common)
        }
    }

    func stopStallWatchdog() {
        stallWatchdog?.invalidate()
        stallWatchdog = nil
    }
}
