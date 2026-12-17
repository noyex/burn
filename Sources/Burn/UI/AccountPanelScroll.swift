import SwiftUI

/// Keeps the footer and editor actions within reach when a group expands or has many members.
struct AccountPanelScroll<Content: View>: View {
    let maxHeight: CGFloat
    var shadowPadding: CGFloat = 0
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat?

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, shadowPadding)
                .padding(.vertical, shadowPadding / 2)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(contentHeight ?? maxHeight, maxHeight))
        .padding(.horizontal, -shadowPadding)
        .padding(.vertical, -shadowPadding / 2)
    }
}
