//
//  ChatView+Content.swift
//  Mallow
//
//  Created by OpenAI on 2026.06.14.
//

import SwiftUI
#if os(iOS) || os(macOS) || os(visionOS)
import PhotosUI
import UniformTypeIdentifiers
import QuickLook
#endif

extension ChatView {
    var body: some View {
        chatViewContent
    }

    @ViewBuilder
    var chatViewContent: some View {
#if os(iOS) || os(macOS) || os(visionOS)
        observedChatView
            .contentShape(Rectangle())
            .overlay {
                ChatImageDropOverlay(isPresented: imageImportDriver.isDropTargeted && currentModelSupportsImageInput)
            }
            .onDrop(
                of: imageImportDriver.acceptedDropTypeIdentifiers,
                delegate: ImageAttachmentDropDelegate(
                    isEnabled: currentModelSupportsImageInput,
                    isTargeted: $imageImportDriver.isDropTargeted,
                    suppressionState: $imageImportDriver.dropSuppressionState,
                    acceptedTypeIdentifiers: imageImportDriver.acceptedDropTypeIdentifiers,
                    filterProviders: { $0.filter(ChatImageAttachmentImporter.itemProviderMayContainImage) },
                    importProviders: { providers in
                        imageImportDriver.importDroppedImageProviders(
                            providers,
                            viewModel: viewModel,
                            errorCenter: errorCenter,
                            focusInput: { isInputFocused = true }
                        )
                    }
                )
            )
#else
        observedChatView
#endif
    }

    var observedChatView: some View {
        presentationManagedChatView
            .onReceive(viewModel.messageContentDidChange, perform: handleMessageContentUpdate)
            .onReceive(viewModel.messageStructureDidChange) {
                refreshVisibleMessages()
            }
            .onReceive(viewModel.branchDidChange) {
                branchRenderEpoch &+= 1
                handleBranchTransition()
            }
            .onChange(of: viewModel.isLoading, initial: false, handleLoadingChange)
            .onChange(of: viewModel.chatSession.id) { _, _ in
                MessageRenderCache.shared.clear()
                resetResponseHaptics()
                textFieldHeight = InputMetrics.defaultHeight
                inputOverflow = false
                handleSessionTransition()
            }
            .onChange(of: viewModel.chatSession.messages.count) { _, _ in
                refreshVisibleMessages()
            }
            .onChange(of: viewModel.editingBaseMessageID) { _, _ in
                refreshVisibleMessages()
            }
            .onChange(of: chatSessionsViewModel.searchNavigationTarget) { _, newTarget in
                scheduleSearchNavigationIfNeeded(newTarget)
            }
            .onChange(of: visibleMessageCount) { _, _ in
                handleVisibleMessageCountChange()
            }
            .onChange(of: initialRenderCoordinator.isReady) { _, isReady in
                if isReady {
                    handleInitialContentReady()
                }
            }
    }

    var presentationManagedChatView: some View {
        platformPresentations(for: lifecycleManagedChatView)
            .alert(item: $activeAlert, content: makeAlert(for:))
            .alert(
                "CHAT_MODEL_IMAGE_INPUT_UNSUPPORTED",
                isPresented: Binding(
                    get: { viewModel.pendingUnsupportedImageQueuedDraftID != nil },
                    set: { isPresented in
                        if !isPresented {
                            viewModel.dismissUnsupportedImageConfirmationForQueuedDraft()
                        }
                    }
                )
            ) {
                unsupportedQueuedDraftAlertButtons
            } message: {
                unsupportedQueuedDraftAlertMessage
            }
    }

    @ViewBuilder
    private func platformPresentations<Content: View>(for content: Content) -> some View {
        #if os(iOS) || os(tvOS)
        let composerPresented = content.fullScreenCover(isPresented: $showFullScreenComposer) {
            FullScreenComposer(
                text: Binding(
                    get: { viewModel.userMessage },
                    set: { viewModel.userMessage = $0 }
                ),
                onDone: { isInputFocused = true }
            )
        }
        #else
        let composerPresented = content
        #endif

        #if os(iOS)
        let cameraPresented = composerPresented.fullScreenCover(isPresented: $imageImportDriver.showSystemCameraCapture) {
            SystemCameraCapturePicker(
                isPresented: $imageImportDriver.showSystemCameraCapture,
                onCapture: handleCapturedPhoto,
                onFailure: { imageImportDriver.presentCameraCaptureFailureNotice(errorCenter: errorCenter) }
            )
            .ignoresSafeArea()
        }
        let textSelectionPresented = cameraPresented.fullScreenCover(item: $textSelectionSheetItem) { item in
            TextSelectionSheet(text: item.text)
        }
        imageImportPresentations(for: textSelectionPresented)
        #elseif os(macOS)
        let cameraPresented = composerPresented.sheet(isPresented: $imageImportDriver.showSystemCameraCapture) {
            MacCameraCaptureSheet(
                onCapture: { data in
                    handleCapturedPhoto(data)
                    imageImportDriver.showSystemCameraCapture = false
                },
                onFailure: { imageImportDriver.presentCameraCaptureFailureNotice(errorCenter: errorCenter) },
                onDismiss: { imageImportDriver.showSystemCameraCapture = false }
            )
        }
        let textSelectionPresented = cameraPresented.sheet(item: $textSelectionSheetItem) { item in
            TextSelectionSheet(text: item.text)
        }
        imageImportPresentations(for: textSelectionPresented)
        #else
        let textSelectionPresented = composerPresented.sheet(item: $textSelectionSheetItem) { item in
            TextSelectionSheet(text: item.text)
        }
        imageImportPresentations(for: textSelectionPresented)
        #endif
    }

    @ViewBuilder
    private func imageImportPresentations<Content: View>(for content: Content) -> some View {
        #if os(iOS) || os(macOS) || os(visionOS)
        content
            .photosPicker(
                isPresented: $imageImportDriver.showPhotoPicker,
                selection: $imageImportDriver.pickedPhotoItems,
                maxSelectionCount: max(1, imageImportDriver.remainingSlots(for: viewModel)),
                matching: .images
            )
            .fileImporter(
                isPresented: $imageImportDriver.showFileImporter,
                allowedContentTypes: [.image],
                allowsMultipleSelection: true
            ) { result in
                imageImportDriver.importSelectedImageFiles(
                    result,
                    viewModel: viewModel,
                    errorCenter: errorCenter,
                    focusInput: { isInputFocused = true }
                )
            }
            .onChange(of: imageImportDriver.pickedPhotoItems) { _, newItems in
                imageImportDriver.importPickedPhotoItems(
                    newItems,
                    viewModel: viewModel,
                    errorCenter: errorCenter,
                    focusInput: { isInputFocused = true }
                )
            }
            .quickLookPreview($imageImportDriver.pendingPreviewFileURL)
            .onChange(of: imageImportDriver.pendingPreviewFileURL) { oldValue, newValue in
                guard oldValue != newValue else { return }
                ChatImageQuickLookSupport.cleanupTemporaryPreviewURL(oldValue)
            }
        #else
        content
        #endif
    }

    #if os(iOS) || os(macOS)
    private func handleCapturedPhoto(_ data: Data) {
        imageImportDriver.importCapturedPhotoData(
            data,
            viewModel: viewModel,
            errorCenter: errorCenter,
            focusInput: { isInputFocused = true }
        )
    }
    #endif

    @ViewBuilder
    private var unsupportedQueuedDraftAlertButtons: some View {
        Button("COMMON_ACTION_CANCEL", role: .cancel) {
            viewModel.dismissUnsupportedImageConfirmationForQueuedDraft()
        }

        Button("MESSAGE_ACTION_EDIT") {
            guard let draftID = viewModel.pendingUnsupportedImageQueuedDraftID else { return }
            viewModel.dismissUnsupportedImageConfirmationForQueuedDraft()
            viewModel.editQueuedDraft(id: draftID)
            isInputFocused = true
        }

        if let draftID = viewModel.pendingUnsupportedImageQueuedDraftID,
           viewModel.queuedDraftCanSendAsTextOnly(id: draftID) {
            Button("COMMON_ACTION_CONTINUE", role: .destructive) {
                guard let queuedDraftID = viewModel.pendingUnsupportedImageQueuedDraftID else { return }
                viewModel.dismissUnsupportedImageConfirmationForQueuedDraft()
                if !sendQueuedDraftImmediately(queuedDraftID, ignoringUnsupportedImageInputs: true) {
                    publishNothingToSendAfterDroppingImages()
                }
            }
        } else {
            Button(LocalizedStringResource("COMMON_ACTION_DELETE", defaultValue: "Delete"), role: .destructive) {
                guard let draftID = viewModel.pendingUnsupportedImageQueuedDraftID else { return }
                viewModel.dismissUnsupportedImageConfirmationForQueuedDraft()
                viewModel.removeQueuedDraft(id: draftID)
            }
        }
    }

    private var unsupportedQueuedDraftAlertMessage: some View {
        Group {
            if let draftID = viewModel.pendingUnsupportedImageQueuedDraftID,
               viewModel.queuedDraftCanSendAsTextOnly(id: draftID) {
                Text("CHAT_CONTINUE_TEXT_ONLY")
            } else {
                Text("CHAT_IMAGE_ONLY_EDIT_WARNING")
            }
        }
    }

    private func makeAlert(for alert: ChatAlert) -> Alert {
        switch alert {
        case .startVoiceModeInterrupt:
            return Alert(
                title: Text("VOICE_OTHER_TASKS_RUNNING"),
                message: Text("VOICE_INTERRUPT_TASKS_DESCRIPTION"),
                primaryButton: .destructive(Text("COMMON_ACTION_CONTINUE")) {
                    interruptAllActivitiesForVoiceModeStart()
                    startRealtimeVoiceOverlay()
                },
                secondaryButton: .cancel()
            )
        case .unsupportedImageSend:
            return Alert(
                title: Text("CHAT_MODEL_IMAGE_INPUT_UNSUPPORTED"),
                message: Text("CHAT_CONTINUE_TEXT_ONLY"),
                primaryButton: .destructive(Text("COMMON_ACTION_CONTINUE")) {
                    if !performSend(ignoringUnsupportedImageInputs: true) {
                        publishNothingToSendAfterDroppingImages()
                    }
                },
                secondaryButton: .cancel()
            )
        case .unsupportedImageBranchRestart(let confirmation):
            if confirmation.canContinueTextOnly {
                return Alert(
                    title: Text("CHAT_MODEL_IMAGE_INPUT_UNSUPPORTED"),
                    message: Text("CHAT_CONTINUE_TEXT_ONLY"),
                    primaryButton: .destructive(Text("COMMON_ACTION_CONTINUE")) {
                        handleBranchRestartResult(viewModel.continueBranchRestart(confirmation.intent))
                        triggerTextHaptic(.lightTap)
                    },
                    secondaryButton: .cancel()
                )
            }
            return Alert(
                title: Text("CHAT_MODEL_IMAGE_INPUT_UNSUPPORTED"),
                message: Text("CHAT_IMAGE_ONLY_RETRY_WARNING"),
                primaryButton: .default(Text("MESSAGE_ACTION_EDIT")) {
                    if viewModel.beginEditUserMessage(id: confirmation.userMessageID) {
                        isInputFocused = true
                    }
                },
                secondaryButton: .cancel()
            )
        case .deleteQueuedDraft(let draftID):
            return Alert(
                title: Text("MESSAGE_DELETE_CONFIRMATION"),
                message: Text("MESSAGE_DELETE_DESCRIPTION"),
                primaryButton: .destructive(Text(LocalizedStringResource("COMMON_ACTION_DELETE", defaultValue: "Delete"))) {
                    viewModel.removeQueuedDraft(id: draftID)
                },
                secondaryButton: .cancel()
            )
        }
    }

    var lifecycleManagedChatView: some View {
        layoutDecoratedChatView
            .onAppear(perform: handleChatViewAppear)
            .onDisappear(perform: handleChatViewDisappear)
    }

    var layoutDecoratedChatView: some View {
        mainChatLayout
            .modifier(ChatViewChromeModifier(
                layoutMetrics: layoutMetrics,
                availableMessageWidth: availableMessageWidth,
                showScrollToBottomButton: showScrollToBottomButton,
                notices: errorCenter.notices,
                onDismissNotice: errorCenter.dismiss(_:),
                composer: { floatingInputPanel },
                scrollToBottomButton: { scrollToBottomButton }
            ))
    }

    var mainChatLayout: some View {
        ChatConversationLayout(
            audioManager: audioManager,
            scrollPosition: $scrollPosition,
            navigationTitle: viewModel.chatSession.displayTitle,
            isInitialContentReady: initialRenderCoordinator.isReady,
            isVoiceOverlayPresented: voiceOverlayVM.isPresented,
            shouldDisplayAudioPlayer: shouldDisplayAudioPlayer,
            messageList: { chatMessageList() },
            hydrationMask: { hydrationMaskView },
            onScrollMetricsChange: updateScrollMetrics(_:),
            onScrollPhaseChange: handleScrollPhaseChange(_:),
            onAccessibilityScroll: handleAccessibilityScroll(_:),
            onDismissKeyboard: { isInputFocused = false },
            onWidthChange: updateAvailableMessageWidth(_:),
            onScrollViewAppear: handleScrollViewAppear
        )
        .environment(\.chatInitialRenderCoordinator, initialRenderCoordinator)
        .environment(\.markdownViewportCoordinator, markdownViewportCoordinator)
        .task(id: isHydratingSession) {
            let presentationGeneration = initialRenderCoordinator.generation
            guard !isHydratingSession else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            initialRenderCoordinator.finishCollecting(
                generation: presentationGeneration
            )
        }
    }

    var floatingInputPanel: some View {
        ChatComposerPanel(
            viewModel: viewModel,
            composerTextState: viewModel.composerTextState,
            imageImportDriver: imageImportDriver,
            textFieldHeight: $textFieldHeight,
            activeAlert: $activeAlert,
            inputFocused: $isInputFocused,
            inputOverflow: inputOverflow,
            layoutMetrics: layoutMetrics,
            supportsImageInput: currentModelSupportsImageInput,
            thinkingCapability: currentModelThinkingCapability,
            thinkingOption: currentThinkingOption,
            errorCenter: errorCenter,
            onOpenFullScreenComposer: { showFullScreenComposer = true },
            onOverflowChange: handleOverflowChange,
            onFocusInput: { isInputFocused = true },
            onBlurInput: { isInputFocused = false },
            onSendDraft: { sendQueuedDraftImmediately($0) },
            onQueueDraft: { queueCurrentDraftIfPossible() },
            onCancelGeneration: {
                resetResponseHaptics()
                viewModel.cancelCurrentRequest()
                triggerTextHaptic(.warning)
            },
            onSend: sendIfPossible,
            onStartRealtimeVoice: openRealtimeVoiceOverlay
        )
    }

    var scrollToBottomButton: some View {
        ChatScrollToBottomButton(size: layoutMetrics.scrollButtonSize) {
            scrollToBottom()
        }
    }

    func chatMessageList() -> some View {
        ChatMessageList(
            visibleMessageController: visibleMessageController,
            presentation: visibleMessageController.presentation,
            historyAnchorMessageID: historyAnchorMessageID,
            branchRenderEpoch: branchRenderEpoch,
            isLoading: viewModel.isLoading,
            streamingAssistantMessageID: viewModel.streamingAssistantMessageID,
            isPriming: viewModel.isPriming,
            isToolContinuationLoading: viewModel.isToolContinuationLoading,
            isRetrying: viewModel.isRetrying,
            retryAttempt: viewModel.retryAttempt,
            retryLastError: viewModel.retryLastError,
            longWaitNotice: viewModel.longWaitNotice,
            messageToolActivities: viewModel.messageToolActivities,
            messageToolActivityPlacements: viewModel.messageToolActivityPlacements,
            developerModeEnabled: settingsManager.developerModeEnabled,
            activeSearchHighlightTargetID: scrollInteractionState.activeSearchHighlightTargetID,
            availableMessageWidth: availableMessageWidth,
            messageListBottomInset: layoutMetrics.messageListBottomInset,
            horizontalPadding: layoutMetrics.messageListHorizontalPadding,
            topPadding: layoutMetrics.messageListTopPadding,
            isInitialContentReady: initialRenderCoordinator.isReady,
            searchHighlightQuery: searchHighlightQuery(for:),
            onSelectText: showSelectTextSheet(with:),
            onRegenerate: { message in
                handleBranchRestartResult(viewModel.regenerateSystemMessage(message))
                triggerTextHaptic(.lightTap)
            },
            onEditUserMessage: { message in
                viewModel.beginEditUserMessage(message)
                isInputFocused = true
            },
            onSwitchVersion: viewModel.switchToMessageVersion,
            onRetry: { message in
                handleBranchRestartResult(viewModel.retry(afterErrorMessage: message))
                triggerTextHaptic(.lightTap)
            },
            onLongWaitRetry: {
                viewModel.retryLongWaitingStream()
                triggerTextHaptic(.lightTap)
            },
            onAuthorizeTool: { requestID, allowed in
                viewModel.resolveToolAuthorization(requestID: requestID, allowed: allowed)
            }
        )
        .equatable()
        .environmentObject(viewModel)
    }

    func handleOverflowChange(_ overflow: Bool) {
        let shouldShowEditorExpander = overflow
        if shouldShowEditorExpander != inputOverflow {
            DispatchQueue.main.async {
                inputOverflow = shouldShowEditorExpander
            }
        }
    }

    func handleBranchRestartResult(_ result: ChatBranchRestartRequestResult) {
        didTriggerResponseStartHaptic = false
        switch result {
        case .started:
            expectAssistantResponseHaptics = true
        case .requiresUnsupportedImageConfirmation(let confirmation):
            expectAssistantResponseHaptics = false
            activeAlert = .unsupportedImageBranchRestart(confirmation)
        case .unavailable:
            expectAssistantResponseHaptics = false
        }
    }

    func showSelectTextSheet(with text: String) {
        let selectionText = text
        guard !selectionText.isEmpty else { return }

        // Presenting a sheet directly from a context menu action is unreliable; schedule for next run loop.
        DispatchQueue.main.async {
            textSelectionSheetItem = TextSelectionSheetItem(text: selectionText)
        }
    }

    var hydrationMaskView: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
