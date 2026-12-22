import MetalKit
import QuartzCore

#if os(iOS) || os(tvOS) || os(visionOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

public final class VoiceMotionMTKView: MTKView {
    public let controller: VoiceMotionController
    public private(set) var voiceRenderer: VoiceMotionRenderer?
    public private(set) var setupError: Error?
    private var isApplicationActive = true
    private nonisolated(unsafe) var lifecycleObservers: [NSObjectProtocol] = []
    #if os(macOS)
    private nonisolated(unsafe) var windowObservers: [NSObjectProtocol] = []
    private var isWindowVisible = true
    #endif

    public init(
        frame: CGRect = .zero,
        controller: VoiceMotionController = VoiceMotionController()
    ) {
        self.controller = controller
        super.init(frame: frame, device: MTLCreateSystemDefaultDevice())
        configure()
    }

    public required init(coder: NSCoder) {
        controller = VoiceMotionController()
        super.init(coder: coder)
        device = device ?? MTLCreateSystemDefaultDevice()
        configure()
    }

    deinit {
        let center = NotificationCenter.default
        for observer in lifecycleObservers {
            center.removeObserver(observer)
        }
        #if os(macOS)
        for observer in windowObservers {
            center.removeObserver(observer)
        }
        #endif
        controller.setStateChangeObserver(nil)
    }

    private func configure() {
        isPaused = true
        enableSetNeedsDisplay = false
        updatePreferredFrameRate()
        framebufferOnly = true
        autoResizeDrawable = true
        colorPixelFormat = .rgba16Float
        #if os(macOS)
        colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        #else
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(
            name: CGColorSpace.extendedLinearSRGB
        )
        #endif
        depthStencilPixelFormat = .invalid
        sampleCount = 1
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        #if os(iOS) || os(tvOS) || os(visionOS)
        isOpaque = false
        backgroundColor = .clear
        #elseif os(macOS)
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        #endif

        do {
            let renderer = try VoiceMotionRenderer(view: self, controller: controller)
            renderer.onFrameRendered = { [weak self] needsContinuous in
                guard let self else { return }
                if !needsContinuous && !self.isPaused {
                    self.isPaused = true
                    self.enableSetNeedsDisplay = true
                }
            }
            voiceRenderer = renderer
            installLifecycleObservers()
            controller.setStateChangeObserver { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleControllerStateChange()
                }
            }
            updateLifecycleState(forceRedrawIfStatic: true)
        } catch {
            setupError = error
            isPaused = true
        }
    }

    #if os(iOS) || os(tvOS) || os(visionOS)
    public override func didMoveToWindow() {
        super.didMoveToWindow()
        updatePreferredFrameRate()
        updateLifecycleState(forceRedrawIfStatic: true)
    }
    #elseif os(macOS)
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateMacWindowObservers()
        updatePreferredFrameRate()
        updateLifecycleState(forceRedrawIfStatic: true)
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updatePreferredFrameRate()
    }
    #endif

    private func installLifecycleObservers() {
        let center = NotificationCenter.default
        #if os(iOS) || os(tvOS) || os(visionOS)
        isApplicationActive = UIApplication.shared.applicationState == .active
        let resignObserver = center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isApplicationActive = false
                self?.updateLifecycleState(forceRedrawIfStatic: false)
            }
        }
        let backgroundObserver = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isApplicationActive = false
                self?.updateLifecycleState(forceRedrawIfStatic: false)
            }
        }
        let activeObserver = center.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isApplicationActive = true
                self?.updateLifecycleState(forceRedrawIfStatic: true)
            }
        }
        lifecycleObservers = [resignObserver, backgroundObserver, activeObserver]
        #elseif os(macOS)
        let hideObserver = center.addObserver(
            forName: NSApplication.didHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isApplicationActive = false
                self?.updateLifecycleState(forceRedrawIfStatic: false)
            }
        }
        let unhideObserver = center.addObserver(
            forName: NSApplication.didUnhideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isApplicationActive = true
                self?.updateLifecycleState(forceRedrawIfStatic: true)
            }
        }
        lifecycleObservers = [hideObserver, unhideObserver]
        #endif
    }

    #if os(macOS)
    private func updateMacWindowObservers() {
        let center = NotificationCenter.default
        for observer in windowObservers {
            center.removeObserver(observer)
        }
        windowObservers.removeAll()
        guard let window else {
            isWindowVisible = false
            return
        }
        isWindowVisible = window.occlusionState.contains(.visible) && !window.isMiniaturized
        let refreshWindowVisibility: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let visible = self.window.map {
                    $0.occlusionState.contains(.visible) && !$0.isMiniaturized
                } ?? false
                guard visible != self.isWindowVisible else { return }
                self.isWindowVisible = visible
                self.updateLifecycleState(forceRedrawIfStatic: visible)
            }
        }
        windowObservers = [
            center.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: window,
                queue: .main,
                using: refreshWindowVisibility
            ),
            center.addObserver(
                forName: NSWindow.didMiniaturizeNotification,
                object: window,
                queue: .main,
                using: refreshWindowVisibility
            ),
            center.addObserver(
                forName: NSWindow.didDeminiaturizeNotification,
                object: window,
                queue: .main,
                using: refreshWindowVisibility
            ),
        ]
    }
    #endif

    private var isRenderingPermitted: Bool {
        guard setupError == nil, window != nil, isApplicationActive else { return false }
        #if os(macOS)
        return isWindowVisible
        #else
        return true
        #endif
    }

    private func handleControllerStateChange() {
        updateLifecycleState(forceRedrawIfStatic: true)
    }

    private func requestSingleFrame() {
        #if os(macOS)
        setNeedsDisplay(bounds)
        #else
        setNeedsDisplay()
        #endif
    }

    private func updatePreferredFrameRate() {
        #if os(visionOS)
        preferredFramesPerSecond = 60
        #elseif os(iOS) || os(tvOS)
        let screen = window?.windowScene?.screen ?? UIScreen.main
        preferredFramesPerSecond = max(60, screen.maximumFramesPerSecond)
        #elseif os(macOS)
        let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first
        preferredFramesPerSecond = max(60, screen?.maximumFramesPerSecond ?? 60)
        #endif
    }

    private func updateLifecycleState(forceRedrawIfStatic: Bool) {
        guard setupError == nil else { return }
        let allowed = isRenderingPermitted
        voiceRenderer?.isRenderingAllowed = allowed
        guard allowed else {
            enableSetNeedsDisplay = false
            isPaused = true
            return
        }
        voiceRenderer?.resetClock()
        if controller.needsContinuousRendering {
            enableSetNeedsDisplay = false
            isPaused = false
        } else {
            isPaused = true
            enableSetNeedsDisplay = true
            if forceRedrawIfStatic {
                requestSingleFrame()
            }
        }
    }
}
