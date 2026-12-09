//
//  ChatComposerSupportingViews.swift
//  Mallow
//
//  Created by Codex on 2026.06.13.
//

#if os(iOS) || os(macOS) || os(visionOS)
import SwiftUI

@MainActor
struct ChatComposerPanel: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var composerTextState: ChatComposerTextState
    @ObservedObject var imageImportDriver: ChatImageAttachmentImportDriver

    @Binding var textFieldHeight: CGFloat
    @Binding var activeAlert: ChatAlert?

    let inputFocused: FocusState<Bool>.Binding
    let inputOverflow: Bool
    let layoutMetrics: ChatComposerLayoutMetrics
    let supportsImageInput: Bool
    let thinkingCapability: ModelThinkingCapability?
    let thinkingOption: ModelThinkingOption?
    let errorCenter: AppErrorCenter
    let onOpenFullScreenComposer: () -> Void
    let onOverflowChange: (Bool) -> Void
    let onFocusInput: () -> Void
    let onBlurInput: () -> Void
    let onSendDraft: (UUID) -> Bool
    let onQueueDraft: () -> Bool
    let onCancelGeneration: () -> Void
    let onSend: () -> Bool
    let onStartRealtimeVoice: () -> Void

    private var userMessageBinding: Binding<String> {
        Binding(
            get: { composerTextState.text },
            set: composerTextState.updateFromEditor(_:)
        )
    }

    private var canSendDraft: Bool {
        !composerTextState.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !viewModel.pendingImageAttachments.isEmpty
    }

    private var remainingAttachmentSlots: Int {
        imageImportDriver.remainingSlots(for: viewModel)
    }

    var body: some View {
        AppLiquidGlassContainer(spacing: InputMetrics.composerRowSpacing) {
            HStack(alignment: .bottom, spacing: InputMetrics.composerRowSpacing) {
                if supportsImageInput {
                    attachmentButton
                }

                inputBar
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.easeInOut(duration: 0.18), value: viewModel.isEditing)
    }

    private var inputBar: some View {
        VStack(spacing: 0) {
            if layoutMetrics.hasComposerSupportingContent {
                supportingPanel
                    .transition(.move(edge: .bottom).combined(with: .opacity))

                Divider()
                    .overlay(ChatTheme.separator.opacity(0.5))
                    .padding(.horizontal, 12)
            }

            inputRow
                .padding(.vertical, layoutMetrics.composerOuterVerticalPadding)
                .padding(.leading, layoutMetrics.composerPanelHorizontalPadding)
                .padding(.trailing, 10)
        }
        .appChromedContainer(
            cornerRadius: layoutMetrics.composerBarCornerRadius,
            shadowOpacity: 0.28
        )
    }

    private var inputRow: some View {
        HStack(alignment: .center, spacing: InputMetrics.composerRowSpacing) {
            AutoSizingTextEditor(
                text: userMessageBinding,
                height: $textFieldHeight.animation(composerTextState.text.isEmpty ? ChatScrollContentMotion.animation : nil),
                externalTextRevision: composerTextState.externalRevision,
                placeholder: NSLocalizedString("CHAT_INPUT_PLACEHOLDER", value: "Type your message...", comment: "Chat composer placeholder"),
                maxLines: platformMaxLines(),
                allowsImagePasting: supportsImageInput,
                maxPastedImages: remainingAttachmentSlots,
                onOverflowChange: onOverflowChange,
                onCommit: { _ = onSend() },
                onPasteImages: { payloads in
                    imageImportDriver.importPastedImages(
                        payloads,
                        viewModel: viewModel,
                        errorCenter: errorCenter,
                        focusInput: onFocusInput
                    )
                }
            )
            .focused(inputFocused)
            .frame(maxWidth: .infinity)
            .frame(height: textFieldHeight)
            .padding(.vertical, InputMetrics.composerOuterV)
            .padding(.leading, InputMetrics.composerOuterLeading)
            .padding(.trailing, 6)
            .overlay(alignment: .topTrailing) {
                #if os(iOS) || os(tvOS)
                if inputOverflow {
                    Button(action: onOpenFullScreenComposer) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                    .padding(.trailing, 8)
                    .accessibilityLabel(LocalizedStringResource("EDITOR_ACTION_OPEN_FULLSCREEN", defaultValue: "Open full screen editor"))
                }
                #endif
            }
            .frame(maxWidth: .infinity)

            trailingButton
        }
    }

    @ViewBuilder
    private var supportingPanel: some View {
        VStack(spacing: layoutMetrics.composerSupportSectionSpacing) {
            if viewModel.isEditingComposerDraft {
                ChatEditingAccessory(
                    accessoryTapSize: layoutMetrics.composerAccessoryTapSize,
                    onCancel: {
                        viewModel.cancelEditing()
                        onBlurInput()
                    }
                )
            }

            if !viewModel.queuedDrafts.isEmpty {
                ChatQueuedDraftStrip(
                    drafts: viewModel.queuedDrafts,
                    rowHeight: layoutMetrics.queuedDraftRowHeight,
                    stripHeight: layoutMetrics.queuedDraftHeight,
                    accessoryTapSize: layoutMetrics.composerAccessoryTapSize,
                    onMove: viewModel.moveQueuedDrafts,
                    onDelete: { activeAlert = .deleteQueuedDraft($0) },
                    onEdit: { draftID in
                        viewModel.editQueuedDraft(id: draftID)
                        onFocusInput()
                    },
                    onSend: { _ = onSendDraft($0) }
                )
            }

            if let thinkingCapability, thinkingCapability.isConfigurable {
                ChatThinkingControl(
                    capability: thinkingCapability,
                    currentOption: thinkingOption,
                    height: layoutMetrics.thinkingControlHeight,
                    onSelectOption: viewModel.setCurrentThinkingOption(_:)
                )
            }

            if !viewModel.pendingImageAttachments.isEmpty {
                ChatImageAttachmentStrip(
                    attachments: viewModel.pendingImageAttachments,
                    removable: true,
                    maxItemSize: 72,
                    onPreview: imageImportDriver.presentPendingAttachmentPreview(_:),
                    onRemove: { attachment in
                        viewModel.removePendingImageAttachment(id: attachment.id)
                    }
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, layoutMetrics.composerSupportTopPadding)
        .padding(.bottom, layoutMetrics.composerSupportBottomPadding)
        .padding(.horizontal, layoutMetrics.composerSupportHorizontalPadding)
    }

    private var attachmentButton: some View {
        ChatComposerAttachmentButton(
            supportsImageInput: supportsImageInput,
            buttonDiameter: layoutMetrics.composerAttachmentButtonDiameter,
            glyphSize: layoutMetrics.composerAttachmentGlyphSize,
            defaultMainBarHeight: layoutMetrics.composerDefaultMainBarHeight,
            remainingSlots: remainingAttachmentSlots,
            onLimitReached: {
                imageImportDriver.presentImageAttachmentLimitNotice(errorCenter: errorCenter)
            },
            onTakePhoto: {
                imageImportDriver.presentSystemCameraCapture(errorCenter: errorCenter)
            },
            onChoosePhotos: { imageImportDriver.showPhotoPicker = true },
            onChooseFiles: { imageImportDriver.showFileImporter = true }
        )
    }

    private var trailingButton: some View {
        ChatComposerTrailingButton(
            isLoading: viewModel.isLoading,
            isPriming: viewModel.isPriming,
            canSendDraft: canSendDraft,
            isModelReady: viewModel.isModelReady,
            buttonHeight: layoutMetrics.floatingInputButtonHeight,
            trackHeight: layoutMetrics.composerDefaultTrailingButtonTrackHeight,
            onQueueDraft: { _ = onQueueDraft() },
            onCancelGeneration: onCancelGeneration,
            onSend: { _ = onSend() },
            onStartRealtimeVoice: onStartRealtimeVoice
        )
    }
}
#endif
