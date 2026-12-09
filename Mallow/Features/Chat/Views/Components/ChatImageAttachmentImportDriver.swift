//
//  ChatImageAttachmentImportDriver.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

#if os(iOS) || os(macOS) || os(visionOS)
import Foundation
import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

#if os(iOS)
import UIKit
#endif

@MainActor
final class ChatImageAttachmentImportDriver: ObservableObject {
    private enum ImportSource {
        case photoPicker
        case other
    }

    static let maximumAttachmentCount = ChatImageAttachmentLimits.maximumAttachmentCount

    @Published var showPhotoPicker = false
    @Published var showFileImporter = false
    @Published var pickedPhotoItems: [PhotosPickerItem] = []
    @Published var pendingPreviewFileURL: URL?
    @Published var showSystemCameraCapture = false
    @Published var isDropTargeted = false
    @Published var dropSuppressionState: ImageDropSuppressionState?

    private var previewTask: Task<Void, Never>?
    private var importTasks: [UUID: Task<Void, Never>] = [:]
    private var activePhotoImportID: UUID?

    var acceptedDropTypeIdentifiers: [String] {
        [UTType.image.identifier, UTType.fileURL.identifier]
    }

    func remainingSlots(for viewModel: ChatViewModel) -> Int {
        max(0, Self.maximumAttachmentCount - viewModel.pendingImageAttachments.count)
    }

    func presentPendingAttachmentPreview(_ attachment: ChatImageAttachment) {
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            let url = await ChatImageQuickLookSupport.prepareTemporaryPreviewURL(for: attachment)
            guard !Task.isCancelled, let self else {
                ChatImageQuickLookSupport.cleanupTemporaryPreviewURL(url)
                return
            }
            ChatImageQuickLookSupport.cleanupTemporaryPreviewURL(self.pendingPreviewFileURL)
            self.pendingPreviewFileURL = url
        }
    }

    func cleanupPendingPreview() {
        previewTask?.cancel()
        previewTask = nil
        ChatImageQuickLookSupport.cleanupTemporaryPreviewURL(pendingPreviewFileURL)
        pendingPreviewFileURL = nil
    }

    func cancelAll() {
        for task in importTasks.values {
            task.cancel()
        }
        importTasks.removeAll()
        activePhotoImportID = nil
    }

    func presentSystemCameraCapture(errorCenter: AppErrorCenter) {
        #if os(iOS)
        guard UIImagePickerController.isSourceTypeAvailable(.camera),
              UIImagePickerController.availableMediaTypes(for: .camera)?.contains(UTType.image.identifier) == true else {
            presentCameraUnavailableNotice(errorCenter: errorCenter)
            return
        }
        showSystemCameraCapture = true
        #elseif os(macOS)
        showSystemCameraCapture = true
        #else
        presentCameraUnavailableNotice(errorCenter: errorCenter)
        #endif
    }

    func importCapturedPhotoData(
        _ data: Data,
        viewModel: ChatViewModel,
        errorCenter: AppErrorCenter,
        focusInput: @escaping () -> Void
    ) {
        #if os(visionOS)
        _ = data
        _ = viewModel
        _ = focusInput
        presentCameraUnavailableNotice(errorCenter: errorCenter)
        #else
        guard viewModel.currentModelSupportsImageInput() else { return }
        guard !data.isEmpty else {
            presentCameraCaptureFailureNotice(errorCenter: errorCenter)
            return
        }
        guard acceptedLimit(for: 1, viewModel: viewModel, errorCenter: errorCenter) != nil else { return }

        startImageImport(
            viewModel: viewModel,
            errorCenter: errorCenter,
            focusInput: focusInput
        ) { limit in
            try await ChatImageAttachmentImporter.loadImageAttachments(from: [data], limit: limit)
        }
        #endif
    }

    func importPickedPhotoItems(
        _ items: [PhotosPickerItem],
        viewModel: ChatViewModel,
        errorCenter: AppErrorCenter,
        focusInput: @escaping () -> Void
    ) {
        guard !items.isEmpty,
              let limit = acceptedLimit(
                  for: items.count,
                  viewModel: viewModel,
                  errorCenter: errorCenter,
                  onRejected: { self.pickedPhotoItems.removeAll() }
              ) else { return }

        let snapshot = Array(items.prefix(limit))
        startImageImport(
            source: .photoPicker,
            cancelsEarlierPhotoImports: true,
            viewModel: viewModel,
            errorCenter: errorCenter,
            focusInput: focusInput
        ) { limit in
            try await ChatImageAttachmentImporter.loadImageAttachments(from: snapshot, limit: limit)
        }
    }

    func importSelectedImageFiles(
        _ result: Result<[URL], any Error>,
        viewModel: ChatViewModel,
        errorCenter: AppErrorCenter,
        focusInput: @escaping () -> Void
    ) {
        switch result {
        case .success(let urls):
            guard viewModel.currentModelSupportsImageInput(), !urls.isEmpty,
                  let limit = acceptedLimit(for: urls.count, viewModel: viewModel, errorCenter: errorCenter) else { return }
            let limitedURLs = Array(urls.prefix(limit))
            startImageImport(
                viewModel: viewModel,
                errorCenter: errorCenter,
                focusInput: focusInput
            ) { limit in
                try await ChatImageAttachmentImporter.loadImageAttachments(fromFileURLs: limitedURLs, limit: limit)
            }
        case .failure(let error):
            guard !ChatImageAttachmentImporter.isUserCancelledImageImport(error) else { return }
            errorCenter.publish(
                title: NSLocalizedString("CHAT_IMAGE_IMPORT_FAILED", value: "Image Import Failed", comment: "Title shown when importing selected image files fails"),
                message: error.localizedDescription,
                category: .textModel
            )
        }
    }

    func importDroppedImageProviders(
        _ providers: [NSItemProvider],
        viewModel: ChatViewModel,
        errorCenter: AppErrorCenter,
        focusInput: @escaping () -> Void
    ) {
        guard viewModel.currentModelSupportsImageInput(), !providers.isEmpty,
              let limit = acceptedLimit(for: providers.count, viewModel: viewModel, errorCenter: errorCenter) else { return }
        let limitedProviders = Array(providers.prefix(limit))
        startImageImport(
            viewModel: viewModel,
            errorCenter: errorCenter,
            focusInput: focusInput
        ) { limit in
            try await ChatImageAttachmentImporter.loadImageAttachments(fromItemProviders: limitedProviders, limit: limit)
        }
    }

    func importPastedImages(
        _ payloads: [Data],
        viewModel: ChatViewModel,
        errorCenter: AppErrorCenter,
        focusInput: @escaping () -> Void
    ) {
        guard viewModel.currentModelSupportsImageInput(),
              let limit = acceptedLimit(for: payloads.count, viewModel: viewModel, errorCenter: errorCenter) else { return }
        let limitedPayloads = Array(payloads.prefix(limit))
        startImageImport(
            viewModel: viewModel,
            errorCenter: errorCenter,
            focusInput: focusInput
        ) { limit in
            try await ChatImageAttachmentImporter.loadImageAttachments(from: limitedPayloads, limit: limit)
        }
    }

    func appendPendingImageAttachments(
        _ attachments: [ChatImageAttachment],
        viewModel: ChatViewModel,
        errorCenter: AppErrorCenter,
        focusInput: () -> Void
    ) {
        guard !attachments.isEmpty,
              let limit = acceptedLimit(for: attachments.count, viewModel: viewModel, errorCenter: errorCenter) else { return }
        let limitedAttachments = Array(attachments.prefix(limit))
        guard !limitedAttachments.isEmpty else { return }
        viewModel.pendingImageAttachments.append(contentsOf: limitedAttachments)
        focusInput()
    }

    func presentImageAttachmentLimitNotice(errorCenter: AppErrorCenter) {
        errorCenter.publish(
            title: NSLocalizedString("CHAT_TOO_MANY_IMAGES", value: "Too Many Images", comment: "Title shown when no more image attachments can be added"),
            message: String(
                format: NSLocalizedString(
                    "CHAT_IMAGE_LIMIT", value: "A message can include up to %lld image attachments.",
                    comment: "Shown when the user reaches the per-message image attachment cap"
                ),
                Int64(Self.maximumAttachmentCount)
            ),
            category: .textModel
        )
    }

    func presentImageAttachmentOverflowNotice(remainingSlots: Int, errorCenter: AppErrorCenter) {
        guard remainingSlots > 0 else {
            presentImageAttachmentLimitNotice(errorCenter: errorCenter)
            return
        }

        errorCenter.publish(
            title: NSLocalizedString("CHAT_TOO_MANY_IMAGES", value: "Too Many Images", comment: "Title shown when the user imports more images than the current draft can accept"),
            message: String(
                format: NSLocalizedString(
                    "CHAT_ADDITIONAL_IMAGE_LIMIT", value: "Additional images allowed in this message: %lld. Extra images were skipped.",
                    comment: "Shown when imported images exceed the remaining attachment slots in the current draft"
                ),
                Int64(remainingSlots)
            ),
            category: .textModel
        )
    }

    func presentCameraUnavailableNotice(errorCenter: AppErrorCenter) {
        errorCenter.publish(
            title: NSLocalizedString("CAMERA_UNAVAILABLE", value: "Camera Unavailable", comment: "Title shown when the device cannot present the system camera UI"),
            message: NSLocalizedString("CAMERA_CAPTURE_UNSUPPORTED", value: "This device does not support photo capture.", comment: "Shown when the current device cannot take photos with the system camera UI"),
            category: .textModel
        )
    }

    func presentCameraCaptureFailureNotice(errorCenter: AppErrorCenter) {
        errorCenter.publish(
            title: NSLocalizedString("CAMERA_CAPTURE_FAILED", value: "Camera Capture Failed", comment: "Title shown when the system camera UI returns no usable photo"),
            message: NSLocalizedString("CAMERA_PHOTO_IMPORT_FAILED", value: "The captured photo could not be imported.", comment: "Shown when a captured photo cannot be converted into an attachment"),
            category: .textModel
        )
    }

    private func acceptedLimit(
        for requestedCount: Int,
        viewModel: ChatViewModel,
        errorCenter: AppErrorCenter,
        onRejected: (() -> Void)? = nil
    ) -> Int? {
        let remaining = remainingSlots(for: viewModel)
        guard remaining > 0 else {
            onRejected?()
            presentImageAttachmentLimitNotice(errorCenter: errorCenter)
            return nil
        }
        let limit = min(max(0, requestedCount), remaining)
        if requestedCount > remaining {
            presentImageAttachmentOverflowNotice(remainingSlots: limit, errorCenter: errorCenter)
        }
        return limit
    }

    private func startImageImport(
        source: ImportSource = .other,
        cancelsEarlierPhotoImports: Bool = false,
        viewModel: ChatViewModel,
        errorCenter: AppErrorCenter,
        focusInput: @escaping () -> Void,
        _ loader: @escaping (Int) async throws -> [ChatImageAttachment]
    ) {
        let importLimit = remainingSlots(for: viewModel)
        guard importLimit > 0 else {
            if source == .photoPicker {
                pickedPhotoItems.removeAll()
                activePhotoImportID = nil
            }
            return
        }

        let importID = UUID()
        if cancelsEarlierPhotoImports, let activePhotoImportID {
            importTasks[activePhotoImportID]?.cancel()
            importTasks[activePhotoImportID] = nil
        }
        if source == .photoPicker {
            activePhotoImportID = importID
        }

        let task = Task(priority: .utility) { @MainActor [weak self, viewModel, errorCenter] in
            let imported: [ChatImageAttachment]
            do { imported = try await loader(importLimit) }
            catch {
                guard let self else { return }
                self.finishImportTask(id: importID)
                guard !Task.isCancelled else { return }
                errorCenter.publish(title: String(localized: "CHAT_IMAGE_IMPORT_FAILED", defaultValue: "Image Import Failed"),
                    message: error.localizedDescription, category: .textModel)
                return
            }
            guard let self else { return }
            guard !Task.isCancelled else {
                self.finishImportTask(id: importID)
                return
            }

            self.importTasks[importID] = nil
            let clearPhotoSelection: Bool
            if source == .photoPicker {
                guard self.activePhotoImportID == importID else { return }
                self.activePhotoImportID = nil
                clearPhotoSelection = true
            } else {
                clearPhotoSelection = false
            }

            guard viewModel.currentModelSupportsImageInput() else {
                if clearPhotoSelection {
                    self.pickedPhotoItems.removeAll()
                }
                return
            }

            self.appendPendingImageAttachments(
                imported,
                viewModel: viewModel,
                errorCenter: errorCenter,
                focusInput: focusInput
            )
            if clearPhotoSelection {
                self.pickedPhotoItems.removeAll()
            }
        }
        importTasks[importID] = task
    }

    private func finishImportTask(id: UUID) {
        if activePhotoImportID == id {
            activePhotoImportID = nil
        }
        importTasks[id] = nil
    }
}
#endif
