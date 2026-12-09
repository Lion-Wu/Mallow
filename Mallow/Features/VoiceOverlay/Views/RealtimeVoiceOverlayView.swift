//
//  RealtimeVoiceOverlayView.swift
//  Mallow
//
//  Created by Lion Wu on 2025/9/21.
//

import SwiftUI

struct RealtimeVoiceOverlayView: View {
    enum DisplayStyle {
        case standard
        case visionScene
    }

    @ObservedObject var viewModel: MallowOverlayViewModel
    @EnvironmentObject var errorCenter: AppErrorCenter
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
#endif

    /// Optional callback so the parent can react when the overlay is dismissed.
    var onClose: () -> Void = {}
    var displayStyle: DisplayStyle = .standard

    @State private var bottomControlHeight: CGFloat = 0
    @State private var motionController = VoiceMotionController(
        initialState: .listening
    )

    private let stateAnimation = Animation.spring(response: 0.34, dampingFraction: 0.92, blendDuration: 0.16)

    private var overlayErrorText: String? {
        guard viewModel.serviceStatuses.isEmpty else { return nil }
        if case let .error(message) = viewModel.state {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private var isVisionSceneStyle: Bool {
        #if os(visionOS)
        displayStyle == .visionScene
        #else
        false
        #endif
    }

    private var closeButtonPadding: CGFloat {
        isVisionSceneStyle ? 34 : 8
    }

#if os(iOS)
    private var usesCompactVisionCaptureControls: Bool {
        viewModel.isVisionCapturePresented && (horizontalSizeClass == .compact || verticalSizeClass == .compact)
    }
#else
    private var usesCompactVisionCaptureControls: Bool {
        false
    }
#endif

    private var shouldShowRealtimeAssistantPanel: Bool {
        guard let snapshot = viewModel.realtimeAssistantSnapshot else { return false }
        return !snapshot.toolActivities.isEmpty || !snapshot.toolActivityPlacements.isEmpty
    }

    private var hasAssistantStatusContent: Bool {
        shouldShowRealtimeAssistantPanel ||
            !viewModel.serviceStatuses.isEmpty ||
            overlayErrorText != nil
    }

    var body: some View {
        ZStack {
            (colorScheme == .dark ? Color.black : Color.white)
                .ignoresSafeArea()
            contentLayout
                // Layout supplies a destination, never a second animation's
                // intermediate frames or the outgoing branch's old anchor.
                .transaction {
                    $0.animation = nil
                    $0.disablesAnimations = true
                }
                .overlayPreferenceValue(VoiceMotionControlPlacementPreferenceKey.self) { placement in
                    GeometryReader { proxy in
                        if let placement {
                            let frame = proxy[placement.bounds]
                            RealtimeVoiceControlCircle(
                                viewModel: viewModel,
                                motionController: motionController
                            )
                            .scaleEffect(frame.width / RealtimeVoiceControlCircle.standardFrameSize)
                            .position(x: frame.midX, y: frame.midY)
                            .animation(
                                accessibilityReduceMotion ? nil : stateAnimation,
                                value: frame
                            )
                        }
                    }
                }
        }
#if os(visionOS)
        .ornament(attachmentAnchor: .scene(.bottom), contentAlignment: .center) {
            overlayControlStrip
                .padding(.bottom, isVisionSceneStyle ? 24 : 12)
        }
#else
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomControlContainer
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: VoiceOverlayBottomControlHeightPreferenceKey.self,
                            value: proxy.size.height
                        )
                    }
                }
        }
#endif
        .overlay(alignment: .bottom) {
            errorNoticeStack
                .padding(.bottom, isVisionSceneStyle ? 176 : bottomControlHeight + 8)
        }
        .onPreferenceChange(VoiceOverlayBottomControlHeightPreferenceKey.self) { height in
            bottomControlHeight = height
        }
        .onAppear {
            motionController.isReducedMotionEnabled = accessibilityReduceMotion
            updateMotionAccent()
            updateMotionState(immediate: true)
        }
        .onDisappear {
            motionController.setAudioSource(nil)
            motionController.setAudioLevels(.silent)
        }
        .onChange(of: viewModel.state) { _, _ in
            updateMotionState()
        }
        .onChange(of: colorScheme) { _, _ in
            updateMotionAccent()
        }
        .onChange(of: accessibilityReduceMotion) { _, enabled in
            motionController.isReducedMotionEnabled = enabled
        }
    }

    @ViewBuilder
    private var contentLayout: some View {
        if isVisionSceneStyle {
            visionSceneLayout
        } else {
            standardLayout
        }
    }

    private var standardLayout: some View {
        ZStack {
            #if !os(macOS)
            closeButton
                .padding(.top, closeButtonPadding)
                .padding(.horizontal, closeButtonPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .zIndex(3)
            #endif

            #if os(iOS) || os(macOS)
            if viewModel.isVisionCapturePresented {
                inlineVisionLayout
            } else {
                centeredVoiceLayout
            }
            #else
            centeredVoiceLayout
            #endif
        }
    }

    private var centeredVoiceLayout: some View {
        GeometryReader { proxy in
            let availableWidth = max(0, proxy.size.width - 32)
            let availableHeight = max(0, proxy.size.height - 24)
            let usesSideBySideLayout = hasAssistantStatusContent
                && availableWidth >= 700
                && availableWidth > availableHeight * 1.22

            Group {
                if usesSideBySideLayout {
                    voiceActivityRegion(
                        axis: .horizontal,
                        spacing: min(36, max(24, availableWidth * 0.03)),
                        statusMaxWidth: min(440, max(300, availableWidth * 0.38)),
                        statusMaxHeight: min(360, availableHeight)
                    )
                    .frame(maxWidth: min(900, availableWidth))
                } else {
                    voiceActivityRegion(
                        axis: .vertical,
                        spacing: 18,
                        statusMaxWidth: min(620, availableWidth),
                        statusMaxHeight: min(280, max(120, availableHeight * 0.38))
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

#if os(iOS) || os(macOS)
    private var inlineVisionLayout: some View {
        GeometryReader { proxy in
            let isCompactControls = usesCompactVisionCaptureControls
            let horizontalLayout = proxy.size.width >= 700 || proxy.size.width > proxy.size.height * 1.12
            let outerPadding: CGFloat = isCompactControls ? 8 : 18
            let regionSpacing: CGFloat = isCompactControls ? 10 : 16
            let camera = VoiceVisionCameraView(viewModel: viewModel, isCompactLayout: isCompactControls)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Group {
                if horizontalLayout {
                    let columnWidth = min(360, max(250, proxy.size.width * 0.34))
                    let columnHeight = max(120, proxy.size.height - outerPadding * 2)
                    HStack(spacing: regionSpacing) {
                        camera
                        voiceActivityRegion(
                            axis: .vertical,
                            spacing: 12,
                            statusMaxWidth: columnWidth,
                            statusMaxHeight: min(300, max(100, columnHeight - 132))
                        )
                        .frame(maxWidth: columnWidth, maxHeight: columnHeight, alignment: .center)
                        .frame(width: columnWidth)
                    }
                } else {
                    let rowWidth = max(0, proxy.size.width - outerPadding * 2)
                    let rowHeight: CGFloat = shouldShowRealtimeAssistantPanel ? 190 : 116
                    VStack(spacing: regionSpacing) {
                        camera
                        voiceActivityRegion(
                            axis: .horizontal,
                            spacing: 12,
                            statusMaxWidth: max(0, rowWidth - 120),
                            statusMaxHeight: rowHeight,
                            expandsStatusHorizontally: true
                        )
                        .frame(maxWidth: rowWidth, maxHeight: rowHeight, alignment: .center)
                    }
                }
            }
            .padding(outerPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
#endif

    @ViewBuilder
    private var visionSceneLayout: some View {
        #if os(visionOS)
        ZStack {
            closeButton
                .padding(.top, closeButtonPadding)
                .padding(.horizontal, closeButtonPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

            voiceActivityRegion(
                axis: .vertical,
                spacing: 18,
                statusMaxWidth: 620,
                statusMaxHeight: 280
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .padding(.bottom, isVisionSceneStyle ? 104 : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        standardLayout
        #endif
    }

    @ViewBuilder
    private func voiceActivityRegion(
        axis: Axis,
        spacing: CGFloat,
        statusMaxWidth: CGFloat,
        statusMaxHeight: CGFloat,
        expandsStatusHorizontally: Bool = false
    ) -> some View {
        if axis == .horizontal {
            HStack(spacing: spacing) {
                voiceControl
                if hasAssistantStatusContent {
                    assistantStatusColumn(maxWidth: statusMaxWidth, maxHeight: statusMaxHeight)
                        .frame(maxWidth: expandsStatusHorizontally ? CGFloat.infinity : nil)
                }
            }
        } else {
            VStack(spacing: spacing) {
                voiceControl
                if hasAssistantStatusContent {
                    assistantStatusColumn(maxWidth: statusMaxWidth, maxHeight: statusMaxHeight)
                }
            }
        }
    }

    private var voiceControl: some View {
        Color.clear
            .frame(width: voiceControlDiameter, height: voiceControlDiameter)
            .anchorPreference(key: VoiceMotionControlPlacementPreferenceKey.self, value: .bounds) {
                VoiceMotionControlPlacement(bounds: $0)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var voiceControlDiameter: CGFloat {
        #if os(iOS) || os(macOS)
        if viewModel.isVisionCapturePresented { return 108 }
        #endif
        return isVisionSceneStyle ? 328 : RealtimeVoiceControlCircle.standardFrameSize
    }

    private func updateMotionAccent() {
        let channel: Float = colorScheme == .dark ? 1 : 0
        motionController.setAccentSRGB(red: channel, green: channel, blue: channel)
    }

    private func updateMotionState(immediate: Bool = false) {
        let (state, audioSource): (VoiceMotionState, (any VoiceMotionAudioSource)?) = switch viewModel.state {
        case .connecting: (.connecting, nil)
        case .listening: (.listening, viewModel.inputMotionAudioSource)
        case .loading: (.thinking, nil)
        case .speaking: (.speaking, viewModel.outputMotionAudioSource)
        case .error: (.error, nil)
        }
        motionController.setAudioSource(nil)
        motionController.setAudioLevels(.silent)
        motionController.setState(state, immediate: immediate)
        if let audioSource {
            motionController.setAudioSource(audioSource)
        }
    }

    private func assistantStatusColumn(maxWidth: CGFloat, maxHeight: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 10) {
                realtimeAssistantPanel(maxWidth: maxWidth, maxHeight: maxHeight)

                ForEach(viewModel.serviceStatuses) { status in
                    voiceServiceStatusCard(status)
                }

                if let message = overlayErrorText {
                    reconnectMessage(message, retryAction: triggerReconnectAction)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollClipDisabled()
        .frame(maxWidth: maxWidth, maxHeight: maxHeight)
    }

    private func voiceServiceStatusCard(_ status: RealtimeVoiceServiceStatus) -> some View {
        reconnectMessage(
            status.message,
            service: serviceTitle(status.source),
            status: status.kind == .failed ? nil : serviceStateTitle(status.kind),
            isFailure: status.kind == .failed,
            retryLabel: String(localized: "COMMON_ACTION_RETRY", defaultValue: "Retry"),
            retryAction: status.kind == .longWait || status.kind == .failed ? {
                AppHaptics.trigger(.selection)
                viewModel.retryService(status.source)
            } : nil
        )
    }

    private func serviceTitle(_ source: RealtimeVoiceServiceSource) -> String {
        switch source {
        case .text:
            NSLocalizedString("CHAT_TEXT_SERVICE", value: "Text server", comment: "Label for text generation status in realtime voice mode")
        case .voice:
            NSLocalizedString("VOICE_SERVICE", value: "Voice server", comment: "Label for speech generation status in realtime voice mode")
        }
    }

    private func serviceStateTitle(_ kind: RealtimeVoiceServiceStatusKind) -> String {
        switch kind {
        case .longWait:
            NSLocalizedString("NETWORK_RESPONSE_DELAYED", value: "Taking longer than expected", comment: "Non-fatal long response status")
        case .retrying(let attempt):
            String(
                format: NSLocalizedString("AUDIO_RETRY_ATTEMPT", value: "Retrying (attempt %d)...", comment: "Shown while auto retry is waiting to reconnect"),
                max(1, attempt)
            )
        case .failed:
            NSLocalizedString("NETWORK_REQUEST_FAILED", value: "Request failed", comment: "Terminal service request status")
        }
    }

    @ViewBuilder
    private func realtimeAssistantPanel(maxWidth: CGFloat, maxHeight: CGFloat) -> some View {
        if shouldShowRealtimeAssistantPanel,
           let snapshot = viewModel.realtimeAssistantSnapshot {
            RealtimeVoiceAssistantPanel(
                snapshot: snapshot,
                maxWidth: maxWidth,
                maxHeight: maxHeight,
                onAuthorizeTool: { requestID, allowed in
                    viewModel.resolveRealtimeVoiceToolAuthorization(requestID: requestID, allowed: allowed)
                }
            )
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    @ViewBuilder
    private func reconnectMessage(
        _ message: String,
        service: String? = nil,
        status: String? = nil,
        isFailure: Bool = true,
        retryLabel: String = String(localized: "VOICE_RECONNECT_HINT", defaultValue: "Tap to reconnect"),
        retryAction: (() -> Void)?
    ) -> some View {
        let content = VStack(spacing: 6) {
            if let service {
                Text(service)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
            }

            Text(message)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)

            if let status {
                Text(status)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if retryAction != nil {
                Text(retryLabel)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
        .appChromedContainer(
            cornerRadius: 14,
            tint: isFailure ? .red.opacity(0.06) : .secondary.opacity(0.05),
            interactive: retryAction != nil,
            shadowOpacity: 0.3
        )

        if let retryAction {
            Button(action: retryAction) {
                content
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            content
        }
    }

    private var bottomControlContainer: some View {
        AppLiquidGlassContainer(spacing: 20) {
            overlayControlStrip
        }
        .padding(.horizontal, usesCompactVisionCaptureControls ? 8 : 16)
        .padding(.top, 6)
        .padding(.bottom, usesCompactVisionCaptureControls ? 4 : 8)
    }

    @ViewBuilder
    private var errorNoticeStack: some View {
        // Network service failures are presented by this overlay's request cards.
        let notices = errorCenter.notices.filter { $0.category == .realtimeVoice }
        if !notices.isEmpty {
            ErrorNoticeStack(
                notices: notices,
                onDismiss: { errorCenter.dismiss($0) }
            )
        }
    }

    private var overlayControlStrip: some View {
        HStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    languageLabel
                    languagePicker
                }
                .fixedSize(horizontal: true, vertical: false)

                VStack(alignment: .leading, spacing: 4) {
                    languageLabel
                    languagePicker
                }
            }
            .frame(minHeight: 44)

#if os(iOS) || os(macOS)
            if viewModel.isVisionCaptureAvailable {
                Rectangle()
                    .fill(.separator)
                    .frame(width: 1, height: 24)
                    .accessibilityHidden(true)

                Button {
#if os(iOS)
                    AppHaptics.trigger(.selection)
#endif
                    if viewModel.isVisionCapturePresented {
                        viewModel.dismissVisionCapture()
                    } else {
                        viewModel.presentVisionCapture()
                    }
                } label: {
                    Image(systemName: viewModel.isVisionCapturePresented ? "camera.viewfinder" : "camera.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(ChatTheme.accent)
                .accessibilityLabel(Text(viewModel.isVisionCapturePresented
                    ? LocalizedStringKey("CAMERA_ACTION_CLOSE_VISION")
                    : LocalizedStringKey("CAMERA_ACTION_OPEN_VISION")))
            }
#endif
        }
        .padding(.horizontal, isVisionSceneStyle ? 20 : (usesCompactVisionCaptureControls ? 10 : 16))
        .padding(.vertical, isVisionSceneStyle ? 14 : (usesCompactVisionCaptureControls ? 7 : 12))
#if os(visionOS)
        .glassBackgroundEffect(in: Capsule(style: .continuous), displayMode: .always)
#else
        .appChromedContainer(cornerRadius: usesCompactVisionCaptureControls ? 18 : 22, shadowOpacity: 0.32)
#endif
        .frame(maxWidth: .infinity)
    }

    private var languageLabel: some View {
        Text("VOICE_INPUT_LANGUAGE")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }

    private var languagePicker: some View {
        Picker("VOICE_INPUT_LANGUAGE", selection: Binding(
            get: { viewModel.selectedLanguage },
            set: { viewModel.updateLanguage($0) }
        )) {
            ForEach(viewModel.availableLanguages) { language in
                Text(language.defaultDisplayName).tag(language)
            }
        }
        .pickerStyle(.menu)
        .labelsHidden()
    }

    @ViewBuilder
    private var closeButton: some View {
#if os(iOS) || os(tvOS)
        if #available(iOS 26.0, tvOS 26.0, *) {
            Button {
                closeOverlay()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .labelStyle(.iconOnly)
            .accessibilityLabel("VOICE_ACTION_CLOSE_OVERLAY")
        } else {
            legacyCloseButton
        }
#else
        legacyCloseButton
#endif
    }

    private var legacyCloseButton: some View {
        let size = AppChromeMetrics.floatingCloseButtonSize
        return Button {
            closeOverlay()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle((colorScheme == .dark ? Color.white : .black).opacity(0.92))
                .frame(width: 18, height: 18)
                .frame(width: size, height: size)
                .contentShape(Circle())
                .appChromedContainer(
                    cornerRadius: size * 0.5,
                    tint: colorScheme == .dark ? .white.opacity(0.08) : .black.opacity(0.04),
                    interactive: true,
                    shadowOpacity: 0.35
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("VOICE_ACTION_CLOSE_OVERLAY")
    }

    private func closeOverlay() {
        viewModel.dismiss()
        onClose()
    }

    private func triggerReconnectAction() {
        AppHaptics.trigger(.selection)
        viewModel.handleCircleTap()
    }

}

private struct VoiceOverlayBottomControlHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct RealtimeVoiceAssistantPanel: View {
    let snapshot: RealtimeVoiceAssistantSnapshot
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    let onAuthorizeTool: (String, Bool) -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            activityBubble
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                activityBubble
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: maxWidth, maxHeight: maxHeight)
    }

    private var activityBubble: some View {
        ToolActivityBubble(
            activities: displayedActivities,
            maxBubbleWidth: maxWidth,
            isEmbeddedInMessage: true,
            fillsAvailableWidth: true,
            developerModeEnabled: false,
            onAuthorize: onAuthorizeTool
        )
        .frame(maxWidth: maxWidth)
    }

    private var displayedActivities: [ChatToolActivity] {
        var activitiesByID: [String: ChatToolActivity] = [:]
        var placementOrder: [String: Int] = [:]
        for (index, placement) in snapshot.toolActivityPlacements.enumerated() {
            activitiesByID[placement.activity.id] = placement.activity
            placementOrder[placement.id] = placementOrder[placement.id] ?? index
        }
        for activity in snapshot.toolActivities {
            activitiesByID[activity.id] = activity
        }
        return activitiesByID.values.sorted {
            let lhs = placementOrder[$0.id] ?? Int.max
            let rhs = placementOrder[$1.id] ?? Int.max
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
    }
}

#Preview {
    let speechManager = SpeechInputManager()
    let overlayVM = MallowOverlayViewModel(
        speechInputManager: speechManager,
        audioManager: GlobalAudioManager.shared,
        errorCenter: AppErrorCenter.shared,
        settingsManager: SettingsManager.shared,
        reachabilityMonitor: ServerReachabilityMonitor.shared
    )

    RealtimeVoiceOverlayView(viewModel: overlayVM)
        .environmentObject(AppErrorCenter.shared)
}
