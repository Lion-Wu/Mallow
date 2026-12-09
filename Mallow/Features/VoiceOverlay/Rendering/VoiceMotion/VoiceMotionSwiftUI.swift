#if canImport(SwiftUI)
import SwiftUI

public struct VoiceMotionSurface {
    public let controller: VoiceMotionController

    public init(controller: VoiceMotionController) {
        self.controller = controller
    }
}

#if os(macOS)
extension VoiceMotionSurface: NSViewRepresentable {
    public func makeNSView(context: Context) -> VoiceMotionMTKView {
        VoiceMotionMTKView(controller: controller)
    }

    public func updateNSView(_ view: VoiceMotionMTKView, context: Context) {}
}
#elseif os(iOS) || os(tvOS) || os(visionOS)
extension VoiceMotionSurface: UIViewRepresentable {
    public func makeUIView(context: Context) -> VoiceMotionMTKView {
        VoiceMotionMTKView(controller: controller)
    }

    public func updateUIView(_ view: VoiceMotionMTKView, context: Context) {}
}
#endif
#endif
