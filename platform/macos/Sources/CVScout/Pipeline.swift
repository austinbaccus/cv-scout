import CVScoutCore
import SwiftUI

/// The way of a job from being found to getting an offer: a circle for each stage, with how many jobs are there now, and lines to the
/// stages that can come after it. A straight line is progress, one that goes up ends there, and one that goes down needs more work.
struct Pipeline: View {
    /// nil until they're counted.
    let counts: [JobStage: Int]?
    let open: JobStage?
    let pick: (JobStage) -> Void

    /// How far down each circle is: progress is in the middle, dead ends above it, and what needs more work below it.
    private static let progress: CGFloat = 0.5
    private static let deadEnd: CGFloat = 0
    private static let needsWork: CGFloat = 1
    /// How far two circles of a column are from each other.
    private static let apart: CGFloat = 0.5

    /// Where the middle of each circle is: its column, and how far down it is. The jobs that nobody has found yet are in column 0.
    private var places: [(stage: JobStage, column: CGFloat, y: CGFloat)] {
        // The jobs that the user withdrew get a column of their own, once there are any.
        let interview: CGFloat = hasWithdrawn ? 9 : 8
        var places: [(stage: JobStage, column: CGFloat, y: CGFloat)] = [
            (.found, 1, Self.progress), (.notInterested, 2, Self.deadEnd), (.rated, 2, Self.progress), (.badFit, 3, Self.deadEnd),
            (.resumeMade, 3, Self.progress), (.resumeNeedsWork, 4, Self.needsWork), (.screened, 4, Self.progress),
            (.toApprove, 5, Self.progress), (.needsAttention, 6, Self.needsWork), (.approved, 6, Self.progress),
            (.applied, 7, Self.progress), (.noInterview, 8, Self.deadEnd),
            (.interview, interview, Self.progress), (.noOffer, interview + 1, Self.deadEnd), (.offer, interview + 1, Self.progress),
        ]
        if hasWithdrawn { places.append((.withdrawn, 9, Self.deadEnd)) }
        return places
    }
    private var lastColumn: CGFloat { hasWithdrawn ? 10 : 9 }
    private var hasWithdrawn: Bool { open == .withdrawn || (counts?[.withdrawn] ?? 0) > 0 }

    private static let lines: [(from: JobStage, to: JobStage)] = [
        (.found, .rated), (.found, .notInterested), (.rated, .resumeMade), (.rated, .badFit), (.resumeMade, .screened),
        (.resumeMade, .resumeNeedsWork), (.screened, .toApprove),
        (.toApprove, .approved), (.toApprove, .needsAttention), (.approved, .applied), (.applied, .interview),
        (.applied, .noInterview), (.applied, .withdrawn), (.interview, .offer), (.interview, .noOffer),
    ]
    /// What fits between two circles: a name on three lines, or one on a line with a command on two. The names that are longer than
    /// that with their command have no circle below them.
    private static let nameHeight: CGFloat = 45
    private static let longestLabel: CGFloat = 58
    private static let gap: CGFloat = 5
    private static let margin: CGFloat = 10

    var body: some View {
        GeometryReader { area in
            let room = area.size.width - 2 * Self.margin
            let circle = circle(room: room, height: min(area.size.height, 620))
            // Half a circle or half a name sticks out on both sides.
            let width = min(room - max(circle, 76), 1400)
            let middles = middles(in: area.size, width: width, circle: circle)
            let column = width / lastColumn
            // The jobs that nobody has found yet come before the first circle.
            let unfound = middles[.found].map { CGPoint(x: $0.x - column, y: $0.y) }
            let ends: [(CGPoint?, CGPoint?)] = [(unfound, middles[.found])] + Self.lines.map { (middles[$0.from], middles[$0.to]) }
            ZStack {
                Path { path in
                    for (from, to) in ends {
                        guard let from, let to else { continue }
                        let start = CGPoint(x: from.x + circle / 2, y: from.y)
                        let end = CGPoint(x: to.x - circle / 2, y: to.y)
                        // A line that passes a column stays level until it's past the circle there.
                        let bend = max(start.x, to.x - column + circle / 2)
                        let halfway = (bend + end.x) / 2
                        path.move(to: start)
                        path.addLine(to: CGPoint(x: bend, y: start.y))
                        path.addCurve(to: end, control1: CGPoint(x: halfway, y: start.y), control2: CGPoint(x: halfway, y: end.y))
                    }
                }
                .stroke(.tertiary, lineWidth: 1.5)
                .accessibilityHidden(true)
                if let unfound {
                    // There is no list to open, so it's no button.
                    Text("?").font(numbers(circle)).foregroundStyle(.secondary).frame(width: circle, height: circle)
                        .overlay(Circle().strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])))
                        .contentShape(Circle()).help("Jobs that are out there, and not found yet").accessibilityLabel("Jobs not found yet")
                        .position(unfound)
                    label(["Jobs not", "found"], command: "/cv-find-jobs", isOpen: false, width: column - 6)
                        .position(labelPlace(under: unfound, circle: circle))
                }
                ForEach(JobStage.allCases, id: \.self) { stage in
                    if let middle = middles[stage] {
                        Bubble(stage: stage, count: counts.map { $0[stage] ?? 0 }, size: circle, isOpen: stage == open) { pick(stage) }
                            .position(middle)
                        label(stage.lines, command: stage.command, isOpen: stage == open, width: column - 6)
                            .position(labelPlace(under: middle, circle: circle))
                    }
                }
            }
        }
        // The names have it behind them too, so it has to be the same.
        .background(.background)
        .accessibilityElement(children: .contain).accessibilityLabel("Jobs by stage")
    }

    private func label(_ lines: [String], command: String?, isOpen: Bool, width: CGFloat) -> some View {
        VStack(spacing: 3) {
            Text(lines.joined(separator: "\n")).font(.system(size: 11, weight: isOpen ? .semibold : .regular)).foregroundStyle(isOpen ? .primary : .secondary)
                .accessibilityHidden(true)
            if let command {
                // On two lines where one would run into the next column.
                ViewThatFits(in: .horizontal) {
                    Text(command).fixedSize()
                    Text(broken(command)).fixedSize()
                }
                .font(.system(size: 10, design: .monospaced)).frame(width: width).foregroundStyle(.tint)
                .help("Type \(command) in Claude to move these jobs on")
            }
        }
        // In a small window a line can pass right behind it.
        .multilineTextAlignment(.center).fixedSize().background(.background)
        .frame(height: Self.longestLabel, alignment: .top)
    }

    private func labelPlace(under middle: CGPoint, circle: CGFloat) -> CGPoint {
        CGPoint(x: middle.x, y: middle.y + circle / 2 + Self.gap + Self.longestLabel / 2)
    }

    /// The last word of a command on a line of its own.
    private func broken(_ command: String) -> String {
        guard let dash = command.lastIndex(of: "-") else { return command }
        return "\(command[...dash])\n\(command[command.index(after: dash)...])"
    }

    /// The largest that leaves room for the name between two circles of a column, and for a line between two columns.
    private func circle(room: CGFloat, height: CGFloat) -> CGFloat {
        let name = Self.gap + Self.nameHeight
        let between = Self.apart * (height - Self.gap - Self.longestLabel - 2 * Self.margin) - name - 2
        return min(max(30, between / (1 + Self.apart)), 96, 0.62 * room / (lastColumn + 0.62))
    }

    /// In a very large window the circles stay close enough to be seen as one picture.
    private func middles(in area: CGSize, width: CGFloat, circle: CGFloat) -> [JobStage: CGPoint] {
        // The lowest circle can have a name and a command that take two lines each.
        let label = Self.gap + Self.longestLabel
        let height = min(area.height, 620) - circle - label - 2 * Self.margin
        let left = (area.width - width) / 2
        let top = (area.height - height - label) / 2
        return Dictionary(
            uniqueKeysWithValues: places.map {
                ($0.stage, CGPoint(x: left + $0.column / lastColumn * width, y: top + $0.y * height))
            })
    }
}

/// The numbers in the circles.
private func numbers(_ circle: CGFloat) -> Font { .system(size: circle * 0.32, weight: .semibold, design: .rounded).monospacedDigit() }

private struct Bubble: View {
    let stage: JobStage
    let count: Int?
    let size: CGFloat
    let isOpen: Bool
    let pick: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: pick) {
            Text(count.map(short) ?? "").font(numbers(size)).lineLimit(1).minimumScaleFactor(0.5).padding(.horizontal, size * 0.1)
                .foregroundStyle(isOpen ? AnyShapeStyle(.white) : count == 0 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .frame(width: size, height: size)
                .background(isOpen ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary.opacity(isHovered ? 1 : 0.5)), in: Circle())
                // The lines end at the circle, and don't show through it.
                .background(.background, in: Circle())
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
