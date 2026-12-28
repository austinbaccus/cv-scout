import SwiftUI

/// A color for something in a table row. A selected row is filled with the Mac's accent color, where only white can be seen.
/// Text in the standard styles, such as `.secondary`, does this by itself.
struct RowColor: ShapeStyle {
    let color: Color

    init(_ color: Color) { self.color = color }

    func resolve(in environment: EnvironmentValues) -> Color {
        environment.backgroundProminence == .increased ? Color(nsColor: .alternateSelectedControlTextColor) : color
    }
}

extension View {
    /// Small text that explains something.
    func note() -> some View {
        font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    /// A quiet background, to set something apart from what is around it.
    func inset() -> some View { background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8)) }
}

/// A group of things that belong together, with its name above it.
struct Card<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) { (self.title, self.content) = (title, content()) }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) { content }
                .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } label: {
            Text(title).font(.headline).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
        }
    }
}
