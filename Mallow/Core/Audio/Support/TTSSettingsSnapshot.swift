//
//  TTSSettingsSnapshot.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import Foundation

enum TTSProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case gptSoVITS
    case appleSpeech
    case personalVoice

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gptSoVITS:
            return "GPT-SoVITS"
        case .appleSpeech:
            return NSLocalizedString("VOICE_PROVIDER_APPLE_SPEECH", value: "Apple Speech", comment: "Apple's built-in text-to-speech provider")
        case .personalVoice:
            return NSLocalizedString("VOICE_PROVIDER_APPLE_PERSONAL", value: "Apple Personal Voice", comment: "Apple accessibility Personal Voice provider")
        }
    }

    var requiresNetworkTTSService: Bool {
        self == .gptSoVITS
    }

    var usesAppleSpeechSynthesizer: Bool {
        self == .appleSpeech || self == .personalVoice
    }
}

struct TTSSettingsSnapshot: Equatable, Sendable {
    var serverAddress: String
    var textLanguage: String
    var autoSplit: String
    var enableStreaming: Bool
    var referenceAudioPath: String
    var promptText: String
    var promptLanguage: String
    var provider: TTSProvider = .gptSoVITS
    var appleSpeechVoiceIdentifier: String? = nil
    var personalVoiceIdentifier: String? = nil

    static let defaults = TTSSettingsSnapshot(
        serverAddress: "http://localhost:9880",
        textLanguage: "auto",
        autoSplit: "cut0",
        enableStreaming: true,
        referenceAudioPath: "",
        promptText: "",
        promptLanguage: "auto"
    )
}
