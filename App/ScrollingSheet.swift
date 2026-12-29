import SwiftUI

/// A sheet as tall as its content up to `maxHeight`. Content that outgrows
/// it, such as a deep path or a long translation, scrolls; the buttons stay
/// below it, so Cancel and the action are always in view.
struct ScrollingSheet<Content: View, Actions: View>: View {
    let width: CGFloat
    var maxHeight: CGFloat = 560
    var spacing: CGFloat = 14
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: spacing) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .top], 24)
                    // Room for the focus ring of a field on the last line.
                    .padding(.bottom, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
            HStack { actions }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, spacing - 4)
                .padding([.horizontal, .bottom], 24)
        }
        .frame(width: width)
        .frame(maxHeight: maxHeight)
    }
}
