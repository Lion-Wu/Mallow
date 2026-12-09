//
//  ComposerAttachmentMenuButton.swift
//  Mallow
//
//  Created by Codex on 2026.06.13.
//

import SwiftUI

#if os(iOS)
import UIKit

@MainActor
@available(iOS 26.0, *)
struct ComposerAttachmentMenuButton: UIViewRepresentable {
    let tintColor: UIColor
    let buttonSize: CGFloat
    let glyphPointSize: CGFloat
    let onTakePhoto: @MainActor () -> Void
    let onChoosePhotos: @MainActor () -> Void
    let onChooseFiles: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIButton {
        let button = AttachmentMenuUIButton(type: .system)
        button.buttonSize = buttonSize
        button.showsMenuAsPrimaryAction = true
        button.changesSelectionAsPrimaryAction = false
        button.accessibilityLabel = NSLocalizedString("CHAT_ACTION_ADD_IMAGE", value: "Add image", comment: "Composer attachment button")
        applyButtonAppearance(to: button)
        button.menu = context.coordinator.makeMenu()
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.parent = self
        if let attachmentButton = button as? AttachmentMenuUIButton {
            attachmentButton.buttonSize = buttonSize
        }
        applyButtonAppearance(to: button)
        button.menu = context.coordinator.makeMenu()
    }

    private func applyButtonAppearance(to button: UIButton) {
        let glassTint = tintColor.withAlphaComponent(0.18)
        var configuration = UIButton.Configuration.glass()
        configuration.buttonSize = .small
        configuration.cornerStyle = .capsule
        configuration.image = UIImage(systemName: "plus")
        configuration.baseForegroundColor = tintColor
        configuration.baseBackgroundColor = glassTint
        configuration.background.backgroundColor = glassTint
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: glyphPointSize,
            weight: .semibold
        )
        configuration.contentInsets = .zero
        button.configuration = configuration
        button.layer.cornerCurve = .continuous
        button.clipsToBounds = true
        button.contentHorizontalAlignment = .center
        button.contentVerticalAlignment = .center
        button.tintColor = tintColor
    }

    final class AttachmentMenuUIButton: UIButton {
        var buttonSize: CGFloat = 0 {
            didSet { invalidateIntrinsicContentSize() }
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: buttonSize, height: buttonSize)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = min(bounds.width, bounds.height) * 0.5
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
        ) -> UITargetedPreview? {
            menuTargetedPreview()
        }

        override func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            previewForDismissingMenuWithConfiguration configuration: UIContextMenuConfiguration
        ) -> UITargetedPreview? {
            menuTargetedPreview()
        }

        private func menuTargetedPreview() -> UITargetedPreview? {
            let parameters = UIPreviewParameters()
            parameters.backgroundColor = .clear
            parameters.visiblePath = UIBezierPath(ovalIn: bounds)
            let target = UIPreviewTarget(container: self, center: CGPoint(x: bounds.midX, y: bounds.midY))
            return UITargetedPreview(view: self, parameters: parameters, target: target)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: ComposerAttachmentMenuButton

        init(parent: ComposerAttachmentMenuButton) {
            self.parent = parent
        }

        func makeMenu() -> UIMenu {
            UIMenu(children: [
                UIAction(
                    title: String(localized: "CAMERA_ACTION_TAKE_PHOTO", defaultValue: "Take Photo", comment: "Attachment menu action"),
                    image: UIImage(systemName: "camera")
                ) { [weak self] _ in
                    self?.parent.onTakePhoto()
                },
                UIAction(
                    title: String(localized: "CHAT_ACTION_CHOOSE_PHOTOS", defaultValue: "Choose Photos", comment: "Attachment menu action"),
                    image: UIImage(systemName: "photo.on.rectangle.angled")
                ) { [weak self] _ in
                    self?.parent.onChoosePhotos()
                },
                UIAction(
                    title: String(localized: "CHAT_ACTION_CHOOSE_FILES", defaultValue: "Choose Files", comment: "Attachment menu action"),
                    image: UIImage(systemName: "folder")
                ) { [weak self] _ in
                    self?.parent.onChooseFiles()
                }
            ])
        }
    }
}
#endif
