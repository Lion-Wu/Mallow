//
//  SettingsAdvancedAPIView.swift
//  Mallow
//
//  Created by Codex on 2026/6/13.
//

import SwiftUI

struct SettingsAdvancedAPIView: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var settingsManager: SettingsManager
    @State private var showingResetConfirmation = false

    var body: some View {
        Form {
            SettingsAdvancedAPISectionsContent(viewModel: viewModel, settingsManager: settingsManager)

            if settingsManager.developerModeEnabled {
                SettingsDeveloperRequestPolicySection(viewModel: viewModel)
                SettingsDeveloperToolUseSection(viewModel: viewModel)
                SettingsDeveloperDefaultsSection(
                    viewModel: viewModel,
                    showingResetConfirmation: $showingResetConfirmation
                )
            }
        }
        .formStyle(.grouped)
        .navigationTitle("SETTINGS_ADVANCED_OPTIONS")
    }
}

struct SettingsAdvancedAPISectionsContent: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var settingsManager: SettingsManager

    var body: some View {
        SettingsAdvancedAPIMetadataSection(viewModel: viewModel, settingsManager: settingsManager)
        SettingsAdvancedAPICurrentBackendSection(viewModel: viewModel, settingsManager: settingsManager)
        SettingsAdvancedAPIBackendOverridesSection(viewModel: viewModel)
    }
}
