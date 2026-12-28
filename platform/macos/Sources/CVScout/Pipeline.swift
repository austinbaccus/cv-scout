import CVScoutCore
import SwiftUI

/// The way of a job from being found to being applied to: a circle for each stage, with how many jobs are there now, and lines
/// between them. Each stage goes on to the next one, below it, or ends in the one above it.
struct Pipeline: View {
    /// nil until they're counted.
    let counts: [JobStage: Int]?
    let open: JobStage?
    let pick: (JobStage) -> Void

    /// Where the middle of each circle is, from 0 to 1 in both directions.
    private static let places: [(stage: JobStage, x: CGFloat, y: CGFloat)] = [
        (.new, 0, 0.17), (.notInterested, 0.36, 0), (.fitRated, 0.36, 0.48), (.lowFit, 0.68, 0.27), (.resumeCreated, 0.68, 0.74),
        (.resumeNeedsWork, 1, 0.52), (.applied, 1, 1),
    ]
    private static let lines: [(from: JobStage, to: JobStage)] = [
        (.new, .notInterested), (.new, .fitRated), (.fitRated, .lowFit), (.fitRated, .resumeCreated), (.resumeCreated, .resumeNeedsWork),
        (.resumeCreated, .applied),
    ]
    private static let labelHeight: CGFloat = 16
    private static let labelGap: CGFloat = 5

    var body: some View {
        GeometryReader { area in
            // Small enough that a circle and its name fit above the circle below it.
            let circle = min(max(36, area.size.height * 0.3 - 24), 96)
            let middles = middles(in: area.size, circle: circle)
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
                        Text(stage.name).font(.mono(circle < 60 ? 11 : 12)).tracking(0.88).textCase(.uppercase).lineLimit(1).fixedSize()
                            .foregroundStyle(stage == open ? Color.ink : .muted)
                            .position(x: middle.x, y: middle.y + circle / 2 + Self.labelGap + Self.labelHeight / 2)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Jobs by stage")
    }

    /// In a very large window the circles stay close enough to be seen as one picture.
    private func middles(in area: CGSize, circle: CGFloat) -> [JobStage: CGPoint] {
        // The names are wider than the circles.
        let width = min(area.width - 2 * max(circle / 2, 60) - 40, 1100)
        let height = min(area.height - circle - Self.labelGap - Self.labelHeight - 20, 560)
        let left = (area.width - width) / 2
        let top = (area.height - height - Self.labelGap - Self.labelHeight) / 2
        return Dictionary(uniqueKeysWithValues: Self.places.map { ($0.stage, CGPoint(x: left + $0.x * width, y: top + $0.y * height)) })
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
