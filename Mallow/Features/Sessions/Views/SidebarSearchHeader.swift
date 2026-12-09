#if os(visionOS)
import SwiftUI

struct SidebarSearchHeader: View {
    @Binding var searchText: String

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("CHAT_SEARCH_PLACEHOLDER", text: $searchText)
                    .textFieldStyle(.plain)

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("SEARCH_ACTION_CLEAR"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 18, style: .continuous), displayMode: .always)
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity)
        .background {
            Rectangle()
                .fill(.bar)
                .ignoresSafeArea(edges: .top)
        }
        .overlay(alignment: .bottom) {
            Divider()
                .overlay(ChatTheme.separator)
        }
    }
}
#endif
