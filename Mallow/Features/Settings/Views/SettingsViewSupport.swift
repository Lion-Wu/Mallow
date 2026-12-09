//
//  SettingsViewSupport.swift
//  Mallow
//
//  Created by Lion Wu on 2024.09.29.
//

import SwiftUI

#if os(macOS)
struct WindowSizePreferenceKey: PreferenceKey {
    static let defaultValue: CGSize = .zero

    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}

struct WindowSizeReader: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .preference(key: WindowSizePreferenceKey.self, value: proxy.size)
        }
    }
}
#endif

extension View {
    @ViewBuilder
    func settingsActionButtonStyle() -> some View {
        #if os(macOS)
        self
            .buttonStyle(.bordered)
            .controlSize(.small)
        #else
        self
            .buttonStyle(.bordered)
            .controlSize(.regular)
        #endif
    }
}

struct SettingsSectionHeader: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        #if os(macOS)
        Text(title)
            .font(.headline)
            .textCase(.none)
        #else
        Text(title)
        #endif
    }
}

struct SettingsPresetControls: View {
    let presets: [SettingsPresetSummary]
    @Binding var selectedID: UUID?
    var addHelp: LocalizedStringKey = "PRESET_ACTION_ADD"
    var deleteHelp: LocalizedStringKey = "PRESET_ACTION_DELETE_SELECTED"
    let onAdd: () -> Void
    let onDelete: () -> Void

    private var deleteDisabled: Bool {
        presets.count <= 1 || selectedID == nil
    }

    var body: some View {
        #if os(macOS)
        LabeledContent("PRESET_TITLE") {
            Picker("", selection: $selectedID) {
                ForEach(presets) { preset in
                    Text(preset.name).tag(Optional.some(preset.id))
                }
            }
            .labelsHidden()
        }

        HStack {
            Spacer()
            HStack(spacing: 8) {
                addButton
                    .controlSize(.small)
                    .help(addHelp)

                deleteButton
                    .controlSize(.small)
                    .help(deleteHelp)
            }
        }
        #else
        Picker("PRESET_TITLE", selection: $selectedID) {
            ForEach(presets) { preset in
                Text(preset.name).tag(Optional.some(preset.id))
            }
        }
        .pickerStyle(.menu)

        HStack(spacing: 16) {
            addButton
                .contentShape(Rectangle())

            deleteButton
                .contentShape(Rectangle())
        }
        #endif
    }

    private var addButton: some View {
        Button(action: onAdd) {
            Label("COMMON_ACTION_ADD", systemImage: "plus.circle.fill")
                .foregroundStyle(.blue)
        }
        .buttonStyle(.plain)
    }

    private var deleteButton: some View {
        Button(role: .destructive, action: onDelete) {
            Label(LocalizedStringResource("COMMON_ACTION_DELETE", defaultValue: "Delete"), systemImage: "trash")
                .foregroundStyle(.red)
        }
        .buttonStyle(.plain)
        .disabled(deleteDisabled)
    }
}
