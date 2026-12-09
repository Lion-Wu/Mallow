//
//  MallowOverlayViewModel+VisionCapture.swift
//  Mallow
//
//  Created by OpenAI on 2026.06.14.
//

import Foundation

extension MallowOverlayViewModel {
    func presentVisionCapture() {
        guard isPresented else { return }
        guard isVisionCaptureAvailable else {
            pushRealtimeVoiceError(NSLocalizedString(
                "MODEL_IMAGE_INPUT_UNSUPPORTED", value: "The selected model does not support image input.",
                comment: "Shown when voice vision is requested with a text-only model"
            ))
            return
        }
        _ = visionCaptureCoordinator.present(
            isAvailable: true,
            isRecording: speechInputManager.isRecording,
            isSendSuppressed: isSendSuppressed
        )
    }

    func dismissVisionCapture() {
        visionCaptureCoordinator.dismiss()
    }

    func handleVisionCaptureSample(
        data: Data,
        mimeType: String?,
        visualFingerprint: VoiceVisionVisualFingerprint?
    ) {
        visionCaptureCoordinator.appendSample(
            data: data,
            mimeType: mimeType,
            visualFingerprint: visualFingerprint,
            isAvailable: isVisionCaptureAvailable
        )
    }

    func beginVisionCaptureUtteranceIfNeeded() {
        visionCaptureCoordinator.beginUtteranceIfNeeded(
            isAvailable: isVisionCaptureAvailable,
            isSendSuppressed: isSendSuppressed
        )
    }

    func updateVisionCaptureRecordingState(isRecording: Bool) {
        visionCaptureCoordinator.updateRecordingState(
            isRecording: isRecording,
            isAvailable: isVisionCaptureAvailable,
            isSendSuppressed: isSendSuppressed
        )
    }

    func selectedVisionAttachmentsForCurrentUtterance() -> [ChatImageAttachment] {
        visionCaptureCoordinator.selectedAttachments(isAvailable: isVisionCaptureAvailable)
    }

    func resetVisionCaptureSamples() {
        visionCaptureCoordinator.resetSamples()
    }
}
