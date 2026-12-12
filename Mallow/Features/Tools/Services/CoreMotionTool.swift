//
//  CoreMotionTool.swift
//  Mallow
//
//  Created by Codex on 2026.06.22.
//

import Foundation
#if canImport(CoreMotion)
import CoreMotion
#endif

protocol MotionToolServing: Sendable {
    func deviceMotion(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
}

struct CoreMotionTool: MotionToolServing {
    #if canImport(CoreMotion) && (os(iOS) || os(visionOS))
    static var isAvailable: Bool { CMMotionManager().isDeviceMotionAvailable }
    #endif
    func deviceMotion(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        #if canImport(CoreMotion) && (os(iOS) || os(visionOS))
        let duration = try arguments.double("duration_seconds", default: 1.0, range: 0.2...3.0)
        let manager = CMMotionManager()
        guard manager.isDeviceMotionAvailable else {
            throw ChatToolError.unsupported(NSLocalizedString("TOOLS_MOTION_UNSUPPORTED", value: "Device motion is not available on this platform.", comment: "Tool-use error"))
        }
        manager.deviceMotionUpdateInterval = 0.1
        manager.startDeviceMotionUpdates()
        defer { manager.stopDeviceMotionUpdates() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(duration))
        var motion: CMDeviceMotion?
        var count = 0
        var peak = 0.0
        repeat {
            try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(100))))
            if let sample = manager.deviceMotion, sample.timestamp != motion?.timestamp {
                let a = sample.userAcceleration
                peak = max(peak, sqrt(a.x * a.x + a.y * a.y + a.z * a.z))
                count += 1
                motion = sample
            }
        } while clock.now < deadline

        guard let motion else {
            throw ChatToolError.failed(NSLocalizedString("TOOLS_MOTION_NO_SAMPLE", value: "No device motion sample was received.", comment: "Tool-use error"))
        }
        return ChatToolExecutionPayload(
            payload: [
                "attitude": .object([
                    "roll": .number(motion.attitude.roll),
                    "pitch": .number(motion.attitude.pitch),
                    "yaw": .number(motion.attitude.yaw)
                ]),
                "rotation_rate": .object([
                    "x": .number(motion.rotationRate.x),
                    "y": .number(motion.rotationRate.y),
                    "z": .number(motion.rotationRate.z)
                ]),
                "gravity": .object([
                    "x": .number(motion.gravity.x),
                    "y": .number(motion.gravity.y),
                    "z": .number(motion.gravity.z)
                ]),
                "user_acceleration_g": .object(["x": .number(motion.userAcceleration.x), "y": .number(motion.userAcceleration.y), "z": .number(motion.userAcceleration.z)]),
                "sample_count": .number(Double(count)),
                "peak_acceleration_g": .number(peak),
                "duration_seconds": .number(duration)
            ],
            summary: NSLocalizedString("TOOLS_MOTION_READ", value: "Device motion snapshot was read.", comment: "Tool summary")
        )
        #else
        throw ChatToolError.unsupported(NSLocalizedString("TOOLS_MOTION_UNSUPPORTED", value: "Device motion is not available on this platform.", comment: "Tool-use error"))
        #endif
    }
}
