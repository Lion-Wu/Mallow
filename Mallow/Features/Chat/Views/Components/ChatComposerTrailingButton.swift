//
//  ChatComposerTrailingButton.swift
//  Mallow
//
//  Created by Codex on 2026.06.14.
//

import SwiftUI

struct ChatComposerTrailingButton: View {
    let isLoading: Bool
    let isPriming: Bool
    let canSendDraft: Bool
    let isModelReady: Bool
    let buttonHeight: CGFloat
    let trackHeight: CGFloat
    let onQueueDraft: () -> Void
    let onCancelGeneration: () -> Void
    let onSend: () -> Void
    let onStartRealtimeVoice: () -> Void

    var body: some View {
        Group {
            if isLoading || isPriming {
                if canSendDraft && isModelReady {
                    actionButton("arrow.up.circle.fill", tint: ChatTheme.accent, label: "CHAT_ACTION_SEND", action: onQueueDraft)
                } else {
                    actionButton("stop.circle.fill", tint: .red, label: "CHAT_ACTION_STOP_GENERATION", action: onCancelGeneration)
                }
            } else if canSendDraft {
                actionButton("arrow.up.circle.fill", tint: isModelReady ? ChatTheme.accent : .secondary, label: "CHAT_ACTION_SEND", requiresReadyModel: true, action: onSend)
            } else {
                actionButton("waveform.circle.fill", tint: isModelReady ? ChatTheme.accent : .secondary, label: "VOICE_ACTION_START_REALTIME", requiresReadyModel: true, action: onStartRealtimeVoice)
            }
        }
        .frame(height: trackHeight, alignment: .center)
        .offset(y: max(0, (buttonHeight - trackHeight) * 0.5))
    }

    private func actionButton(
        _ systemName: String,
        tint: Color,
        label: LocalizedStringKey,
        requiresReadyModel: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 28, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(tint)
                .accessibilityLabel(label)
        }
        .buttonStyle(.plain)
        .disabled(requiresReadyModel && !isModelReady)
        .help(!requiresReadyModel || isModelReady ? "" : ChatNetworkError.modelInformationUnavailable.localizedDescription)
    }
}
