//
//  AppChrome.swift
//  Mallow
//
//  Created by OpenAI Codex on 2025/03/09.
//

import SwiftUI

enum AppChromeMetrics {
    static let floatingGap: CGFloat = 10
    #if os(iOS) || os(tvOS)
    static let floatingCloseButtonSize: CGFloat = 40
    #else
    static let floatingCloseButtonSize: CGFloat = 36
    #endif
}

/// Shared app background.
struct AppBackgroundView: View {
    var body: some View {
        PlatformColor.systemBackground
            .ignoresSafeArea()
    }
}

struct AppLiquidGlassContainer<Content: View>: View {
    let spacing: CGFloat
    let content: Content

    init(spacing: CGFloat = 24, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
#if os(iOS) || os(tvOS) || os(macOS)
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
#else
        content
#endif
    }
}

private struct AppGlassBackground: ViewModifier {
    var cornerRadius: CGFloat
    var tint: Color?
    var interactive: Bool
    var shadowOpacity: Double

    @ViewBuilder
    func body(content: Content) -> some View {
#if os(visionOS)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            content
        }
        .glassBackgroundEffect(in: shape, displayMode: .always)
        .background {
            if let tint {
                shape.fill(tint.opacity(interactive ? 0.18 : 0.12))
            }
        }
        .overlay(
            shape.stroke(ChatTheme.chromeBorder.opacity(interactive ? 0.8 : 1), lineWidth: 1)
        )
        .shadow(color: ChatTheme.bubbleShadow.opacity(shadowOpacity), radius: 12, x: 0, y: 6)
#else
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, *) {
            let base: Glass = tint.map { .regular.tint($0) } ?? .regular
            content
                .glassEffect(interactive ? base.interactive() : base, in: .rect(cornerRadius: cornerRadius))
        } else {
            fallback(content: content)
        }
#endif
    }

    private func fallback(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.ultraThinMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(ChatTheme.chromeBorder, lineWidth: 1)
            )
            .shadow(color: ChatTheme.bubbleShadow.opacity(shadowOpacity), radius: 12, x: 0, y: 6)
    }
}

private struct AppGlassButtonStyleModifier: ViewModifier {
    var prominent: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
#if os(visionOS)
        let shape = RoundedRectangle(cornerRadius: prominent ? 16 : 14, style: .continuous)
        content
            .buttonStyle(.plain)
            .padding(.horizontal, prominent ? 14 : 12)
            .padding(.vertical, prominent ? 10 : 8)
            .glassBackgroundEffect(in: shape, displayMode: .always)
            .background {
                if prominent {
                    shape.fill(ChatTheme.accent.opacity(0.14))
                }
            }
            .overlay(
                shape.stroke(ChatTheme.chromeBorder.opacity(prominent ? 0.72 : 0.5), lineWidth: 1)
            )
#else
        if #available(iOS 26.0, macOS 26.0, tvOS 26.0, *) {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content
        }
#endif
    }
}

extension View {
    func appChromedContainer(
        cornerRadius: CGFloat = 22,
        tint: Color? = nil,
        interactive: Bool = false,
        shadowOpacity: Double = 0.9
    ) -> some View {
        modifier(
            AppGlassBackground(
                cornerRadius: cornerRadius,
                tint: tint,
                interactive: interactive,
                shadowOpacity: shadowOpacity
            )
        )
    }

    func appGlassButtonStyle(prominent: Bool = false) -> some View {
        modifier(AppGlassButtonStyleModifier(prominent: prominent))
    }
}

#Preview {
    ZStack {
        AppBackgroundView()
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "Section")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(verbatim: "This is a preview of shared app chrome styles.")
                .font(.body)
        }
        .padding(18)
        .appChromedContainer()
        .padding()
    }
}
