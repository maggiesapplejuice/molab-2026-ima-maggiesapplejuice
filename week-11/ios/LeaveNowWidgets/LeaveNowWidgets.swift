import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LeaveNowWidgetsBundle: WidgetBundle {
    var body: some Widget {
        LeaveActivityWidget()
    }
}

/// Chud colors (the widget can't see the app's Theme, so they're repeated here).
private enum Ink {
    static let paper = Color(red: 0.957, green: 0.937, blue: 0.886)
    static let grid = Color(red: 0.72, green: 0.78, blue: 0.84)
    static let ink = Color(red: 0.17, green: 0.14, blue: 0.11)
    static let brown = Color(red: 0.52, green: 0.38, blue: 0.20)
    static let tan = Color(red: 0.96, green: 0.86, blue: 0.66)
    static let red = Color(red: 0.82, green: 0.15, blue: 0.16)
    static let green = Color(red: 0.49, green: 0.76, blue: 0.26)
    static let peach = Color(red: 1.0, green: 0.62, blue: 0.40)
    static let yellow = Color(red: 1.0, green: 0.91, blue: 0.30)

    static func accent(_ s: LeaveAttributes.ContentState) -> Color {
        if s.status == "go" || s.leaveDate <= Date() { return red }
        if s.status == "late" { return peach }
        return s.leaveDate.timeIntervalSinceNow < 300 ? peach : green
    }
}

struct LeaveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LeaveAttributes.self) { context in
            LockScreenView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(Ink.paper)
                .activitySystemActionForegroundColor(Ink.ink)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Lines(lines: s.lines, size: 28).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Countdown(state: s, color: Ink.paper)
                        .font(.marker(26))
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 110)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.summary).font(.app(17)).foregroundStyle(Ink.paper)
                        Text("\(context.attributes.arrive ?? "there") by \(s.arriveDate, style: .time)")
                            .font(.app(14)).foregroundStyle(Ink.paper.opacity(0.65))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Lines(lines: Array(s.lines.prefix(2)), size: 18)
            } compactTrailing: {
                Countdown(state: s, color: Ink.yellow)
                    .font(.marker(13))
                    .frame(maxWidth: 52)
            } minimal: {
                Lines(lines: Array(s.lines.prefix(1)), size: 18)
            }
            .keylineTint(Ink.yellow)
        }
    }
}

private struct Lines: View {
    let lines: [String]
    let size: CGFloat
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                LineBullet(line: line, size: size)
            }
        }
    }
}

/// Counts down to leave-at on the phone itself, so it stays exact between pushes.
private struct Countdown: View {
    let state: LeaveAttributes.ContentState
    var color: Color = Ink.ink
    var body: some View {
        if state.status == "go" || state.leaveDate <= Date() {
            Text("go!").foregroundStyle(Ink.red)
        } else {
            Text(timerInterval: Date()...state.leaveDate, countsDown: true)
                .foregroundStyle(color)
        }
    }
}

/// Faint graph-paper grid.
private struct Grid: Shape {
    var cell: CGFloat = 12
    func path(in r: CGRect) -> Path {
        var p = Path()
        var x = r.minX
        while x <= r.maxX { p.move(to: CGPoint(x: x, y: r.minY)); p.addLine(to: CGPoint(x: x, y: r.maxY)); x += cell }
        var y = r.minY
        while y <= r.maxY { p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y)); y += cell }
        return p
    }
}

/// Hand-drawn loop for circling the countdown.
private struct Loop: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY)
        for i in 0...90 {
            let t = Double(i) / 90
            let a = -2.0 + t * 2.2 * .pi
            let k = 1 + 0.035 * sin(t * 8 + 1) - t * 0.04
            let pt = CGPoint(x: c.x + cos(a) * r.width / 2 * k, y: c.y + sin(a) * r.height / 2 * k)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        return p
    }
}

private struct LockScreenView: View {
    let attributes: LeaveAttributes
    let state: LeaveAttributes.ContentState

    var body: some View {
        let accent = Ink.accent(state)
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(state.status == "go" || state.leaveDate <= Date() ? "leave now!"
                     : state.status == "estimate" ? "leave in about" : "leave in")
                    .font(.marker(20))
                    .foregroundStyle(Ink.red)
                    .rotationEffect(.degrees(-2), anchor: .leading)
                HStack(spacing: 6) {
                    Lines(lines: state.lines, size: 24)
                    Text(state.summary)
                        .font(.app(16))
                        .foregroundStyle(Ink.ink)
                        .lineLimit(1)
                }
                Text("\(attributes.arrive ?? "there") by \(state.arriveDate, style: .time)\(state.status == "late" ? " (late)" : "")")
                    .font(.app(14))
                    .foregroundStyle(Ink.ink.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            ZStack {
                Ellipse().fill(accent.opacity(0.35)).padding(6)
                Loop().stroke(Ink.ink, style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                Countdown(state: state)
                    .font(.marker(26))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            }
            .frame(width: 118, height: 74)
        }
        .padding(16)
        .background(Grid().stroke(Ink.grid.opacity(0.35), lineWidth: 0.6))
    }
}
