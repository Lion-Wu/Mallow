//
//  ChatViewLayout.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import SwiftUI

struct ChatConversationLayout<MessageList: View, HydrationMask: View>: View {
    @ObservedObject var audioManager: GlobalAudioManager
    @Binding var scrollPosition: ScrollPosition

    let navigationTitle: String
    let isInitialContentReady: Bool
    let isVoiceOverlayPresented: Bool
    let shouldDisplayAudioPlayer: Bool
    let messageList: () -> MessageList
    let hydrationMask: () -> HydrationMask
    let onScrollMetricsChange: (ChatScrollViewportMetrics) -> Void
    let onScrollPhaseChange: (ScrollPhase) -> Void
    let onAccessibilityScroll: (Edge) -> Void
    let onDismissKeyboard: () -> Void
    let onWidthChange: (CGFloat) -> Void
    let onScrollViewAppear: () -> Void

    var body: some View {
        conversationContent
            .overlay(alignment: .top) {
                if shouldDisplayAudioPlayer {
                    audioPlayerOverlay
                }
            }
    }

    @ViewBuilder
    private var conversationContent: some View {
        if !isVoiceOverlayPresented {
            ZStack {
                scrollView
                    .animation(ChatScrollContentMotion.animation) { content in
                        content
                            .opacity(isInitialContentReady ? 1 : 0)
                            .offset(y: isInitialContentReady ? 0 : ChatScrollContentMotion.hiddenOffset)
                            .scaleEffect(
                                isInitialContentReady ? 1 : ChatScrollContentMotion.hiddenScale,
                                anchor: .bottom
                            )
                    }
                    .allowsHitTesting(isInitialContentReady)

                if !isInitialContentReady {
                    hydrationMask()
                        .allowsHitTesting(false)
                }
            }
            .chatNavigationTitle(navigationTitle)
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .chatNavigationTitle(navigationTitle)
        }
    }

    private var scrollView: some View {
        // The viewport owns its size. Growing message content must not become
        // an input to the window's minimum-size calculation.
        GeometryReader { viewport in
            transcriptScrollView(viewportSize: viewport.size)
        }
    }

    private func transcriptScrollView(viewportSize: CGSize) -> some View {
        ScrollView {
            messageList()
        }
        .coordinateSpace(name: "ChatScroll")
        .onChange(of: viewportSize.width) { _, newWidth in
            onWidthChange(newWidth)
        }
        .onAppear {
            onWidthChange(viewportSize.width)
            onScrollViewAppear()
        }
        .background {
            Color.clear.preference(
                key: ChatScrollMeasurementsKey.self,
                value: ChatScrollMeasurements(viewportHeight: viewportSize.height)
            )
        }
        .onPreferenceChange(ChatScrollMeasurementsKey.self) { measurements in
            guard let contentHeight = measurements.contentHeight,
                  let viewportHeight = measurements.viewportHeight,
                  let bottomAnchorMaxY = measurements.bottomAnchorMaxY else { return }
            onScrollMetricsChange(ChatScrollViewportMetrics(
                contentHeight: contentHeight,
                viewportHeight: viewportHeight,
                bottomAnchorMaxY: bottomAnchorMaxY,
                historyAnchor: measurements.historyAnchor,
                searchTarget: measurements.searchTarget,
                initialRenderGeneration: measurements.initialRenderGeneration
            ))
        }
        .scrollPosition($scrollPosition)
        .transaction { transaction in
            // Geometry callbacks can coalesce with layout state updates.
            // Preserve gesture velocity at the scroll view's consumption
            // boundary, not only at the position mutation site.
            transaction.scrollPositionUpdatePreservesVelocity = true
        }
        .accessibilityScrollAction(onAccessibilityScroll)
        .onScrollPhaseChange { _, phase in
            onScrollPhaseChange(phase)
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        #if os(iOS)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        #endif
        .defaultScrollAnchor(.top, for: .alignment)
        #if os(iOS) || os(tvOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .onTapGesture(perform: onDismissKeyboard)
    }

    private var audioPlayerOverlay: some View {
        VStack {
            AudioPlayerView()
                .environmentObject(audioManager)
            Spacer()
        }
        .transition(
            .asymmetric(
                insertion: .offset(y: -18)
                    .combined(with: .scale(scale: 0.96, anchor: .top))
                    .combined(with: .opacity),
                removal: .offset(y: -10)
                    .combined(with: .scale(scale: 0.985, anchor: .top))
                    .combined(with: .opacity)
            )
        )
        .zIndex(1)
        .animation(.audioPlayerVisibility, value: shouldDisplayAudioPlayer)
    }
}

struct ChatViewChromeModifier<Composer: View, ScrollButton: View>: ViewModifier {
    @State private var noticeStackHeight: CGFloat = 0

    let layoutMetrics: ChatComposerLayoutMetrics
    let availableMessageWidth: CGFloat
    let showScrollToBottomButton: Bool
    let notices: [AppErrorNotice]
    let onDismissNotice: (AppErrorNotice) -> Void
    let composer: () -> Composer
    let scrollToBottomButton: () -> ScrollButton

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                noticesOverlay
            }
            .overlay(alignment: .bottom) {
                scrollToBottomOverlay
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                bottomChrome
            }
    }

    private var bottomChrome: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 12) {
                composer()
                    .frame(maxWidth: composerPanelMaxWidth(availableWidth: availableMessageWidth))
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, layoutMetrics.floatingPanelHorizontalInset)
            .padding(.bottom, layoutMetrics.composerBottomPadding)
        }
    }

    @ViewBuilder
    private var noticesOverlay: some View {
        noticesView
            .frame(maxWidth: composerPanelMaxWidth(availableWidth: availableMessageWidth))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, layoutMetrics.floatingPanelHorizontalInset)
            .padding(.bottom, floatingControlsBottomPadding)
            .animation(floatingControlAnimation, value: noticeIDs)
            .zIndex(1)
    }

    @ViewBuilder
    private var scrollToBottomOverlay: some View {
        ZStack(alignment: .bottom) {
            if showScrollToBottomButton {
                scrollToBottomButton()
                    .padding(.bottom, scrollToBottomOverlayBottomPadding)
                    .transition(floatingControlTransition)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, layoutMetrics.floatingPanelHorizontalInset)
        .animation(floatingControlAnimation, value: showScrollToBottomButton)
        .zIndex(2)
    }

    private var scrollToBottomOverlayBottomPadding: CGFloat {
        floatingControlsBottomPadding
            + noticeStackHeight
            + (notices.isEmpty ? 0 : 12)
    }

    private var floatingControlsBottomPadding: CGFloat {
        12
    }

    private var floatingControlTransition: AnyTransition {
        .asymmetric(
            insertion: .offset(y: 44)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.98, anchor: .bottom)),
            removal: .offset(y: 28)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.985, anchor: .bottom))
        )
    }

    private var floatingControlAnimation: Animation {
        .spring(response: 0.32, dampingFraction: 0.9)
    }

    private var noticeIDs: [UUID] {
        notices.map(\.id)
    }

    @ViewBuilder
    private var noticesView: some View {
        if !notices.isEmpty {
            ErrorNoticeStack(
                notices: notices,
                onDismiss: onDismissNotice,
                maxWidth: composerPanelMaxWidth(availableWidth: availableMessageWidth),
                edgePadding: 0
            )
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                let cleaned = max(0, newHeight)
                if abs(cleaned - noticeStackHeight) > 0.5 {
                    noticeStackHeight = cleaned
                }
            }
            .transition(floatingControlTransition)
            .zIndex(0)
        } else {
            Color.clear
                .frame(width: 0, height: 0)
                .onAppear { noticeStackHeight = 0 }
        }
    }
}

private extension View {
    @ViewBuilder
    func chatNavigationTitle(_ title: String) -> some View {
        #if os(macOS)
        navigationTitle(title)
        #elseif os(iOS) || os(tvOS)
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
