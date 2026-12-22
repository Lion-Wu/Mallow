//
//  AVAudioDelegate.swift
//  Mallow
//
//  Created by Lion Wu on 2025/9/21.
//

import Foundation
import AVFoundation

extension GlobalAudioManager {

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedID = ObjectIdentifier(player)
        Task { @MainActor in
            guard let current = self.audioPlayer,
                  ObjectIdentifier(current) == finishedID else { return }

            // Realtime audio is consumed in order, including preloaded chunks.
            // Keep a non-nil slot so load tracking can distinguish it from pending audio.
            let finishedIndex = self.currentPlayingIndex
            if self.isRealtimeMode && self.audioChunks.indices.contains(finishedIndex) {
                self.audioChunks[finishedIndex] = Data()
                self.audioMotionTimelines[finishedIndex] = nil
            }
            self.currentPlayingIndex += 1

            if self.parkPlaybackAtTerminalTTSFailureIfNeeded() {
                return
            }

            if self.currentPlayingIndex >= self.audioChunks.count {
                self.recalcTotalDuration()
                self.currentTime = self.totalDuration
                if self.isRealtimeMode {
                    self.enterBufferingState(playbackRequested: self.isPlaybackRequested, updateLoadingAlways: true)
                    self.concludeRealtimeIfIdle()
                } else {
                    self.finishPlayback()
                }
                return
            }

            if let next = self.nextAudioPlayer {
                self.audioPlayer = next
                self.nextAudioPlayer = nil
                self.audioPlayer?.delegate = self

                let segStart = self.startTime(forSegment: self.currentPlayingIndex)
                self.currentTime = segStart

                if self.isPlaybackRequested {
                    self.audioPlayer?.currentTime = 0
                    if self.audioPlayer?.play() == true {
                        self.isBuffering = false
                        self.startAudioTimer()
                        self.startStallWatchdog()
                        self.isAudioPlaying = true
                        if self.isRealtimeMode { self.isLoading = false }
                    } else {
                        self.enterBufferingState(playbackRequested: true)
                    }
                } else {
                    self.isAudioPlaying = false
                }
                self.prepareNextAudioChunk(at: self.currentPlayingIndex + 1)
            } else if self.audioChunk(at: self.currentPlayingIndex) != nil {
                self.playAudioChunk(at: self.currentPlayingIndex,
                                    fromTime: self.startTime(forSegment: self.currentPlayingIndex),
                                    shouldPlay: self.isPlaybackRequested)
            } else {
                self.enterBufferingState(playbackRequested: self.isPlaybackRequested)
            }
        }
    }
}
