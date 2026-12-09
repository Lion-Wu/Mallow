//
//  SettingsAdvancedAPIFieldControls.swift
//  Mallow
//
//  Created by Codex on 2026/6/14.
//

import SwiftUI
#if !os(macOS)
import UIKit
#endif

struct SettingsAdvancedAPIMetadataRow: View {
    let title: LocalizedStringResource
    let value: String

    init(_ title: LocalizedStringResource, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? String(localized: "COMMON_NONE", defaultValue: "None") : value)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
    }
}

struct SettingsAdvancedAPIBooleanToggleField: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool

    var body: some View {
        #if os(macOS)
        SettingsAdvancedAPILabeledContent(title) {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        #else
        Toggle(title, isOn: $isOn)
        #endif
    }
}

struct SettingsAdvancedAPIIntegerField: View {
    let title: LocalizedStringKey
    @Binding var value: Int

    var body: some View {
        #if os(macOS)
        SettingsAdvancedAPILabeledContent(title) {
            SettingsDraftNumberInput(value: $value, format: .number)
        }
        #else
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SettingsDraftNumberInput(value: $value, format: .number, keyboardType: .numberPad)
        }
        .padding(.vertical, 4)
        #endif
    }
}

struct SettingsAdvancedAPIIntegerToggleField: View {
    let title: LocalizedStringKey
    @Binding var enabled: Bool
    @Binding var value: Int

    var body: some View {
        SettingsAdvancedAPIToggleRow(title: title, isOn: $enabled) {
            #if os(macOS)
            SettingsDraftNumberInput(value: $value, format: .number)
            #else
            SettingsDraftNumberInput(value: $value, format: .number, keyboardType: .numberPad)
            #endif
        }
    }
}

struct SettingsAdvancedAPIDoubleToggleField: View {
    let title: LocalizedStringKey
    @Binding var enabled: Bool
    @Binding var value: Double

    var body: some View {
        SettingsAdvancedAPIToggleRow(title: title, isOn: $enabled) {
            #if os(macOS)
            SettingsDraftNumberInput(value: $value, format: .number.precision(.fractionLength(0...3)))
            #else
            SettingsDraftNumberInput(value: $value, format: .number.precision(.fractionLength(0...3)), keyboardType: .decimalPad)
            #endif
        }
    }
}

struct SettingsAdvancedAPIVerbosityControl: View {
    @Binding var sampling: APIAdvancedSamplingSettings
    let title: LocalizedStringKey
    let options: [String]

    var body: some View {
        SettingsAdvancedAPIToggleRow(title: title, isOn: $sampling.verbosityEnabled) {
            Picker("SETTINGS_VERBOSITY", selection: $sampling.verbosity) {
                ForEach(options, id: \.self) { option in
                    Text(option).tag(option)
                }
            }
            #if os(macOS)
            .labelsHidden()
            .frame(maxWidth: 260)
            #endif
            .pickerStyle(.segmented)
        }
    }
}

private struct SettingsAdvancedAPIToggleRow<Content: View>: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        SettingsAdvancedAPILabeledContent(title) {
            HStack(spacing: 10) {
                Toggle("", isOn: $isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)

                if isOn {
                    content()
                }
            }
        }
        #else
        VStack(alignment: .leading, spacing: 6) {
            Toggle(title, isOn: $isOn)
            if isOn {
                content()
            }
        }
        .padding(.vertical, 4)
        #endif
    }
}

private struct SettingsDraftNumberInput<Format: ParseableFormatStyle>: View
where Format.FormatInput: Equatable, Format.FormatOutput == String {
    @Binding var value: Format.FormatInput
    let format: Format
    #if !os(macOS)
    let keyboardType: UIKeyboardType
    #endif
    @State private var draftValue: Format.FormatInput
    @FocusState private var isFocused: Bool

    #if os(macOS)
    init(value: Binding<Format.FormatInput>, format: Format) {
        _value = value
        self.format = format
        _draftValue = State(initialValue: value.wrappedValue)
    }
    #else
    init(value: Binding<Format.FormatInput>, format: Format, keyboardType: UIKeyboardType) {
        _value = value
        self.format = format
        self.keyboardType = keyboardType
        _draftValue = State(initialValue: value.wrappedValue)
    }
    #endif

    var body: some View {
        TextField("", value: $draftValue, format: format)
            .multilineTextAlignment(.leading)
            #if os(macOS)
            .textFieldStyle(.roundedBorder)
            .frame(width: 180)
            #else
            .keyboardType(keyboardType)
            #endif
            .focused($isFocused)
            .onSubmit(commitDraft)
            .onChange(of: isFocused) { _, focused in
                if !focused { commitDraft() }
            }
            .onChange(of: value) { _, newValue in
                if draftValue != newValue { draftValue = newValue }
            }
            .onDisappear(perform: commitDraft)
    }

    private func commitDraft() {
        if draftValue != value { value = draftValue }
    }
}

#if os(macOS)
private struct SettingsAdvancedAPILabeledContent<Content: View>: View {
    let title: LocalizedStringKey
    let content: () -> Content

    init(
        _ title: LocalizedStringKey,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.content = content
    }

    var body: some View {
        LabeledContent {
            content()
                .frame(maxWidth: .infinity, alignment: .trailing)
        } label: {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
