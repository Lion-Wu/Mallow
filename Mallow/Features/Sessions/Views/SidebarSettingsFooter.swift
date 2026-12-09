#if os(macOS) || os(visionOS)
import SwiftUI

struct SidebarSettingsFooter: View {
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            #if os(macOS)
            if #available(macOS 26.0, *) {
                SettingsLink { label }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: cornerRadius))
                    .controlSize(.mini)
                    .padding(.horizontal, outerHorizontalPadding)
                    .padding(.vertical, outerVerticalPadding)
            } else {
                SettingsLink {
                    label
                        .appChromedContainer(cornerRadius: cornerRadius, interactive: true, shadowOpacity: 0.24)
                        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                        .padding(.horizontal, outerHorizontalPadding)
                        .padding(.vertical, outerVerticalPadding)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .controlSize(.mini)
            }
            #else
            Button(action: onOpenSettings) {
                label
                    .appChromedContainer(cornerRadius: cornerRadius, interactive: true, shadowOpacity: 0.24)
                    .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, outerHorizontalPadding)
            .padding(.vertical, outerVerticalPadding)
            #endif
        }
        .background(.bar)
    }

    #if os(macOS)
    private let cornerRadius: CGFloat = 22
    private let outerHorizontalPadding: CGFloat = 12
    private let outerVerticalPadding: CGFloat = 6
    private let innerHorizontalPadding: CGFloat = 14
    private let innerVerticalPadding: CGFloat = 7
    #else
    private let cornerRadius: CGFloat = 18
    private let outerHorizontalPadding: CGFloat = 20
    private let outerVerticalPadding: CGFloat = 12
    private let innerHorizontalPadding: CGFloat = 16
    private let innerVerticalPadding: CGFloat = 12
    #endif

    private var label: some View {
        HStack(spacing: 10) {
            Spacer(minLength: 0)
            Image(systemName: "gear")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
            Text(LocalizedStringResource("SETTINGS_TITLE", defaultValue: "Settings"))
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, innerHorizontalPadding)
        .padding(.vertical, innerVerticalPadding)
        .frame(maxWidth: .infinity)
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}
#endif
