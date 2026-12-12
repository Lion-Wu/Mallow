//
//  DeviceContextTool.swift
//  Mallow
//
//  Created by Codex on 2026.06.22.
//

import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

protocol DeviceContextToolServing: Sendable {
    func deviceContext(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
}

struct SystemDeviceContextTool: DeviceContextToolServing {
    private static var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    func deviceContext(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        var payload: [String: JSONValue] = [
            "active_processors": .number(Double(ProcessInfo.processInfo.activeProcessorCount)),
            "thermal_state": .string(Self.thermalState),
            "locale": .string(Locale.autoupdatingCurrent.identifier),
            "timezone": .string(TimeZone.autoupdatingCurrent.identifier),
            "low_power_mode_enabled": .bool(ProcessInfo.processInfo.isLowPowerModeEnabled),
            "os_version": .string(ProcessInfo.processInfo.operatingSystemVersionString)
        ]

        #if os(iOS)
        payload["platform"] = .string("iOS")
        #elseif os(macOS)
        payload["platform"] = .string("macOS")
        #elseif os(visionOS)
        payload["platform"] = .string("visionOS")
        #else
        payload["platform"] = .string("unknown")
        #endif

        #if canImport(UIKit) && !os(visionOS)
        await MainActor.run {
            let previous = UIDevice.current.isBatteryMonitoringEnabled
            defer { UIDevice.current.isBatteryMonitoringEnabled = previous }
            UIDevice.current.isBatteryMonitoringEnabled = true
            let level = UIDevice.current.batteryLevel
            if level >= 0 {
                payload["battery_level"] = .number(Double(level))
            }
            payload["device_model"] = .string(UIDevice.current.model)
            switch UIDevice.current.batteryState {
            case .charging: payload["battery_state"] = .string("charging")
            case .full: payload["battery_state"] = .string("full")
            case .unplugged: payload["battery_state"] = .string("unplugged")
            default: break
            }
            if let screen = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive })?.screen {
                payload["screen_pixels"] = .array([.number(screen.nativeBounds.width), .number(screen.nativeBounds.height)])
            }
        }
        #elseif canImport(AppKit)
        payload["screens_pixels"] = await MainActor.run {
            .array(NSScreen.screens.map { screen in
                .array([.number(screen.frame.width * screen.backingScaleFactor), .number(screen.frame.height * screen.backingScaleFactor)])
            })
        }
        #endif

        return ChatToolExecutionPayload(
            payload: payload,
            summary: NSLocalizedString("TOOLS_DEVICE_CONTEXT_READ", value: "Device context was read.", comment: "Tool summary")
        )
    }
}
