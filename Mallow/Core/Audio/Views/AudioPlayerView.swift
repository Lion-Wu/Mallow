//
//  AudioPlayerView.swift
//  Mallow
//
//  Created by Lion Wu on 2024.09.29.
//

import SwiftUI

extension Animation {
    static let audioPlayerVisibility = Animation.spring(response: 0.46, dampingFraction: 0.86, blendDuration: 0.18)
}

struct AudioPlayerView: View {
    @EnvironmentObject var audioManager: GlobalAudioManager

    private let cardCornerRadius: CGFloat = 22
    private var progress: AudioPlaybackProgress { audioManager.playbackProgress }

    private var statusCaptionText: String? {
        guard audioManager.ttsRequestIssue == nil, progress.isRetrying else { return nil }
        return String(
            format: NSLocalizedString("AUDIO_RETRY_ATTEMPT", value: "Retrying (attempt %d)...", comment: "Shown while auto retry is waiting to reconnect"),
            max(1, progress.retryAttempt)
        )
    }

    private var transportDetailText: String? {
        guard audioManager.ttsRequestIssue == nil,
              progress.isRetrying,
              let last = progress.retryLastError, !last.isEmpty else { return nil }
        return last
    }

    private var shouldDisableTransportControls: Bool {
        audioManager.isLoading && !audioManager.isPlaybackRequested && !audioManager.isAudioPlaying
    }

    private var hasLoadedAudioChunk: Bool {
        audioManager.audioPlaybackSnapshot.hasLoadedAudioChunk
    }

    private var hasSeekableAudio: Bool {
        visibleTotalDuration > 0.0005 || audioManager.audioPlaybackSnapshot.hasSeekableAudio
    }

    private var shouldDisableSeekControls: Bool {
        shouldDisableTransportControls || !hasSeekableAudio
    }

    private var showsInitialLoadingView: Bool {
        audioManager.isLoading && !hasLoadedAudioChunk
    }

    private var showsDurationLoadingIndicator: Bool {
        !progress.isPlaybackFullyLoaded
    }

    private var showsPlaybackBufferingSpinner: Bool {
        audioManager.isPlaybackRequested && (showsInitialLoadingView || progress.isBuffering)
    }

    private var visibleCurrentTime: TimeInterval {
        progress.currentTime
    }

    private var visibleTotalDuration: TimeInterval {
        let total = progress.totalDuration
        return total.isFinite ? max(0, total) : 0
    }

    private var playbackProgress: CGFloat {
        let denominator = max(visibleTotalDuration, visibleCurrentTime, 0.001)
        let fraction = visibleCurrentTime / denominator
        return CGFloat(min(max(fraction, 0), 1))
    }

    var body: some View {
        playerCard
    }

    private var playerCard: some View {
        VStack(spacing: 6) {
            headerRow
            progressBar
            controlsRow

            if let detail = transportDetailText {
                Text(detail)
                    .font(.system(size: 12, weight: .regular, design: .rounded))
                    .foregroundStyle(Color.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }

            if let issue = audioManager.ttsRequestIssue {
                ttsRequestIssueView(issue)
                    .transition(.opacity)
            }

            if let noticeMessage = audioManager.playbackNoticeMessage {
                statusBanner(noticeMessage, color: .orange, fillOpacity: 0.12, lineLimit: 3)
            }

            if let errorMessage = audioManager.errorMessage {
                statusBanner(errorMessage, color: .red, fillOpacity: 0.10)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: 520)
        .appChromedContainer(cornerRadius: cardCornerRadius, shadowOpacity: 0.5)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .animation(.easeInOut(duration: 0.16), value: progress.isPlaybackFullyLoaded)
        .animation(.easeInOut(duration: 0.16), value: progress.isBuffering)
        .animation(.easeInOut(duration: 0.16), value: progress.isRetrying)
        .animation(.easeInOut(duration: 0.16), value: audioManager.ttsRequestIssue)
        .animation(.easeInOut(duration: 0.16), value: audioManager.playbackNoticeMessage)
    }

    private func statusBanner(
        _ message: String,
        color: Color,
        fillOpacity: Double,
        lineLimit: Int? = nil
    ) -> some View {
        Text(message)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(color)
            .lineLimit(lineLimit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(color.opacity(fillOpacity))
            )
            .transition(.opacity)
    }

    private func ttsRequestIssueView(_ issue: TTSRequestIssue) -> some View {
        let isFailure = issue.kind == .failed
        return RequestStatusView(
            title: isFailure ? String(localized: "NETWORK_REQUEST_FAILED", defaultValue: "Request failed") : String(localized: "NETWORK_RESPONSE_DELAYED", defaultValue: "Taking longer than expected"),
            message: issue.message,
            isFailure: isFailure,
            onRetry: { _ = audioManager.retryCurrentTTSRequestIssue() }
        )
        .padding(.horizontal, 9)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(isFailure ? Color.red.opacity(0.10) : Color.secondary.opacity(0.10))
        )
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .center, spacing: 5) {
                    Text(formatTime(visibleCurrentTime))
                        .font(.system(size: 24, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                        .contentTransition(.numericText())
                        .transaction { t in
                            t.animation = .default
                        }

                    Text(verbatim: "/")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.secondary.opacity(0.7))

                    durationAccessory
                }

                if let status = statusCaptionText {
                    Text(status)
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            CloseButton {
                audioManager.closeAudioPlayer()
            }
        }
    }

    private var controlsRow: some View {
        HStack {
            HStack(spacing: 12) {
                ControlButton(icon: "gobackward.15", accessibilityLabel: "AUDIO_ACTION_SKIP_BACK") {
                    audioManager.backward15Seconds()
                }
                .disabled(shouldDisableSeekControls)
                .opacity(shouldDisableSeekControls ? 0.42 : 1)

                PlaybackToggleButton(
                    isLoading: showsPlaybackBufferingSpinner,
                    isPlaying: audioManager.isAudioPlaying,
                    action: {
                        audioManager.togglePlayback()
                    }
                )
                .disabled(shouldDisableTransportControls)

                ControlButton(icon: "goforward.15", accessibilityLabel: "AUDIO_ACTION_SKIP_FORWARD") {
                    audioManager.forward15Seconds()
                }
                .disabled(shouldDisableSeekControls)
                .opacity(shouldDisableSeekControls ? 0.42 : 1)
            }
            .padding(4)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var durationAccessory: some View {
        HStack(spacing: 6) {
            Text(formatTime(max(visibleTotalDuration, visibleCurrentTime)))
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .contentTransition(.numericText())
                .transaction { t in
                    t.animation = .default
                }
            

            if showsDurationLoadingIndicator {
                LoadingIndicatorView(tint: Color.accentColor, dotSize: 4, spacing: 3)
                    .frame(height: 8)
                    .padding(.leading, 2)
                    .transition(.opacity)
            }
        }
    }

    private var progressBar: some View {
        Capsule(style: .continuous)
            .fill(Color.primary.opacity(0.10))
            .overlay {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        if showsDurationLoadingIndicator {
                            Capsule(style: .continuous)
                                .fill(Color.accentColor.opacity(0.10))
                        }

                        Capsule(style: .continuous)
                            .fill(Color.accentColor)
                            .frame(
                                width: max(
                                    playbackProgress > 0 ? 5 : 0,
                                    geometry.size.width * playbackProgress
                                )
                            )
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
                }
            }
            .clipShape(Capsule(style: .continuous))
            .frame(height: 4)
    }

    private func formatTime(_ currentTime: TimeInterval) -> String {
        guard !currentTime.isNaN, !currentTime.isInfinite else { return "00:00" }
        let currentMinutes = Int(currentTime) / 60
        let currentSeconds = Int(currentTime) % 60
        return String(format: "%02d:%02d", currentMinutes, currentSeconds)
    }

    struct ControlButton: View {
        let icon: String
        let accessibilityLabel: LocalizedStringKey
        let action: () -> Void

        var body: some View {
            Button {
                action()
            } label: {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
        }
    }

    struct PlaybackToggleButton: View {
        let isLoading: Bool
        let isPlaying: Bool
        let action: () -> Void

        private var accessibilityLabel: LocalizedStringKey {
            isPlaying ? "AUDIO_ACTION_PAUSE" : "AUDIO_ACTION_PLAY"
        }

        var body: some View {
            Button {
                action()
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(Color.accentColor)

                    if isLoading {
                        LoadingIndicatorView(tint: .white, dotSize: 4.5, spacing: 3)
                            .frame(height: 10)
                    } else {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 42, height: 42)
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 1)
                )
            }
            .frame(minWidth: 44, minHeight: 44)
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
        }
    }

    struct CloseButton: View {
        let action: () -> Void

        var body: some View {
            Button {
                action()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 44, height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("AUDIO_ACTION_CLOSE")
        }
    }
}

@MainActor
private func makeAudioPlayerPreview(_ configure: (GlobalAudioManager) -> Void) -> some View {
    let audio = GlobalAudioManager()
    audio.isShowingAudioPlayer = true
    configure(audio)
    return AudioPlayerView()
        .environmentObject(audio)
        .frame(maxWidth: 520)
}

#Preview("Loaded") {
    makeAudioPlayerPreview { audio in
        audio.isAudioPlaying = true
        audio.currentTime = 75
        audio.totalDuration = 214
        audio.isPlaybackFullyLoaded = true
    }
}

#Preview("Receiving Audio") {
    makeAudioPlayerPreview { audio in
        audio.isAudioPlaying = true
        audio.currentTime = 75
        audio.totalDuration = 128
        audio.isPlaybackFullyLoaded = false
    }
}

#Preview("Waiting For First Audio") {
    makeAudioPlayerPreview { audio in
        audio.isPlaybackRequested = true
        audio.isLoading = true
        audio.isPlaybackFullyLoaded = false
    }
}
