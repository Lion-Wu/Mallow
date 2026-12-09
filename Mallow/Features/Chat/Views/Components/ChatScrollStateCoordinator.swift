//
//  ChatScrollStateCoordinator.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import CoreGraphics
import Foundation

/// A single scroll-layout snapshot keeps content size and offset in sync.
struct ChatScrollViewportMetrics: Equatable {
    let contentHeight: CGFloat
    let viewportHeight: CGFloat
    let bottomAnchorMaxY: CGFloat
    let historyAnchor: ChatHistoryAnchor?
    var searchTarget: ChatSearchTargetGeometry? = nil
    var initialRenderGeneration: UInt64? = nil
}

struct ChatSearchTargetGeometry: Equatable {
    let messageID: UUID
    let frame: CGRect
}

struct ChatHistoryAnchor: Equatable {
    let messageID: UUID
    let positionY: CGFloat
}

struct ChatScrollMetrics: Equatable, Sendable {
    let contentHeight: CGFloat
    let viewportHeight: CGFloat
    let bottomAnchorMaxY: CGFloat
    let messageListBottomInset: CGFloat
    let threshold: CGFloat

    var effectiveContentHeight: CGFloat {
        max(0, contentHeight - messageListBottomInset)
    }

    var contentDistanceBelowViewport: CGFloat {
        guard viewportHeight > 0 else { return 0 }
        return max(0, contentHeight - viewportHeight)
    }

    var bottomAnchorDistanceBelowViewport: CGFloat {
        guard viewportHeight > 0 else { return 0 }
        return max(0, bottomAnchorMaxY - viewportHeight)
    }

    var shouldShowScrollToBottomButton: Bool {
        bottomAnchorDistanceBelowViewport > threshold
    }

    var shouldTriggerComposerOverflowScroll: Bool {
        contentDistanceBelowViewport > threshold
    }

    var shouldAnchorBottom: Bool {
        guard viewportHeight > 0 else { return false }
        return effectiveContentHeight > (viewportHeight + 1)
    }
}

struct ChatScrollMetricUpdateResult: Equatable, Sendable {
    let didUpdate: Bool
    let didUpdateScrollableGeometry: Bool
    let wasPastComposerOverflowThreshold: Bool
}

enum ChatScrollOverflowDecision: Equatable, Sendable {
    case none
    case waiting
    case cancelled
    case scrollToBottom
}

private struct ChatScrollToBottomAfterSendState: Equatable, Sendable {
    var isRequested: Bool = false
    var baselineVisibleCount: Int?
    var baselineBottomMessageID: UUID?
}

struct ChatScrollState: Equatable, Sendable {
    var contentHeight: CGFloat = 0
    var viewportHeight: CGFloat = 0
    var bottomAnchorMaxY: CGFloat = 0
    var hasActivatedComposerOverflowBottomAnchor: Bool = false
    var pendingComposerOverflowScrollToBottom: Bool = false

    private var scrollToBottomAfterSend = ChatScrollToBottomAfterSendState()

    func metrics(messageListBottomInset: CGFloat, threshold: CGFloat) -> ChatScrollMetrics {
        ChatScrollMetrics(
            contentHeight: contentHeight,
            viewportHeight: viewportHeight,
            bottomAnchorMaxY: bottomAnchorMaxY,
            messageListBottomInset: messageListBottomInset,
            threshold: threshold
        )
    }

    func shouldUseBottomScrollAnchor(messageListBottomInset: CGFloat, threshold: CGFloat) -> Bool {
        metrics(messageListBottomInset: messageListBottomInset, threshold: threshold).shouldAnchorBottom
            || hasActivatedComposerOverflowBottomAnchor
    }

    mutating func resetForSessionTransition() {
        contentHeight = 0
        bottomAnchorMaxY = 0
        cancelOverflowTransitionScroll()
        cancelScrollToBottomAfterSend()
    }

    mutating func updateGeometry(
        contentHeight nextContentHeight: CGFloat,
        viewportHeight nextViewportHeight: CGFloat,
        bottomAnchorMaxY nextBottomAnchorMaxY: CGFloat,
        messageListBottomInset: CGFloat,
        threshold: CGFloat
    ) -> ChatScrollMetricUpdateResult {
        let wasPastComposerOverflowThreshold = metrics(
            messageListBottomInset: messageListBottomInset,
            threshold: threshold
        ).shouldTriggerComposerOverflowScroll
        var didUpdate = false
        var didUpdateScrollableGeometry = false

        if abs(nextContentHeight - contentHeight) > 0.5 {
            contentHeight = nextContentHeight
            didUpdate = true
            didUpdateScrollableGeometry = true
        }
        if abs(nextViewportHeight - viewportHeight) > 0.5 {
            viewportHeight = nextViewportHeight
            didUpdate = true
            didUpdateScrollableGeometry = true
        }
        if abs(nextBottomAnchorMaxY - bottomAnchorMaxY) > 0.5 {
            bottomAnchorMaxY = nextBottomAnchorMaxY
            didUpdate = true
        }
        if didUpdateScrollableGeometry,
           hasActivatedComposerOverflowBottomAnchor,
           !metrics(messageListBottomInset: messageListBottomInset, threshold: threshold).shouldTriggerComposerOverflowScroll {
            cancelOverflowTransitionScroll()
        }

        return ChatScrollMetricUpdateResult(
            didUpdate: didUpdate,
            didUpdateScrollableGeometry: didUpdateScrollableGeometry,
            wasPastComposerOverflowThreshold: wasPastComposerOverflowThreshold
        )
    }

    mutating func requestOverflowTransitionScrollToBottom() {
        hasActivatedComposerOverflowBottomAnchor = true
        pendingComposerOverflowScrollToBottom = true
    }

    mutating func cancelOverflowTransitionScroll() {
        hasActivatedComposerOverflowBottomAnchor = false
        pendingComposerOverflowScrollToBottom = false
    }

    mutating func consumeOverflowTransitionScrollToBottomIfReady(
        metrics: ChatScrollMetrics,
        hasSearchInterruption: Bool,
        hasViewport: Bool
    ) -> ChatScrollOverflowDecision {
        guard pendingComposerOverflowScrollToBottom else { return .none }
        guard metrics.shouldTriggerComposerOverflowScroll else {
            cancelOverflowTransitionScroll()
            return .cancelled
        }
        guard metrics.shouldShowScrollToBottomButton, hasViewport else { return .waiting }
        guard !hasSearchInterruption else {
            cancelOverflowTransitionScroll()
            return .cancelled
        }

        pendingComposerOverflowScrollToBottom = false
        return .scrollToBottom
    }

    mutating func requestScrollToBottomAfterSend(visibleCount: Int, bottomMessageID: UUID?) {
        scrollToBottomAfterSend.isRequested = true
        scrollToBottomAfterSend.baselineVisibleCount = visibleCount
        scrollToBottomAfterSend.baselineBottomMessageID = bottomMessageID
    }

    mutating func cancelScrollToBottomAfterSend() {
        scrollToBottomAfterSend = ChatScrollToBottomAfterSendState()
    }

    mutating func consumeScrollToBottomAfterSendIfReady(
        visibleCount: Int,
        bottomMessageID: UUID?,
        hasViewport: Bool
    ) -> Bool {
        guard scrollToBottomAfterSend.isRequested else { return false }
        if let baseline = scrollToBottomAfterSend.baselineVisibleCount,
           visibleCount <= baseline,
           bottomMessageID == scrollToBottomAfterSend.baselineBottomMessageID {
            return false
        }
        guard hasViewport else { return false }

        cancelScrollToBottomAfterSend()
        return true
    }
}

struct ChatScrollInteractionState {
    var pendingSearchScrollTarget: ChatSearchNavigationTarget?
    var activeSearchHighlightMessageID: UUID?
    var activeSearchHighlightTargetID: UUID?

    func highlightQuery(
        for messageID: UUID,
        currentTarget: ChatSearchNavigationTarget?
    ) -> String? {
        ChatSearchScrollCoordinator.highlightQuery(
            for: messageID,
            target: currentTarget,
            activeTargetID: activeSearchHighlightTargetID,
            activeMessageID: activeSearchHighlightMessageID
        )
    }

    func hasSearchInterruption(currentTarget: ChatSearchNavigationTarget?) -> Bool {
        currentTarget != nil || pendingSearchScrollTarget != nil
    }

    mutating func scheduleSearchNavigationIfNeeded(
        _ target: ChatSearchNavigationTarget?,
        sessionID: UUID
    ) -> Bool {
        guard let target, target.sessionID == sessionID else {
            clearNavigation()
            return false
        }

        pendingSearchScrollTarget = target
        activeSearchHighlightMessageID = target.messageID
        activeSearchHighlightTargetID = target.id
        return true
    }

    mutating func applySearchScrollDecision(_ decision: ChatSearchScrollDecision) {
        activeSearchHighlightMessageID = decision.messageID
        activeSearchHighlightTargetID = decision.targetID
        pendingSearchScrollTarget = nil
    }

    mutating func clearNavigation() {
        pendingSearchScrollTarget = nil
        activeSearchHighlightMessageID = nil
        activeSearchHighlightTargetID = nil
    }

    mutating func prepareScrollToBottomAfterSend() {
        pendingSearchScrollTarget = nil
    }
}

@MainActor
final class ChatScrollStateStorage {
    var value = ChatScrollState()
    var hasUserScrolled = false
    var isFollowingBottom = true
    var isUserScrollActive = false
    var measuredHistoryAnchor: ChatHistoryAnchor?
    var retainedHistoryAnchor: ChatHistoryAnchor?
    var searchScrollDecision: ChatSearchScrollDecision?
    var animateSearchScroll = false
    var lastSearchScrollOffset: CGFloat?
    var latestViewportMetrics: ChatScrollViewportMetrics?
}
