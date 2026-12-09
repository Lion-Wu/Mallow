//
//  SettingsAdvancedAPISections.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import SwiftUI

struct SettingsAdvancedAPICurrentBackendSection: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var settingsManager: SettingsManager

    private var currentProfile: SettingsAdvancedAPIParameterProfile {
        let context = SettingsAdvancedAPIContext(viewModel: viewModel, settingsManager: settingsManager)
        return SettingsAdvancedAPIParameterProfile(requestStyle: context.currentRequestStyle)
    }

    var body: some View {
        Section {
            SettingsAdvancedAPIParameterControls(viewModel: viewModel, profile: currentProfile)
        } header: {
            SettingsSectionHeader("SETTINGS_CURRENT_BACKEND_PARAMETERS")
        } footer: {
            Text("SETTINGS_SAMPLING_DESCRIPTION")
        }
    }
}

struct SettingsAdvancedAPIBackendOverridesSection: View {
    @ObservedObject var viewModel: SettingsViewModel

    var body: some View {
        Section {
            ForEach(SettingsAdvancedAPIParameterProfile.allCases) { profile in
                DisclosureGroup(profile.title) {
                    SettingsAdvancedAPIParameterControls(viewModel: viewModel, profile: profile)
                }
            }
        } header: {
            SettingsSectionHeader("SETTINGS_BACKEND_OVERRIDES")
        }
    }
}

struct SettingsDeveloperDefaultsSection: View {
    @ObservedObject var viewModel: SettingsViewModel
    @Binding var showingResetConfirmation: Bool

    var body: some View {
        Section {
            Button(role: .destructive) {
                showingResetConfirmation = true
            } label: {
                Label("SETTINGS_ACTION_RESTORE_DEVELOPER_DEFAULTS", systemImage: "arrow.counterclockwise")
            }
            .confirmationDialog(
                "SETTINGS_RESTORE_DEVELOPER_DEFAULTS_CONFIRMATION",
                isPresented: $showingResetConfirmation,
                titleVisibility: .visible
            ) {
                Button("SETTINGS_ACTION_RESTORE_DEVELOPER_DEFAULTS", role: .destructive) {
                    viewModel.resetDeveloperSettingsToDefaults()
                }
                Button("COMMON_ACTION_CANCEL", role: .cancel) {}
            } message: {
                Text("SETTINGS_RESET_DEVELOPER_DEFAULTS_DESCRIPTION")
            }
        } header: {
            SettingsSectionHeader("SETTINGS_DEVELOPER_DEFAULTS")
        }
    }
}
