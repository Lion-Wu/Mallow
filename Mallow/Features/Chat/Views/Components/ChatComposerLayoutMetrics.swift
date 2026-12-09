//
//  ChatComposerLayoutMetrics.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import SwiftUI

struct ChatComposerLayoutMetrics: Equatable {
    let textFieldHeight: CGFloat
    let pendingAttachmentCount: Int
    let queuedDraftCount: Int
    let hasQueuedDrafts: Bool
    let isEditingComposerDraft: Bool
    let hasConfigurableThinking: Bool

    #if os(visionOS)
    let messageListHorizontalPadding: CGFloat = 20
    let messageListTopPadding: CGFloat = 18
    let messageListBottomInset: CGFloat = 18
    let composerBottomPadding: CGFloat = 24
    let composerOuterVerticalPadding: CGFloat = 6
    let composerPanelHorizontalPadding: CGFloat = 16
    let composerBarCornerRadius: CGFloat = 28
    let composerSupportSectionSpacing: CGFloat = 10
    let composerSupportTopPadding: CGFloat = 12
    let composerSupportBottomPadding: CGFloat = 10
    let composerSupportHorizontalPadding: CGFloat = 14
    let composerAccessoryTapSize: CGFloat = 28
    let scrollButtonSize: CGFloat = 34
    let floatingPanelHorizontalInset: CGFloat = 24
    #elseif os(iOS) || os(tvOS)
    let messageListHorizontalPadding: CGFloat = 8
    let messageListTopPadding: CGFloat = 12
    let messageListBottomInset: CGFloat = 14
    let composerBottomPadding: CGFloat = 8
    let composerOuterVerticalPadding: CGFloat = 4
    let composerPanelHorizontalPadding: CGFloat = 12
    let composerBarCornerRadius: CGFloat = 24
    let composerSupportSectionSpacing: CGFloat = 8
    let composerSupportTopPadding: CGFloat = 8
    let composerSupportBottomPadding: CGFloat = 6
    let composerSupportHorizontalPadding: CGFloat = 10
    let composerAccessoryTapSize: CGFloat = 32
    let scrollButtonSize: CGFloat = 40
    let floatingPanelHorizontalInset: CGFloat = 16
    #else
    let messageListHorizontalPadding: CGFloat = 16
    let messageListTopPadding: CGFloat = 12
    let messageListBottomInset: CGFloat = 12
    let composerBottomPadding: CGFloat = 14
    let composerOuterVerticalPadding: CGFloat = 2
    let composerPanelHorizontalPadding: CGFloat = 12
    let composerBarCornerRadius: CGFloat = 24
    let composerSupportSectionSpacing: CGFloat = 8
    let composerSupportTopPadding: CGFloat = 8
    let composerSupportBottomPadding: CGFloat = 6
    let composerSupportHorizontalPadding: CGFloat = 10
    let composerAccessoryTapSize: CGFloat = 28
    let scrollButtonSize: CGFloat = 34
    let floatingPanelHorizontalInset: CGFloat = 16
    #endif

    let queuedDraftRowHeight: CGFloat = 32
    let composerAttachmentGlyphSize: CGFloat = 17

    var floatingInputButtonHeight: CGFloat {
        textFieldHeight + InputMetrics.composerOuterV * 2
    }

    var composerDefaultTrailingButtonTrackHeight: CGFloat {
        InputMetrics.defaultHeight + InputMetrics.composerOuterV * 2
    }

    var composerDefaultMainBarHeight: CGFloat {
        InputMetrics.defaultHeight + InputMetrics.composerOuterV * 2 + composerOuterVerticalPadding * 2
    }

    var composerAttachmentButtonDiameter: CGFloat {
        composerDefaultMainBarHeight
    }

    var thinkingControlHeight: CGFloat {
        hasConfigurableThinking ? 34 : 0
    }

    var queuedDraftHeight: CGFloat {
        hasQueuedDrafts ? CGFloat(queuedDraftCount) * queuedDraftRowHeight + 2 : 0
    }

    var hasComposerSupportingContent: Bool {
        isEditingComposerDraft
            || hasQueuedDrafts
            || hasConfigurableThinking
            || pendingAttachmentCount > 0
    }
}
