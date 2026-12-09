//
//  ChatViewSupport.swift
//  Mallow
//
//  Created by Codex on 2026.06.13.
//

import SwiftUI
import Foundation

/// Wrapper that invalidates the view only when the equatable value changes.
@MainActor
struct EquatableRender<Value: Equatable & Sendable, Content: View>: View, Equatable {
    nonisolated static func == (lhs: EquatableRender<Value, Content>, rhs: EquatableRender<Value, Content>) -> Bool {
        lhs.value == rhs.value
    }

    nonisolated let value: Value
    let content: () -> Content
    var body: some View { content() }
}

/// Equatable key for message rendering that keeps only UI-relevant fields.
struct VoiceMessageEqKey: Equatable, Sendable {
    let id: UUID
    let isUser: Bool
    let isActive: Bool
    let imageAttachmentsFP: Int
    let branchRenderEpoch: Int
    let showActionButtons: Bool
    let layoutWidth: CGFloat
    let contentFP: ContentFingerprint
    let inlineErrorFP: ContentFingerprint?
    let inlineLoading: Bool
    let inlineRetryAttempt: Int?
    let inlineRetryLastError: String?
    let inlineLongWaitNotice: ChatStreamLongWaitNotice?
    let toolActivityPlacements: [ChatToolActivityPlacement]
    let developerModeEnabled: Bool
    let searchHighlightID: UUID?
}

struct TextSelectionSheetItem: Identifiable {
    let id = UUID()
    let text: String
}

enum ChatAlert: Identifiable {
    case startVoiceModeInterrupt
    case unsupportedImageSend
    case unsupportedImageBranchRestart(ChatBranchRestartConfirmation)
    case deleteQueuedDraft(UUID)

    var id: String {
        switch self {
        case .startVoiceModeInterrupt:
            return "startVoiceModeInterrupt"
        case .unsupportedImageSend:
            return "unsupportedImageSend"
        case .unsupportedImageBranchRestart(let confirmation):
            return "unsupportedImageBranchRestart-\(confirmation.intent.messageID.uuidString)"
        case .deleteQueuedDraft(let draftID):
            return "deleteQueuedDraft-\(draftID.uuidString)"
        }
    }
}

extension String {
    var nilIfBlank: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

extension View {
    @ViewBuilder
    func adaptiveDetailPopoverOrSheet<Item: Identifiable, DetailContent: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> DetailContent
    ) -> some View {
        #if os(macOS)
        popover(item: item, content: content)
        #else
        sheet(item: item) { value in
            content(value)
                .adaptiveDetailSheetStyle()
        }
        #endif
    }

    @ViewBuilder
    func adaptiveDetailPopoverOrSheet<DetailContent: View>(
        isPresented: Binding<Bool>,
        arrowEdge: Edge = .top,
        @ViewBuilder content: @escaping () -> DetailContent
    ) -> some View {
        #if os(macOS)
        popover(isPresented: isPresented, arrowEdge: arrowEdge, content: content)
        #else
        sheet(isPresented: isPresented) {
            content()
                .adaptiveDetailSheetStyle()
        }
        #endif
    }

    @ViewBuilder
    private func adaptiveDetailSheetStyle() -> some View {
        #if os(iOS)
        presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        #elseif os(visionOS)
        presentationDragIndicator(.visible)
        #else
        self
        #endif
    }
}
