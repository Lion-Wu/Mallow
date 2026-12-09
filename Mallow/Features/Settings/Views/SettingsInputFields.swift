//
//  SettingsInputFields.swift
//  Mallow
//
//  Created by Lion Wu on 2024.09.29.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - LabeledTextField

struct LabeledTextField: View {
    var label: LocalizedStringKey
    var placeholder: LocalizedStringKey
    @Binding var text: String
    var onCommit: () -> Void = {}
    @FocusState private var isFocused: Bool

    var body: some View {
        SettingsLabeledFieldContainer(label: label) {
            #if os(macOS)
            TextField("", text: $text, prompt: Text(placeholder))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: .infinity)
                .focused($isFocused)
            #else
            TextField(placeholder, text: $text)
                .textInputAutocapitalization(.never)
                .focused($isFocused)
            #endif
        }
        .onSubmit(onCommit)
        .settingsCommitOnBlur(isFocused: $isFocused, onCommit: onCommit)
    }
}

// MARK: - LabeledTextEditor

struct LabeledTextEditor: View {
    var label: LocalizedStringKey
    var placeholder: LocalizedStringKey
    @Binding var text: String
    var onCommit: () -> Void = {}
    @FocusState private var isFocused: Bool

    var body: some View {
        SettingsLabeledFieldContainer(label: label) {
            #if os(macOS)
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 120)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )
                .background(Color(NSColor.textBackgroundColor))
                .focused($isFocused)
            #else
            TextEditor(text: $text)
                .frame(minHeight: 120)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )
                .background(Color(.secondarySystemBackground))
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(placeholder)
                            .foregroundColor(.secondary)
                            .padding(.top, 10)
                            .padding(.leading, 6)
                    }
                }
                .focused($isFocused)
            #endif
        }
        .settingsCommitOnBlur(isFocused: $isFocused, onCommit: onCommit)
    }
}

// MARK: - LabeledSecureField

struct LabeledSecureField: View {
    var label: LocalizedStringKey
    var placeholder: LocalizedStringKey
    @Binding var text: String
    var onCommit: () -> Void = {}
    @FocusState private var isFocused: Bool

    var body: some View {
        SettingsLabeledFieldContainer(label: label) {
            #if os(macOS)
            SecureField("", text: $text)
                .textFieldStyle(.roundedBorder)
                .privacySensitive()
                .frame(maxWidth: .infinity)
                .focused($isFocused)
            #else
            SecureField(placeholder, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()
                .focused($isFocused)
            #endif
        }
        .onSubmit(onCommit)
        .settingsCommitOnBlur(isFocused: $isFocused, onCommit: onCommit)
    }
}

private struct SettingsLabeledFieldContainer<Content: View>: View {
    let label: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        LabeledContent(label) {
            content()
        }
        #else
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.subheadline)
                .foregroundColor(.secondary)
            content()
        }
        #endif
    }
}

private extension View {
    func settingsCommitOnBlur(
        isFocused: FocusState<Bool>.Binding,
        onCommit: @escaping () -> Void
    ) -> some View {
        onChange(of: isFocused.wrappedValue) { wasFocused, nowFocused in
            if wasFocused && !nowFocused {
                onCommit()
            }
        }
        .onDisappear(perform: onCommit)
    }
}
