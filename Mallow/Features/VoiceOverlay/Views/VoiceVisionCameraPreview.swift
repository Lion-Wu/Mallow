#if os(iOS) || os(macOS)

import SwiftUI
#if os(iOS)
import UIKit
typealias VoiceVisionPlatformView = UIView
#elseif os(macOS)
import AppKit
typealias VoiceVisionPlatformView = NSView
#endif
@preconcurrency import AVFoundation

struct VoiceVisionCameraPreview {
    let controller: VoiceVisionCameraController

    @MainActor
    private func makePreviewView() -> VoiceVisionPreviewView {
        let view = VoiceVisionPreviewView()
        view.connect(controller: controller)
        return view
    }
}

#if os(iOS)
extension VoiceVisionCameraPreview: UIViewRepresentable {
    func makeUIView(context: Context) -> VoiceVisionPreviewView { makePreviewView() }

    func updateUIView(_ uiView: VoiceVisionPreviewView, context: Context) {
        uiView.controller?.refreshPreviewRotation()
    }
}
#elseif os(macOS)
extension VoiceVisionCameraPreview: NSViewRepresentable {
    func makeNSView(context: Context) -> VoiceVisionPreviewView { makePreviewView() }

    func updateNSView(_ nsView: VoiceVisionPreviewView, context: Context) {
        nsView.controller?.refreshPreviewRotation()
    }
}
#endif

final class VoiceVisionPreviewView: VoiceVisionPlatformView {
    private let previewLayer = AVCaptureVideoPreviewLayer()
    private(set) weak var controller: VoiceVisionCameraController?

    override init(frame: CGRect) {
        super.init(frame: frame)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    #if os(iOS)
    override func layoutSubviews() {
        super.layoutSubviews()
        handleLayout()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        handleWindowChange()
    }
    #elseif os(macOS)
    override func layout() {
        super.layout()
        handleLayout()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        handleWindowChange()
    }
    #endif

    func connect(controller: VoiceVisionCameraController) {
        self.controller = controller
        controller.connectPreview(previewLayer)
    }

    private func handleLayout() {
        previewLayer.frame = bounds
        controller?.refreshPreviewRotation()
    }

    private func handleWindowChange() {
        guard window != nil else { return }
        controller?.connectPreview(previewLayer)
    }

    private func configure() {
        previewLayer.videoGravity = .resizeAspectFill
        #if os(iOS)
        backgroundColor = .black
        layer.addSublayer(previewLayer)
        #elseif os(macOS)
        wantsLayer = true
        layer = previewLayer
        #endif
    }
}

#endif
