import CVScoutCore
import SwiftUI

/// The way of a job from being found to being hired: a circle for each stage, with how many jobs are there now, and lines to the
/// stages that can come after it.
struct Pipeline: View {
    /// nil until they're counted.
    let counts: [JobStage: Int]?
    let open: JobStage?
    let pick: (JobStage) -> Void

    /// Where the middle of each circle is: which column it's in, and how far down from 0 to 1. Two circles of a column are at least
    /// `apart` from each other.
    private static let places: [(stage: JobStage, column: CGFloat, y: CGFloat)] = [
        (.found, 0, 0.28), (.notInterested, 1, 0), (.rated, 1, 0.58), (.badFit, 2, 0.1), (.resumeMade, 2, 0.74), (.prepared, 3, 0.74),
        (.needsAttention, 4, 0.12), (.toApprove, 4, 1), (.applied, 5, 0.56), (.noInterview, 6, 0), (.interview, 6, 0.6),
        (.hired, 7, 0.28), (.notHired, 7, 0.9),
    ]
    private static let lastColumn: CGFloat = 7
    private static let apart: CGFloat = 0.56
    private static let lines: [(from: JobStage, to: JobStage)] = [
        (.found, .notInterested), (.found, .rated), (.rated, .badFit), (.rated, .resumeMade), (.resumeMade, .prepared),
        (.prepared, .needsAttention), (.prepared, .toApprove), (.prepared, .applied), (.applied, .noInterview), (.applied, .interview),
        (.interview, .hired), (.interview, .notHired),
    ]
    /// Names take two lines at most.
    private static let labelHeight: CGFloat = 30
    private static let labelGap: CGFloat = 5
    private static let margin: CGFloat = 10

    var body: some View {
        GeometryReader { area in
            let width = min(area.size.width - 2 * (Self.margin + 46), 1400)
            let circle = circle(width: width, height: min(area.size.height, 620))
            let middles = middles(in: area.size, width: width, circle: circle)
            ZStack {
                Path { path in
                    for line in Self.lines {
                        guard let from = middles[line.from], let to = middles[line.to] else { continue }
                        let start = CGPoint(x: from.x + circle / 2, y: from.y)
                        let end = CGPoint(x: to.x - circle / 2, y: to.y)
                        let halfway = (start.x + end.x) / 2
                        path.move(to: start)
                        path.addCurve(to: end, control1: CGPoint(x: halfway, y: start.y), control2: CGPoint(x: halfway, y: end.y))
                    }
                }
                .stroke(Color.mutedSoft, lineWidth: 1.5)
                .accessibilityHidden(true)
                ForEach(JobStage.allCases, id: \.self) { stage in
                    if let middle = middles[stage] {
                        Bubble(stage: stage, count: counts.map { $0[stage] ?? 0 }, size: circle, isOpen: stage == open) { pick(stage) }
                            .position(middle)
                        // Each word goes on its own line, except the short ones of "Ready to approve".
                        Text(stage == .toApprove ? "Ready to\napprove" : stage.name.replacing(" ", with: "\n"))
                            .font(.mono(11)).tracking(0.66).textCase(.uppercase).multilineTextAlignment(.center).fixedSize()
                            .foregroundStyle(stage == open ? Color.ink : .muted)
                            .frame(height: Self.labelHeight, alignment: .top)
                            .position(x: middle.x, y: middle.y + circle / 2 + Self.labelGap + Self.labelHeight / 2)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Jobs by stage")
    }

    /// The largest that leaves room for the name between two circles of a column, and for a line between two columns.
    private func circle(width: CGFloat, height: CGFloat) -> CGFloat {
        let label = Self.labelGap + Self.labelHeight
        let room = Self.apart * (height - label - 2 * Self.margin) - label - 4
        return min(max(34, room / (1 + Self.apart)), 96, width / Self.lastColumn * 0.62)
    }

    /// In a very large window the circles stay close enough to be seen as one picture.
    private func middles(in area: CGSize, width: CGFloat, circle: CGFloat) -> [JobStage: CGPoint] {
        let label = Self.labelGap + Self.labelHeight
        let height = min(area.height, 620) - circle - label - 2 * Self.margin
        let left = (area.width - width) / 2
        let top = (area.height - height - label) / 2
        return Dictionary(
            uniqueKeysWithValues: Self.places.map {
                ($0.stage, CGPoint(x: left + $0.column / Self.lastColumn * width, y: top + $0.y * height))
            })
    }
}

private struct Bubble: View {
    let stage: JobStage
    let count: Int?
    let size: CGFloat
    let isOpen: Bool
    let pick: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: pick) {
            Text(count.map(short) ?? "").font(.dots(size * 0.36)).lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, size * 0.1)
                // The orange is the same in light and dark, so what is on it is too.
                .foregroundStyle(isOpen ? Color(light: 0x101010, dark: 0x101010) : .ink)
                .frame(width: size, height: size)
                .background(isOpen ? Color.brand : isHovered ? .rowHover : .page, in: Circle())
                .overlay(Circle().strokeBorder(isOpen || isHovered ? Color.brand : .borderStrong, lineWidth: 1.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("\(stage.meaning): \(CVScout.count(count ?? 0, "job"))")
        .accessibilityLabel("\(stage.name), \(CVScout.count(count ?? 0, "job"))")
        .accessibilityAddTraits(isOpen ? .isSelected : [])
        // The smoke test finds the circles by it.
        .accessibilityIdentifier("stage-\(stage.rawValue)")
    }

    /// Such as "2161" or "13K", to fit in the circle.
    private func short(_ n: Int) -> String { n.formatted(n < 10_000 ? .number.grouping(.never) : .number.notation(.compactName)) }
}
