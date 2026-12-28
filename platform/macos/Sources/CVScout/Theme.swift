import CoreText
import SwiftUI

/// The colors of the YTD / Abacus Binary look. Taken from platform/web/website/src/styles/theme.css.
extension Color {
    static let page = Color(light: 0xFFFFFF, dark: 0x101010)
    static let ink = Color(light: 0x101010, dark: 0xFFFFFF)
    static let muted = Color(light: 0x555555, dark: 0xCCCCCC)
    static let mutedSoft = Color(light: 0x6E6E6E, dark: 0x888888)
    static let hairline = Color(light: 0xE0E0E0, dark: 0x555555)
    static let borderStrong = Color(light: 0x101010, dark: 0xCCCCCC)
    static let borderSoft = Color(light: 0xC8C8C8, dark: 0x888888)
    static let primaryFill = Color(light: 0x101010, dark: 0xCCCCCC)
    static let primaryFillHover = Color(light: 0x6E6E6E, dark: 0xEFEFEF)
    static let primaryInk = Color(light: 0xFFFFFF, dark: 0x101010)
    static let rowHover = Color(light: 0xF5F5F5, dark: 0x1C1C1C)
    static let cellEmpty = Color(light: 0xE0E0E0, dark: 0x333333)
    static let cellOver = Color(light: 0x6E6E6E, dark: 0x999999)
    static let danger = Color(light: 0xC02626, dark: 0xFF6B6B)
    /// The one hue the app owns. It doesn't change between light and dark.
    static let brand = Color(red: 1, green: 149 / 255, blue: 31 / 255)
    static let brandInk = Color(light: 0xA35400, dark: 0xFF951F)

    init(light: UInt32, dark: UInt32) {
        self.init(
            nsColor: NSColor(name: nil) { appearance in
                let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(
                    srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
            })
    }
}

/// The color of text in a table row. A selected row is filled with the Mac's accent color, where only white can be read.
struct RowColor: ShapeStyle {
    let color: Color

    init(_ color: Color) { self.color = color }

    func resolve(in environment: EnvironmentValues) -> Color {
        environment.backgroundProminence == .increased ? Color(nsColor: .alternateSelectedControlTextColor) : color
    }
}

enum Fonts {
    /// Doto comes with the app, with its license next to it.
    static func register() {
        let file = DataFolder.fonts.appending(path: "Doto-Black.ttf")
        if !CTFontManagerRegisterFontsForURL(file as CFURL, .process, nil) { Log.write("The heading font can't be loaded") }
    }
}

extension Font {
    static func mono(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
    static func dots(_ size: CGFloat) -> Font { .custom("DotoBlack-Black", fixedSize: size) }
}

/// A heading in the dot-matrix face.
struct Heading: View {
    let text: String
    var size: CGFloat = 20

    init(_ text: String, size: CGFloat = 20) { (self.text, self.size) = (text, size) }

    var body: some View {
        Text(text).font(.dots(size)).tracking(size * 0.04).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// The one voice for labels: small, uppercase and spaced out.
    func microLabel() -> some View {
        font(.mono(12)).tracking(0.96).textCase(.uppercase).foregroundStyle(Color.mutedSoft)
    }

    /// Small text to be read as a sentence.
    func note() -> some View {
        font(.mono(12)).lineSpacing(3).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
    }

    /// A box with a thin line around it.
    func panel() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.hairline))
    }
}

struct ScoutButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, danger }
    var kind = Kind.secondary

    func makeBody(configuration: Configuration) -> some View { Face(kind: kind, configuration: configuration) }

    private struct Face: View {
        let kind: Kind
        let configuration: Configuration
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let isLit = isHovered && isEnabled
            let shape = RoundedRectangle(cornerRadius: 6)
            configuration.label
                .font(.mono(12)).tracking(0.96).textCase(.uppercase).lineLimit(1)
                .padding(.horizontal, 12).frame(height: 35)
                .foregroundStyle(kind == .primary ? Color.primaryInk : kind == .danger ? .danger : .ink)
                .background(kind == .primary ? (isLit ? Color.primaryFillHover : .primaryFill) : .page, in: shape)
                .overlay(shape.strokeBorder(kind == .danger ? Color.danger : isLit ? .borderStrong : .mutedSoft))
                .contentShape(shape)
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
                .onHover { isHovered = $0 }
        }
    }
}

extension ButtonStyle where Self == ScoutButtonStyle {
    static var scoutPrimary: ScoutButtonStyle { .init(kind: .primary) }
    static var scout: ScoutButtonStyle { .init(kind: .secondary) }
    static var scoutDanger: ScoutButtonStyle { .init(kind: .danger) }
}

/// The mark: nine octagons.
struct Mark: View {
    private let orange = [false, false, true, false, true, true, true, true, true]

    var body: some View {
        Canvas { context, size in
            let unit = size.width / 1000
            for (n, isOrange) in orange.enumerated() {
                let place = CGRect(x: (20 + 330 * Double(n % 3)) * unit, y: (20 + 330 * Double(n / 3)) * unit, width: 300 * unit, height: 300 * unit)
                context.fill(Octagon(cut: 40 / 300).path(in: place), with: .color(isOrange ? .brand : Color(white: 0.53, opacity: 0.53)))
            }
        }
        .accessibilityHidden(true)
    }
}

struct Octagon: Shape {
    var cut = 0.2

    func path(in rect: CGRect) -> Path {
        let c = rect.width * cut
        return Path { path in
            path.addLines([
                CGPoint(x: rect.minX + c, y: rect.minY), CGPoint(x: rect.maxX - c, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY + c),
                CGPoint(x: rect.maxX, y: rect.maxY - c), CGPoint(x: rect.maxX - c, y: rect.maxY), CGPoint(x: rect.minX + c, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.maxY - c), CGPoint(x: rect.minX, y: rect.minY + c),
            ])
            path.closeSubpath()
        }
    }
}
