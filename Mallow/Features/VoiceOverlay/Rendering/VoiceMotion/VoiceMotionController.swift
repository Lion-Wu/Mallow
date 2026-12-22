import Foundation

public final class VoiceMotionController: @unchecked Sendable {
    private struct SpringTuning {
        let frequencyHz: Float
        let damping: Float
    }

    private static let tuning: [VoiceMotionState: SpringTuning] = [
        .connecting: SpringTuning(frequencyHz: 1.55, damping: 0.94),
        .listening: SpringTuning(frequencyHz: 1.92, damping: 0.90),
        .thinking: SpringTuning(frequencyHz: 1.42, damping: 0.88),
        .speaking: SpringTuning(frequencyHz: 1.78, damping: 0.90),
        .error: SpringTuning(frequencyHz: 1.66, damping: 0.93),
    ]

    private static let errorApertureEnterTuning = SpringTuning(
        frequencyHz: 1.20,
        damping: 1.02
    )
    private static let errorApertureExitTuning = SpringTuning(
        frequencyHz: 1.70,
        damping: 1.00
    )

    private let lock = NSLock()
    private var currentState: VoiceMotionState
    private var stateTime: Float = 0
    private var elapsedTime: TimeInterval = 0
    private var connectingStartTime: TimeInterval = 0
    private var connectingEndTime: TimeInterval = 0
    private var weights = [Float](repeating: 0, count: VoiceMotionState.allCases.count)
    private var velocity = [Float](repeating: 0, count: VoiceMotionState.allCases.count)
    private var target = [Float](repeating: 0, count: VoiceMotionState.allCases.count)
    private var targetAudio = VoiceAudioLevels.silent
    private var currentAudio = VoiceAudioLevels.silent
    private var audioResponse = SIMD4<Float>(repeating: 0)
    private var audioResponseVelocity = SIMD4<Float>(repeating: 0)
    private var audioSource: (any VoiceMotionAudioSource)?
    private var currentAppearance: VoiceMotionAppearance
    private var reducedMotion = false
    private var speakingLayoutAnchorPhase: Float
    private var speakingLayoutCode: Float
    private var errorApertureProgress: Float
    private var errorApertureVelocity: Float = 0
    internal var onStateChange: (@Sendable () -> Void)?

    public init(
        initialState: VoiceMotionState = .connecting,
        appearance: VoiceMotionAppearance = .porcelain
    ) {
        currentState = initialState
        currentAppearance = appearance
        let initialSpeakingPhase = VoiceMotionLayout.sharedOrbitPhase(
            time: 0
        )
        speakingLayoutAnchorPhase = initialSpeakingPhase
        speakingLayoutCode = VoiceMotionLayout.speakingLayoutCode(
            anchorPhase: initialSpeakingPhase
        )
        errorApertureProgress = initialState == .error ? 1 : 0
        weights[initialState.rawValue] = 1
        target[initialState.rawValue] = 1
    }

    public var state: VoiceMotionState {
        lock.voiceMotionWithLock { currentState }
    }

    public var appearance: VoiceMotionAppearance {
        get { lock.voiceMotionWithLock { currentAppearance } }
        set {
            let callback = lock.voiceMotionWithLock { () -> (@Sendable () -> Void)? in
                currentAppearance = newValue
                return onStateChange
            }
            callback?()
        }
    }

    public var isReducedMotionEnabled: Bool {
        get { lock.voiceMotionWithLock { reducedMotion } }
        set {
            let callback = lock.voiceMotionWithLock { () -> (@Sendable () -> Void)? in
                reducedMotion = newValue
                if newValue {
                    connectingStartTime = elapsedTime
                    connectingEndTime = elapsedTime
                    settleStateTransition()
                }
                return onStateChange
            }
            callback?()
        }
    }

    public func setState(_ state: VoiceMotionState, immediate: Bool = false) {
        let callback = lock.voiceMotionWithLock { () -> (@Sendable () -> Void)? in
            guard state != currentState || immediate else { return nil }
            let previousState = currentState
            let speakingWeight = weights[VoiceMotionState.speaking.rawValue]
            let thinkingWeight = weights[VoiceMotionState.thinking.rawValue]
            let currentPhase = VoiceMotionLayout.sharedOrbitPhase(
                time: Float(elapsedTime)
            )
            if state == .speaking && (immediate || speakingWeight < 0.0005) {
                updateSpeakingLayout(currentPhase)
            } else if state == .thinking,
                      previousState == .speaking,
                      speakingWeight > 0.9995,
                      thinkingWeight < 0.0005 {
                updateSpeakingLayout(currentPhase)
            }

            currentState = state
            stateTime = 0
            if state == .connecting {
                connectingStartTime = elapsedTime
                connectingEndTime = elapsedTime
            }
            for index in target.indices { target[index] = 0 }
            target[state.rawValue] = 1
            if immediate || reducedMotion { settleStateTransition() }
            return onStateChange
        }
        callback?()
    }

    public func setAudioLevels(_ levels: VoiceAudioLevels) {
        lock.voiceMotionWithLock { targetAudio = levels }
    }

    func setAudioSource(_ source: (any VoiceMotionAudioSource)?) {
        lock.voiceMotionWithLock { audioSource = source }
    }

    public func setAccentSRGB(red: Float, green: Float, blue: Float, alpha: Float = 1) {
        let callback = lock.voiceMotionWithLock { () -> (@Sendable () -> Void)? in
            currentAppearance = .sRGB(
                red: red,
                green: green,
                blue: blue,
                alpha: alpha,
                motionScale: currentAppearance.motionScale,
                glowStrength: currentAppearance.glowStrength
            )
            return onStateChange
        }
        callback?()
    }

    internal func setStateChangeObserver(_ observer: (@Sendable () -> Void)?) {
        lock.voiceMotionWithLock { onStateChange = observer }
    }

    internal var needsContinuousRendering: Bool {
        lock.voiceMotionWithLock { needsContinuousRenderingLocked }
    }

    private var needsContinuousRenderingLocked: Bool {
        let stateSettled = abs(weights[currentState.rawValue] - 1) < 0.0002
            && velocity.allSatisfy { abs($0) < 0.0005 }
        let apertureGoal: Float = currentState == .error ? 1 : 0
        let apertureSettled = abs(errorApertureProgress - apertureGoal) < 0.0002
            && abs(errorApertureVelocity) < 0.0005
        guard stateSettled && apertureSettled else { return true }
        if effectiveMotionScale <= 0 { return false }
        if currentState == .error { return false }
        return true
    }

    internal func advance(deltaTime: TimeInterval) -> VoiceMotionSnapshot {
        lock.voiceMotionWithLock {
            let frameDelta = min(
                Float(0.1),
                max(0, Float(deltaTime.isFinite ? deltaTime : 0))
            )
            guard frameDelta > 0 else { return makeSnapshot() }
            stateTime += frameDelta
            elapsedTime += TimeInterval(frameDelta) * TimeInterval(effectiveMotionScale)
            if currentState == .connecting {
                connectingEndTime = elapsedTime
            }

            // Subdivide integration without dropping time at lower refresh rates.
            let stepCount = max(1, Int(ceil(frameDelta * 120)))
            let springDelta = frameDelta / Float(stepCount)
            for _ in 0..<stepCount {
                advanceStateSprings(deltaTime: springDelta)
            }

            if let audioSource {
                targetAudio = audioSource.audioLevels(
                    deltaTime: TimeInterval(frameDelta)
                )
            }

            currentAudio = VoiceAudioDSP.smoothed(
                current: currentAudio,
                target: targetAudio,
                dt: frameDelta,
                attack: SIMD4(0.030, 0.040, 0.030, 0.025),
                release: SIMD4(0.160, 0.210, 0.180, 0.140)
            )
            advanceAudioResponse(deltaTime: frameDelta)
            return makeSnapshot()
        }
    }

    private var effectiveMotionScale: Float {
        reducedMotion ? 0 : currentAppearance.motionScale
    }

    private func makeSnapshot() -> VoiceMotionSnapshot {
        var appearance = currentAppearance
        if reducedMotion { appearance.motionScale = 0 }
        return VoiceMotionSnapshot(
            state: currentState,
            time: Float(elapsedTime),
            stateTime: stateTime,
            connectingInterval: SIMD2(Float(connectingStartTime), Float(connectingEndTime)),
            stateWeights: SIMD4(weights[0], weights[1], weights[2], weights[3]),
            errorWeight: weights[4],
            errorApertureProgress: errorApertureProgress,
            speakingLayoutAnchorPhase: speakingLayoutAnchorPhase,
            speakingLayoutCode: speakingLayoutCode,
            audio: reducedMotion ? .silent : currentAudio,
            audioResponse: reducedMotion ? SIMD4(repeating: 0) : audioResponse,
            appearance: appearance
        )
    }

    private func advanceStateSprings(deltaTime springDelta: Float) {
        for state in VoiceMotionState.allCases {
            guard let tuning = Self.tuning[state] else { continue }
            let index = state.rawValue
            Self.stepSpring(
                position: &weights[index],
                velocity: &velocity[index],
                goal: target[index],
                tuning: tuning,
                deltaTime: springDelta
            )
        }

        let apertureGoal: Float = currentState == .error ? 1 : 0
        Self.stepSpring(
            position: &errorApertureProgress,
            velocity: &errorApertureVelocity,
            goal: apertureGoal,
            tuning: apertureGoal > 0.5 ? Self.errorApertureEnterTuning : Self.errorApertureExitTuning,
            deltaTime: springDelta,
            upperBound: 1
        )

        var sum: Float = 0
        for weight in weights { sum += weight }
        if sum > 0.0000001 {
            for index in weights.indices { weights[index] /= sum }
        } else {
            for index in weights.indices { weights[index] = 0 }
            weights[currentState.rawValue] = 1
            for index in velocity.indices { velocity[index] = 0 }
        }
    }

    private static func stepSpring(
        position: inout Float,
        velocity: inout Float,
        goal: Float,
        tuning: SpringTuning,
        deltaTime: Float,
        upperBound: Float? = nil
    ) {
        let omega = Float.pi * 2 * tuning.frequencyHz
        let x = position
        let v = velocity
        let f = 1 + 2 * deltaTime * tuning.damping * omega
        let hoo = deltaTime * omega * omega
        let hhoo = deltaTime * hoo
        let inverse = 1 / (f + hhoo)
        let next = max(0, (f * x + deltaTime * v + hhoo * goal) * inverse)
        position = upperBound.map { min($0, next) } ?? next
        velocity = (v + hoo * (goal - x)) * inverse
    }

    private func settleStateTransition() {
        weights = target
        for index in velocity.indices { velocity[index] = 0 }
        errorApertureProgress = currentState == .error ? 1 : 0
        errorApertureVelocity = 0
    }

    private func advanceAudioResponse(deltaTime dt: Float) {
        let goals = targetAudio.vector
        let frequencies = SIMD4<Float>(3.8, 3.2, 4.4, 5.2)
        let damping = SIMD4<Float>(0.70, 0.66, 0.72, 0.78)
        for index in 0..<4 {
            let omega = 2 * Float.pi * frequencies[index]
            let decay = damping[index] * omega
            let frequency = omega * sqrt(1 - damping[index] * damping[index])
            let displacement = audioResponse[index] - goals[index]
            let velocity = audioResponseVelocity[index]
            let sine = sin(frequency * dt)
            let cosine = cos(frequency * dt)
            let attenuation = exp(-decay * dt)

            // Exact damped response to this frame's target, parallel to the
            // envelope above. Keeping velocity lets syllables release elastically.
            audioResponse[index] = goals[index] + attenuation * (
                displacement * cosine
                    + (velocity + decay * displacement) / frequency * sine
            )
            audioResponseVelocity[index] = attenuation * (
                velocity * cosine
                    - (decay * velocity + omega * omega * displacement)
                        / frequency * sine
            )
        }
    }

    private func updateSpeakingLayout(_ phase: Float) {
        speakingLayoutAnchorPhase = VoiceMotionLayout.wrapOrbitPhase(phase)
        let weight = min(1, max(0, weights[VoiceMotionState.thinking.rawValue]))
        let presence = weight * weight * weight * (weight * (weight * 6 - 15) + 10)
        speakingLayoutCode = VoiceMotionLayout.speakingLayoutCode(
            anchorPhase: speakingLayoutAnchorPhase,
            time: Float(elapsedTime),
            motionScale: effectiveMotionScale,
            presence: presence
        )
    }

}

private extension NSLock {
    @discardableResult
    func voiceMotionWithLock<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
