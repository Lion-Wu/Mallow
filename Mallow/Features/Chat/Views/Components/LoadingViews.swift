//
//  LoadingViews.swift
//  Mallow
//
//  Created by Lion Wu on 2025/9/21.
//

import SwiftUI

// Keep an outgoing status in layout until its measured height has collapsed.
// SwiftUI transitions otherwise remove its layout space before the visual fade ends.
struct ChatAnimatedStatus<Content: View>: View {
    let isPresented: Bool
    @ViewBuilder let content: () -> Content
    @State private var isMounted = false
    @State private var isExpanded = false

    var body: some View {
        Group {
            if isMounted {
                content()
                    .modifier(ChatStatusHeight(fraction: isExpanded ? 1 : 0))
                    .opacity(isExpanded ? 1 : 0)
                    .offset(y: isExpanded ? 0 : ChatScrollContentMotion.hiddenOffset * 0.5)
                    .scaleEffect(isExpanded ? 1 : 0.99, anchor: .bottom)
                    .allowsHitTesting(isPresented)
                    .accessibilityHidden(!isPresented)
                    .transition(ChatScrollContentMotion.transition)
            }
        }
        .onChange(of: isPresented, initial: true) { _, presented in
            if presented {
                if isMounted {
                    withAnimation(ChatScrollContentMotion.animation) { isExpanded = true }
                } else {
                    isExpanded = true
                    isMounted = true
                }
            } else if isMounted {
                withAnimation(ChatScrollContentMotion.animation, completionCriteria: .removed) {
                    isExpanded = false
                } completion: {
                    if !isExpanded { isMounted = false }
                }
            }
        }
    }
}

nonisolated private struct ChatStatusHeight: ViewModifier, Animatable {
    var fraction: CGFloat

    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    @MainActor
    func body(content: Content) -> some View {
        ChatStatusHeightLayout(fraction: fraction) { content }
    }
}

private struct ChatStatusHeightLayout: Layout {
    let fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * max(0, fraction))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

struct LoadingIndicatorView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var tint: Color = .secondary
    var dotSize: CGFloat = 8
    var spacing: CGFloat = 6

    private let cycleDuration: TimeInterval = 1.1
    private let phaseOffset: Double = 0.16

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.6 : (1.0 / 30.0))) { context in
            let progress = animationProgress(at: context.date)

            HStack(spacing: spacing) {
                ForEach(0..<3, id: \.self) { index in
                    let emphasis = dotEmphasis(index: index, progress: progress)
                    Circle()
                        .fill(tint)
                        .frame(width: dotSize, height: dotSize)
                        .scaleEffect(reduceMotion ? 1 : 0.78 + (0.38 * emphasis))
                        .offset(y: reduceMotion ? 0 : -(dotSize * 0.22 * emphasis))
                        .opacity(0.34 + (0.66 * emphasis))
                        .shadow(
                            color: tint.opacity(reduceMotion ? 0 : 0.08 + (0.12 * emphasis)),
                            radius: reduceMotion ? 0 : (dotSize * 0.45),
                            y: reduceMotion ? 0 : (dotSize * 0.08)
                        )
                }
            }
            .frame(height: dotSize * 1.5)
            .accessibilityHidden(true)
        }
    }

    private func animationProgress(at date: Date) -> Double {
        let elapsed = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycleDuration)
        return elapsed / cycleDuration
    }

    private func dotEmphasis(index: Int, progress: Double) -> Double {
        let shifted = progress - (Double(index) * phaseOffset)
        let wrapped = shifted >= 0 ? shifted : (shifted + 1)
        let wave = sin(wrapped * (.pi * 2))
        let normalized = max(0, wave)
        if reduceMotion {
            return 0.45 + (0.55 * normalized)
        }
        return normalized
    }
}

struct ChatTransientStatusView: View {
    var retryAttempt: Int? = nil
    var retryLastError: String? = nil
    var longWaitNotice: ChatStreamLongWaitNotice? = nil
    var isLoading: Bool = false
    var maxBubbleWidth: CGFloat? = nil
    var onLongWaitRetry: () -> Void = {}
    var isStandalone: Bool = false

    var body: some View {
        if let retryAttempt {
            statusRow {
                AssistantRetryingBubbleContent(attempt: retryAttempt, lastError: retryLastError)
            }
            .transition(ChatScrollContentMotion.transition)
        } else if let longWaitNotice {
            statusRow {
                AssistantLongWaitBubbleContent(notice: longWaitNotice, onRetry: onLongWaitRetry)
            }
            .transition(ChatScrollContentMotion.transition)
        }
        ChatAnimatedStatus(isPresented: isLoading && retryAttempt == nil && longWaitNotice == nil) {
            statusRow {
                AssistantLoadingBubbleContent()
            }
        }
    }

    @ViewBuilder
    private func statusRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if isStandalone {
            HStack {
                VStack(alignment: .leading) {
                    HStack {
                        content()
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: contentMaxWidthForAssistant(availableWidth: maxBubbleWidth), alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .padding(.vertical, 6)
            #if os(macOS)
            .padding(.horizontal)
            #else
            .padding(.horizontal, 2)
            #endif
            .padding(.bottom, 12)
        } else {
            HStack {
                content()
                Spacer(minLength: 0)
            }
            .frame(maxWidth: contentMaxWidthForAssistant(availableWidth: maxBubbleWidth), alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

struct AssistantLoadingBubbleContent: View {
    var body: some View {
        LoadingIndicatorView()
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(AssistantStatusBubbleBackground())
    }
}

struct AssistantRetryingBubbleContent: View {
    let attempt: Int
    let lastError: String?

    private var title: String {
        String(format: NSLocalizedString("AUDIO_RETRY_ATTEMPT", value: "Retrying (attempt %d)...", comment: "Shown while auto retry is waiting to reconnect"), max(1, attempt))
    }

    var body: some View {
        RequestStatusView(title: title, message: lastError?.nilIfBlank)
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .background(AssistantStatusBubbleBackground())
    }
}

struct AssistantLongWaitBubbleContent: View {
    let notice: ChatStreamLongWaitNotice
    let onRetry: () -> Void

    private var detail: String {
        switch notice {
        case .awaitingFirstToken:
            return NSLocalizedString(
                "VOICE_LOADING_RESPONSE_NOT_STARTED", value: "Connected, but the server has not started responding. You can keep waiting or retry.",
                comment: "Shown when a connected chat request has not produced its first token for a while"
            )
        case .awaitingNextToken:
            return NSLocalizedString(
                "VOICE_LOADING_RESPONSE_DELAYED", value: "Connected, but no new response has arrived. You can keep waiting or retry.",
                comment: "Shown when a connected chat stream has stopped producing tokens for a while"
            )
        }
    }

    var body: some View {
        RequestStatusView(
            title: String(localized: "NETWORK_RESPONSE_DELAYED", defaultValue: "Taking longer than expected"),
            message: detail,
            onRetry: onRetry
        )
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(AssistantStatusBubbleBackground())
    }
}

private struct AssistantStatusBubbleBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: ChatTheme.bubbleRadius, style: .continuous)
            .fill(PlatformColor.secondaryBackground)
            .overlay {
                RoundedRectangle(cornerRadius: ChatTheme.bubbleRadius, style: .continuous)
                    .strokeBorder(ChatTheme.subtleStroke.opacity(0.8))
            }
    }
}

#Preview {
    ZStack {
        AppBackgroundView()
        VStack(spacing: 18) {
            ChatTransientStatusView(isLoading: true, isStandalone: true)
            ChatTransientStatusView(retryAttempt: 2, retryLastError: "Connection timed out", isStandalone: true)
            ChatTransientStatusView(longWaitNotice: .awaitingNextToken, isStandalone: true)
        }
        .padding()
    }
}
