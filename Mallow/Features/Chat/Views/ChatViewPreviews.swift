//
//  ChatViewPreviews.swift
//  Mallow
//
//  Created by Codex on 2026.06.13.
//

import SwiftUI
import SwiftData
import Foundation

private struct ChatPreviewHost: View {
    private let settingsManager: SettingsManager
    private let speechManager: SpeechInputManager
    private let overlayVM: MallowOverlayViewModel
    private let sessionsVM: ChatSessionsViewModel
    private let viewModel: ChatViewModel

    @MainActor
    init(
        selectedModel: String? = nil,
        configure: (ChatViewModel) -> Void = { _ in }
    ) {
        let settingsManager = SettingsManager.shared
        if let selectedModel {
            settingsManager.updateChatSettings(apiURL: settingsManager.chatSettings.apiURL, selectedModel: selectedModel)
        }
        self.settingsManager = settingsManager

        let speechManager = SpeechInputManager()
        self.speechManager = speechManager
        self.overlayVM = MallowOverlayViewModel(
            speechInputManager: speechManager,
            audioManager: GlobalAudioManager.shared,
            errorCenter: AppErrorCenter.shared,
            settingsManager: settingsManager,
            reachabilityMonitor: ServerReachabilityMonitor.shared
        )
        self.sessionsVM = ChatSessionsViewModel(
            settingsManager: settingsManager,
            reachability: ServerReachabilityMonitor.shared,
            audioManager: GlobalAudioManager.shared
        )
        let viewModel = ChatViewModel(
            chatSession: ChatSession(),
            settingsManager: settingsManager,
            reachability: ServerReachabilityMonitor.shared,
            audioManager: GlobalAudioManager.shared
        )
        configure(viewModel)
        self.viewModel = viewModel
    }

    var body: some View {
        ChatView(viewModel: viewModel)
            .modelContainer(for: [ChatSession.self, ChatMessage.self, AppSettings.self], inMemory: true)
            .environmentObject(GlobalAudioManager.shared)
            .environmentObject(settingsManager)
            .environmentObject(sessionsVM)
            .environmentObject(speechManager)
            .environmentObject(overlayVM)
            .environmentObject(AppErrorCenter.shared)
    }
}

#Preview {
    ChatPreviewHost()
}

#Preview("Composer With Attachment", traits: .fixedLayout(width: 900, height: 240)) {
    ChatPreviewHost(selectedModel: "gpt-5")
}

#Preview("Composer With Supporting Content", traits: .fixedLayout(width: 900, height: 340)) {
    ChatPreviewHost(selectedModel: "gpt-5") { viewModel in
        viewModel.userMessage = "待发送的草稿"
        _ = viewModel.enqueueCurrentDraft()
        viewModel.pendingImageAttachments = [
            ChatImageAttachment(
                mimeType: "image/png",
                data: Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jW7QAAAAASUVORK5CYII=") ?? Data()
            )
        ]
        viewModel.userMessage = "正在编辑的消息"
        viewModel.editingBaseMessageID = UUID()
    }
}
