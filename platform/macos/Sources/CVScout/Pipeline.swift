import CVScoutCore
import SwiftUI

/// The way of a job from being found to being hired: a circle for each stage, with how many jobs are there now, and lines to the
/// stages that can come after it.
struct Pipeline: View {
    /// nil until they're counted.
    let counts: [JobStage: Int]?
    let open: JobStage?
    let pick: (JobStage) -> Void

    /// Where the middle of each circle is: its column, and how far down it is. The ones that have a command under them have nothing
    /// else below.
    private static let places: [(stage: JobStage, column: CGFloat, y: CGFloat)] = [
        (.found, 1, 0.5), (.notInterested, 2, 0), (.closed, 2, 0.5), (.rated, 2, 1), (.badFit, 3, 0.5), (.resumeMade, 3, 1),
        (.prepared, 4, 1), (.needsAttention, 5, 0.5), (.toApprove, 5, 1), (.approved, 6, 1), (.applied, 7, 0.5), (.waiting, 8, 0),
        (.interview, 8, 0.5), (.noInterview, 8, 1), (.withdrawn, 9, 0), (.offer, 9, 0.5), (.noOffer, 9, 1),
    ]
    private static let lastColumn: CGFloat = 9
    /// How far two circles of a column are from each other.
    private static let apart: CGFloat = 0.5
    private static let lines: [(from: JobStage, to: JobStage)] = [
        (.found, .notInterested), (.found, .closed), (.found, .rated), (.rated, .badFit), (.rated, .resumeMade), (.resumeMade, .prepared),
        (.prepared, .needsAttention), (.prepared, .toApprove), (.toApprove, .approved), (.approved, .applied), (.applied, .waiting),
        (.applied, .interview), (.applied, .noInterview), (.waiting, .withdrawn), (.interview, .offer), (.interview, .noOffer),
    ]
    /// The height of a name on two lines.
    private static let nameHeight: CGFloat = 26
    private static let commandHeight: CGFloat = 26
    private static let gap: CGFloat = 5
    private static let margin: CGFloat = 10

    var body: some View {
        GeometryReader { area in
            let width = min(area.size.width - 2 * (Self.margin + 46), 1400)
            let circle = circle(width: width, height: min(area.size.height, 620))
            let middles = middles(in: area.size, width: width, circle: circle)
            let column = width / Self.lastColumn
            // The jobs that nobody has found yet come before the first circle.
            let unfound = middles[.found].map { CGPoint(x: $0.x - column, y: $0.y) }
            let ends: [(CGPoint?, CGPoint?)] = [(unfound, middles[.found])] + Self.lines.map { (middles[$0.from], middles[$0.to]) }
            ZStack {
                Path { path in
                    for (from, to) in ends {
                        guard let from, let to else { continue }
                        let start = CGPoint(x: from.x + circle / 2, y: from.y)
                        let end = CGPoint(x: to.x - circle / 2, y: to.y)
                        let halfway = (start.x + end.x) / 2
                        path.move(to: start)
                        path.addCurve(to: end, control1: CGPoint(x: halfway, y: start.y), control2: CGPoint(x: halfway, y: end.y))
                    }
                }
                .stroke(Color.mutedSoft, lineWidth: 1.5)
                .accessibilityHidden(true)
                if let unfound {
                    // There is no list to open, so it's no button.
                    Text("?").font(.dots(circle * 0.36)).foregroundStyle(Color.mutedSoft).frame(width: circle, height: circle)
                        .overlay(Circle().strokeBorder(Color.mutedSoft, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])))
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
        .accessibilityElement(children: .contain).accessibilityLabel("Jobs by stage")
    }

    private func label(_ lines: [String], command: String?, isOpen: Bool, width: CGFloat) -> some View {
        VStack(spacing: 3) {
            Text(lines.joined(separator: "\n")).tracking(0.5).textCase(.uppercase).foregroundStyle(isOpen ? Color.ink : .muted)
                .accessibilityHidden(true)
            if let command {
                // On two lines where one would run into the next column.
                ViewThatFits(in: .horizontal) {
                    Text(command).fixedSize()
                    Text(broken(command)).fixedSize()
                }
                .frame(width: width).foregroundStyle(Color.brandInk)
                .help("Type \(command) in Claude to move these jobs on")
            }
        }
        .font(.mono(10)).multilineTextAlignment(.center).fixedSize()
        .frame(height: Self.nameHeight + Self.commandHeight, alignment: .top)
    }

    private func labelPlace(under middle: CGPoint, circle: CGFloat) -> CGPoint {
        CGPoint(x: middle.x, y: middle.y + circle / 2 + Self.gap + (Self.nameHeight + Self.commandHeight) / 2)
    }

    /// The last word of a command on a line of its own.
    private func broken(_ command: String) -> String {
        guard let dash = command.lastIndex(of: "-") else { return command }
        return "\(command[...dash])\n\(command[command.index(after: dash)...])"
    }

    /// Withdrawn only shows up once there is one.
    private func isShown(_ stage: JobStage) -> Bool { stage != .withdrawn || stage == open || (counts?[stage] ?? 0) > 0 }

    /// The largest that leaves room for the name between two circles of a column, and for a line between two columns.
    private func circle(width: CGFloat, height: CGFloat) -> CGFloat {
        let name = Self.gap + Self.nameHeight
        let room = Self.apart * (height - name - Self.commandHeight - 2 * Self.margin) - name - 2
        return min(max(30, room / (1 + Self.apart)), 96, width / Self.lastColumn * 0.62)
    }

    /// In a very large window the circles stay close enough to be seen as one picture.
    private func middles(in area: CGSize, width: CGFloat, circle: CGFloat) -> [JobStage: CGPoint] {
        let label = Self.gap + Self.nameHeight + Self.commandHeight
        let height = min(area.height, 620) - circle - label - 2 * Self.margin
        let left = (area.width - width) / 2
        let top = (area.height - height - label) / 2
        return Dictionary(
            uniqueKeysWithValues: Self.places.filter { isShown($0.stage) }.map {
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
