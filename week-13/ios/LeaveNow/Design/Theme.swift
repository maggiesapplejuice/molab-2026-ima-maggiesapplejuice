import SwiftUI

/// Chud's look: warm paper, crayon handwriting, cobalt and navy ink, orange-red and brick for urgency,
/// periwinkle, butter, pink and lavender as soft highlighters. (Old token names are kept so every screen
/// picks up the palette; their values changed.)
enum Theme {
    // Paper and ink
    static let paper = Color(red: 0.953, green: 0.933, blue: 0.890)       // warm cream
    static let paper2 = Color(red: 0.918, green: 0.890, blue: 0.831)
    static let grid = Color(red: 0.122, green: 0.169, blue: 0.478)        // grain specks (used very faint)
    static let ink = Color(red: 0.122, green: 0.169, blue: 0.478)         // navy crayon: body text and outlines
    static let cobalt = Color(red: 0.153, green: 0.278, blue: 0.788)      // bright blue crayon: headlines
    static let brown = ink                     // outlines (was brown)
    static let tan = paper2
    // Urgency
    static let red = Color(red: 0.886, green: 0.325, blue: 0.227)         // orange-red: go, late, don't-miss
    static let brick = Color(red: 0.722, green: 0.161, blue: 0.184)       // brick red: main buttons
    static let maroon = Color(red: 0.431, green: 0.122, blue: 0.133)
    // Soft highlighters
    static let periwinkle = Color(red: 0.549, green: 0.620, blue: 0.918)
    static let lavender = Color(red: 0.851, green: 0.839, blue: 0.965)
    static let butter = Color(red: 0.969, green: 0.914, blue: 0.651)
    static let rose = Color(red: 0.788, green: 0.522, blue: 0.522)
    static let dustyBlue = Color(red: 0.616, green: 0.714, blue: 0.827)
    static let mustard = Color(red: 0.804, green: 0.706, blue: 0.416)
    static let card = paper
    static let lime = butter                   // "your train" highlight
    static let pink = Color(red: 0.957, green: 0.765, blue: 0.792)
    static let violet = periwinkle
    static let blue = dustyBlue
    static let mint = Color(red: 0.812, green: 0.878, blue: 0.945)         // pale blue
    static let peach = Color(red: 0.933, green: 0.561, blue: 0.447)        // coral
    static let lilac = lavender
    static let yellow = butter
    static let green = periwinkle
    static let greenDark = cobalt              // "done" / success
    static let dim = ink.opacity(0.6)
    static let faint = ink.opacity(0.12)

    /// How soon you need to leave decides the highlighter color.
    enum Mood: Equatable {
        case idle, calm, soon, go, late

        var colors: [Color] {
            switch self {
            case .idle: return [Theme.periwinkle, Theme.lavender, Theme.paper]
            case .calm: return [Theme.periwinkle, Theme.dustyBlue, Theme.butter]
            case .soon: return [Theme.peach, Theme.butter, Theme.pink]
            case .go: return [Theme.red, Theme.peach, Theme.butter]
            case .late: return [Theme.brick, Theme.red, Theme.pink]
            }
        }

        var accent: Color { colors[0] }

        static func forSeconds(_ s: Int?) -> Mood {
            guard let s else { return .idle }
            if s <= 0 { return .go }
            if s <= 5 * 60 { return .soon }
            return .calm
        }
    }
}

extension Font {
    /// Poster headline: thick marker.
    static func display(_ size: CGFloat) -> Font { .marker(size) }
    static func label(_ size: CGFloat = 13) -> Font { .app(size) }
}

extension View {
    func displayTracking(_ size: CGFloat) -> some View { self }
}

// MARK: - Wobble (the hand-drawn look)

/// Deterministic jitter so a shape looks hand-drawn but doesn't shimmer between frames.
private struct Jitter {
    var seed: Double
    func at(_ t: Double) -> Double {
        sin(t * 2.1 + seed) * 0.55 + sin(t * 5.3 + seed * 1.7) * 0.3 + sin(t * 11.0 + seed * 3.1) * 0.15
    }
}

/// A rounded rectangle drawn by hand: slightly wobbly edges, corners that don't quite match.
struct WobblyRect: Shape {
    var radius: CGFloat = 26
    var wobble: CGFloat = 2.2
    var seed: Double = 1

    func path(in r: CGRect) -> Path {
        let j = Jitter(seed: seed)
        let rad = min(radius, min(r.width, r.height) / 2)
        // Walk the perimeter of a rounded rect, nudging each point a little.
        var pts: [CGPoint] = []
        let steps = max(24, Int((r.width + r.height) / 10))
        func point(_ u: Double) -> CGPoint {
            // u in 0..<1 around the shape
            let w = r.width - 2 * rad, h = r.height - 2 * rad
            let arc = Double.pi / 2 * rad
            let total = 2 * Double(w + h) + 4 * arc
            var d = u * total
            func corner(_ cx: CGFloat, _ cy: CGFloat, _ start: Double) -> CGPoint {
                let a = start + d / Double(rad)
                return CGPoint(x: cx + cos(a) * rad, y: cy + sin(a) * rad)
            }
            if d < Double(w) { return CGPoint(x: r.minX + rad + CGFloat(d), y: r.minY) }; d -= Double(w)
            if d < arc { return corner(r.maxX - rad, r.minY + rad, -.pi / 2) }; d -= arc
            if d < Double(h) { return CGPoint(x: r.maxX, y: r.minY + rad + CGFloat(d)) }; d -= Double(h)
            if d < arc { return corner(r.maxX - rad, r.maxY - rad, 0) }; d -= arc
            if d < Double(w) { return CGPoint(x: r.maxX - rad - CGFloat(d), y: r.maxY) }; d -= Double(w)
            if d < arc { return corner(r.minX + rad, r.maxY - rad, .pi / 2) }; d -= arc
            if d < Double(h) { return CGPoint(x: r.minX, y: r.maxY - rad - CGFloat(d)) }; d -= Double(h)
            return corner(r.minX + rad, r.minY + rad, .pi)
        }
        for i in 0...steps {
            let u = Double(i) / Double(steps)
            let p = point(u.truncatingRemainder(dividingBy: 1))
            let n = CGFloat(j.at(u * 12)) * wobble
            pts.append(CGPoint(x: p.x + n, y: p.y - n * 0.6))
        }
        var path = Path()
        path.move(to: pts[0])
        for i in 1..<pts.count {
            let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
            path.addQuadCurve(to: mid, control: pts[i - 1])
        }
        // Overshoot the start a little, like a pen that doesn't stop exactly where it began.
        path.addLine(to: CGPoint(x: pts[1].x + 4, y: pts[1].y + 1.5))
        return path
    }
}

/// A hand-drawn circle: a loop that overshoots and doesn't close neatly.
struct ScribbleCircle: Shape {
    var turns: Double = 1.12
    var wobble: CGFloat = 0.05
    var seed: Double = 2
    var start: Double = -1.9

    func path(in r: CGRect) -> Path {
        let j = Jitter(seed: seed)
        let c = CGPoint(x: r.midX, y: r.midY)
        let rx = r.width / 2, ry = r.height / 2
        var p = Path()
        let n = 120
        for i in 0...n {
            let t = Double(i) / Double(n)
            let a = start + t * turns * 2 * .pi
            let k = 1 + CGFloat(j.at(t * 6)) * wobble - CGFloat(t) * 0.04
            let pt = CGPoint(x: c.x + cos(a) * rx * k, y: c.y + sin(a) * ry * k)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        return p
    }
}

/// A wobbly line from left to right (underlines, connectors).
struct ScribbleLine: Shape {
    var seed: Double = 3
    var wobble: CGFloat = 2
    var vertical = false
    func path(in r: CGRect) -> Path {
        let j = Jitter(seed: seed)
        var p = Path()
        let n = 30
        for i in 0...n {
            let t = Double(i) / Double(n)
            let off = CGFloat(j.at(t * 4)) * wobble
            let pt = vertical ? CGPoint(x: r.midX + off, y: r.minY + r.height * CGFloat(t))
                              : CGPoint(x: r.minX + r.width * CGFloat(t), y: r.midY + off)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        return p
    }
}

/// A highlighter swipe behind text.
struct Highlight: ViewModifier {
    var color: Color
    func body(content: Content) -> some View {
        content.background(
            WobblyRect(radius: 4, wobble: 1.6, seed: 9)
                .fill(color.opacity(0.75))
                .padding(.horizontal, -6).padding(.vertical, -1)
                .rotationEffect(.degrees(-1.2))
        )
    }
}

extension View {
    func highlighted(_ color: Color) -> some View { modifier(Highlight(color: color)) }
}

// MARK: - Boxes (replaces glass)

enum ScribbleShape {
    case capsule, circle, rounded(CGFloat)
}

private struct ScribbleBox: ViewModifier {
    var shape: ScribbleShape
    var fill: Color
    var seed: Double

    func body(content: Content) -> some View {
        content.background {
            switch shape {
            case .circle:
                ZStack {
                    Circle().fill(fill)
                    ScribbleCircle(seed: seed).stroke(Theme.ink, style: .init(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                }
            case .capsule:
                ZStack {
                    WobblyRect(radius: 999, wobble: 1.6, seed: seed).fill(fill)
                    WobblyRect(radius: 999, wobble: 1.6, seed: seed)
                        .stroke(Theme.ink, style: .init(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                }
            case .rounded(let r):
                ZStack {
                    WobblyRect(radius: r, wobble: 2.2, seed: seed).fill(fill)
                    WobblyRect(radius: r, wobble: 2.2, seed: seed)
                        .stroke(Theme.ink, style: .init(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                }
            }
        }
    }
}

extension View {
    /// A hand-drawn outline around the view (our version of a card or a glass button).
    func scribbleBox(_ shape: ScribbleShape = .rounded(24), fill: Color = Theme.paper, seed: Double = 1) -> some View {
        modifier(ScribbleBox(shape: shape, fill: fill, seed: seed))
    }
}

// MARK: - Paper background with doodles

struct GlowBackground: View {
    var mood: Theme.Mood
    var intensity: Double = 1
    /// The ripped black paper strip along the bottom edge.
    var tornEdge = false

    var body: some View {
        ZStack(alignment: .bottom) {
            GraphPaper()
            if tornEdge { TornEdge().fill(Theme.cobalt).frame(height: 70).allowsHitTesting(false) }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.6), value: mood)
    }
}

/// Warm cream paper with a faint crayon grain (name kept from the old graph paper).
struct GraphPaper: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.paper))
            var g = SeededRandom(seed: 23)
            let n = Int(size.width * size.height / 90)
            for _ in 0..<n {
                let x = g.next() * size.width, y = g.next() * size.height
                let r = 0.4 + g.next() * 0.9
                let dark = g.next() < 0.55
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                         with: .color(dark ? Theme.ink.opacity(0.07) : Color.white.opacity(0.5)))
            }
        }
        .ignoresSafeArea()
    }
}

/// A ripped-paper edge: jagged top line, solid below.
struct TornEdge: Shape {
    func path(in r: CGRect) -> Path {
        var g = SeededRandom(seed: 11)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY))
        var x = r.minX
        p.addLine(to: CGPoint(x: x, y: r.minY + r.height * 0.5))
        while x < r.maxX {
            x += 6 + g.next() * 14
            let spike = g.next() < 0.25
            p.addLine(to: CGPoint(x: min(x, r.maxX), y: r.minY + r.height * (spike ? g.next() * 0.25 : 0.35 + g.next() * 0.3)))
        }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// A green "platform" pill with a darker outline and a highlight stripe (progress bars, route legs).
struct PlatformBar: View {
    var color: Color = Theme.green
    var body: some View {
        ZStack {
            WobblyRect(radius: 999, wobble: 1, seed: 6).fill(color)
            Capsule().fill(.white.opacity(0.35)).frame(height: 3).padding(.horizontal, 10).offset(y: -3)
            WobblyRect(radius: 999, wobble: 1, seed: 6)
                .stroke(Theme.greenDark, style: .init(lineWidth: 2, lineCap: .round))
        }
        .frame(height: 16)
    }
}

struct SeededRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33) % 10_000) / 10_000
    }
}

/// Little ink drawings.
enum Doodle {
    case asterisk, star, cloud, arrow, flower, burst, sun, squiggle

    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY), s = min(r.width, r.height) / 2
        switch self {
        case .asterisk:
            for i in 0..<6 {
                let a = Double(i) / 6 * .pi + 0.2
                let wob = CGFloat(i % 2 == 0 ? 1.0 : 0.86)
                p.move(to: CGPoint(x: c.x - cos(a) * s * wob, y: c.y - sin(a) * s * wob))
                p.addLine(to: CGPoint(x: c.x + cos(a) * s * wob, y: c.y + sin(a) * s * wob))
            }
        case .star, .burst:
            let spikes = self == .star ? 5 : 9
            for i in 0...(spikes * 2) {
                let a = Double(i) / Double(spikes * 2) * 2 * .pi - .pi / 2
                let rad = i % 2 == 0 ? s : s * (self == .star ? 0.45 : 0.68)
                let pt = CGPoint(x: c.x + cos(a) * rad, y: c.y + sin(a) * rad)
                i == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
        case .cloud:
            // One outline with bumps, like a kid's cloud.
            let n = 160
            for i in 0...n {
                let t = Double(i) / Double(n) * 2 * .pi
                let bump = abs(sin(t * 3.5)) * 0.22
                let rx = s * (1.0 + bump) * 0.92, ry = s * (0.62 + bump * 0.8)
                let pt = CGPoint(x: c.x + cos(t) * rx, y: c.y + sin(t) * ry * (sin(t) > 0 ? 0.75 : 1))
                i == 0 ? p.move(to: pt) : p.addLine(to: pt)
            }
            p.closeSubpath()
        case .arrow:
            p.move(to: CGPoint(x: r.minX, y: r.maxY - s * 0.3))
            p.addCurve(to: CGPoint(x: r.maxX - s * 0.2, y: r.minY + s * 0.3),
                       control1: CGPoint(x: r.minX + s * 0.8, y: r.minY), control2: CGPoint(x: r.midX, y: r.maxY))
            p.move(to: CGPoint(x: r.maxX - s * 0.65, y: r.minY + s * 0.2))
            p.addLine(to: CGPoint(x: r.maxX - s * 0.2, y: r.minY + s * 0.3))
            p.addLine(to: CGPoint(x: r.maxX - s * 0.35, y: r.minY + s * 0.75))
        case .sun:
            // A kid's sun: wobbly circle, short rays.
            let rc = s * 0.42
            p.addEllipse(in: CGRect(x: c.x - rc, y: c.y - rc * 0.94, width: rc * 2, height: rc * 1.9))
            for i in 0..<9 {
                let a = Double(i) / 9 * 2 * .pi + 0.15
                let r0 = s * 0.62, r1 = s * (i % 2 == 0 ? 0.98 : 0.86)
                p.move(to: CGPoint(x: c.x + cos(a) * r0, y: c.y + sin(a) * r0))
                p.addLine(to: CGPoint(x: c.x + cos(a + 0.05) * r1, y: c.y + sin(a + 0.05) * r1))
            }
        case .squiggle:
            p.move(to: CGPoint(x: r.minX, y: c.y))
            for i in 1...24 {
                let t = Double(i) / 24
                p.addLine(to: CGPoint(x: r.minX + r.width * t, y: c.y + sin(t * 3 * 2 * .pi) * s * 0.32))
            }
        case .flower:
            for i in 0..<6 {
                let a = Double(i) / 6 * 2 * .pi
                let pc = CGPoint(x: c.x + cos(a) * s * 0.55, y: c.y + sin(a) * s * 0.55)
                p.addEllipse(in: CGRect(x: pc.x - s * 0.36, y: pc.y - s * 0.36, width: s * 0.72, height: s * 0.72))
            }
            p.addEllipse(in: CGRect(x: c.x - s * 0.28, y: c.y - s * 0.28, width: s * 0.56, height: s * 0.56))
        }
        return p
    }

    func view(size: CGFloat, color: Color = Theme.ink, lineWidth: CGFloat = 3) -> some View {
        DoodleShape(doodle: self)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

struct DoodleShape: Shape {
    var doodle: Doodle
    func path(in rect: CGRect) -> Path { doodle.path(in: rect) }
}

// MARK: - Type

/// Poster headline in thick marker, lines tight together.
struct Headline: View {
    var text: String
    var size: CGFloat
    var color: Color = Theme.cobalt

    init(_ text: String, size: CGFloat, color: Color = Theme.cobalt) {
        self.text = text
        self.size = size
        self.color = color
    }

    var body: some View {
        VStack(alignment: .leading, spacing: -size * 0.28) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { i, line in
                Text(line)
                    .font(.marker(size))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .rotationEffect(.degrees(i % 2 == 0 ? -1.2 : 0.8), anchor: .leading)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Big hand-lettered numbers (was dot-matrix). `dot` keeps the old size scale.
struct DotMatrixText: View {
    var text: String
    var dot: CGFloat = 7
    var color: Color = Theme.ink

    var body: some View {
        Text(text)
            .font(.marker(dot * 8.4))
            .foregroundStyle(Theme.ink)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityLabel(text)
    }
}

/// Small handwritten caption.
struct Caption: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.lowercased())
            .font(.app(14))
            .foregroundStyle(Theme.dim)
    }
}

// MARK: - Dials

/// A scribbled ring that fills with highlighter as leave time gets close.
struct TickRing: View {
    var progress: Double  // 0...1
    var color: Color
    var ticks = 36

    var body: some View {
        ZStack {
            // Hand-drawn tick marks around the dial.
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                let outer = min(size.width, size.height) / 2 - 4
                for i in 0..<ticks {
                    let a = Double(i) / Double(ticks) * 2 * .pi - .pi / 2 + sin(Double(i) * 1.7) * 0.02
                    let long = i % 3 == 0
                    let inner = outer - (long ? 18 : 10) - CGFloat(sin(Double(i) * 2.3)) * 2
                    var p = Path()
                    p.move(to: CGPoint(x: c.x + cos(a) * inner, y: c.y + sin(a) * inner))
                    p.addLine(to: CGPoint(x: c.x + cos(a) * outer, y: c.y + sin(a) * outer))
                    ctx.stroke(p, with: .color(Theme.brown.opacity(long ? 0.95 : 0.5)),
                               style: StrokeStyle(lineWidth: long ? 2.6 : 1.6, lineCap: .round))
                }
            }
            // Highlighter arc for how close it is.
            Circle()
                .trim(from: 0, to: max(0.001, progress))
                .stroke(color, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(34)
                .opacity(0.85)
            ScribbleCircle(seed: 5)
                .stroke(Theme.ink, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .padding(26)
        }
        .animation(.easeInOut(duration: 0.6), value: progress)
    }
}

/// A ruler of hand-drawn ticks you drag, with a marker line in the middle.
struct TickRuler: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var accent: Color = Theme.yellow
    var spacing: CGFloat = 10

    @State private var dragStart: Double?

    var body: some View {
        GeometryReader { geo in
            Canvas { ctx, size in
                let mid = size.width / 2
                let count = Int((range.upperBound - range.lowerBound) / step)
                for i in 0...count {
                    let v = range.lowerBound + Double(i) * step
                    let x = mid + CGFloat((v - value) / step) * spacing
                    guard x > -10, x < size.width + 10 else { continue }
                    let major = i % 4 == 0
                    let wob = CGFloat(sin(Double(i) * 1.9)) * 2
                    var p = Path()
                    p.move(to: CGPoint(x: x, y: size.height * (major ? 0.18 : 0.34) + wob))
                    p.addLine(to: CGPoint(x: x + wob * 0.4, y: size.height * (major ? 0.82 : 0.66)))
                    ctx.stroke(p, with: .color(Theme.ink.opacity(major ? 0.85 : 0.45)),
                               style: StrokeStyle(lineWidth: major ? 2.2 : 1.4, lineCap: .round))
                }
                var m = Path()
                m.move(to: CGPoint(x: mid - 1, y: 0))
                m.addLine(to: CGPoint(x: mid + 1, y: size.height))
                ctx.stroke(m, with: .color(accent), style: StrokeStyle(lineWidth: 7, lineCap: .round))
                ctx.stroke(m, with: .color(Theme.ink), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if dragStart == nil { dragStart = value }
                        let raw = (dragStart ?? value) - Double(g.translation.width / spacing) * step
                        let snapped = (raw / step).rounded() * step
                        let clamped = min(max(snapped, range.lowerBound), range.upperBound)
                        if clamped != value {
                            value = clamped
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: 54)
        .accessibilityElement()
        .accessibilityValue(Text(String(format: "%.1f", value)))
        .accessibilityAdjustableAction { dir in
            value = min(max(value + (dir == .increment ? step : -step), range.lowerBound), range.upperBound)
        }
    }
}

// MARK: - Buttons and cards

/// The main button: a brick-red crayon oval with cream handwriting (secondary: cream oval, navy outline).
struct PillButton: View {
    var title: String
    var systemImage: String = "plus"
    var prominent = true
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title)
                    .font(.marker(20))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .heavy))
            }
            .foregroundStyle(prominent ? Theme.paper : Theme.ink)
            .padding(.horizontal, 22)
            .frame(minHeight: 50)
            .background {
                ZStack {
                    WobblyRect(radius: 999, wobble: 1.8, seed: Double(title.count))
                        .fill(prominent ? Theme.brick : Theme.paper)
                    WobblyRect(radius: 999, wobble: 1.8, seed: Double(title.count) + 2)
                        .stroke(prominent ? Theme.maroon.opacity(0.55) : Theme.ink,
                                style: .init(lineWidth: prominent ? 1.6 : 2.2, lineCap: .round, lineJoin: .round))
                }
                .rotationEffect(.degrees(prominent ? -1.5 : 0.8))
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Round icon button in a hand-drawn circle.
struct GlassIconButton: View {
    var systemImage: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Theme.ink)
                .frame(width: 46, height: 46)
        }
        .buttonStyle(.plain)
        .scribbleBox(.circle, seed: Double(systemImage.count))
    }
}

/// A card: wobbly ink outline with a highlighter wash of color.
struct GlowCard<Content: View>: View {
    var colors: [Color]
    var height: CGFloat? = nil
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            .background {
                ZStack {
                    WobblyRect(radius: 26, wobble: 2.2, seed: Double(colors.count) + 1)
                        .fill(Theme.paper.opacity(0.92))
                    WobblyRect(radius: 26, wobble: 2.2, seed: Double(colors.count) + 1)
                        .fill((colors.first ?? Theme.paper).opacity(0.38))
                    WobblyRect(radius: 26, wobble: 2.2, seed: Double(colors.count) + 1)
                        .stroke(Theme.ink, style: .init(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
                }
            }
    }
}

/// A Blob is now just a soft highlighter dot (kept for older call sites).
struct Blob: View {
    var color: Color
    var size: CGFloat = 220
    var body: some View { Circle().fill(color.opacity(0.4)).frame(width: size, height: size) }
}

/// Your trip as a wobbly line of circled stops: Home • L • 4 • Work.
struct RouteLine: View {
    struct Stop: Identifiable {
        let id = UUID()
        var title: String
        var time: String?
        var line: String?
    }

    var stops: [Stop]
    var accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stops.enumerated()), id: \.element.id) { i, stop in
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        if i < stops.count - 1 {
                            ScribbleLine(seed: Double(i) + 1, wobble: 1.5, vertical: true)
                                .stroke(Theme.brown.opacity(0.7), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 5]))
                                .frame(width: 8, height: 36)
                                .offset(y: 18)
                        }
                        if let line = stop.line {
                            LineBullet(line: line, size: 28)
                        } else {
                            Circle().fill(i == 0 || i == stops.count - 1 ? accent : Theme.paper)
                                .frame(width: 13, height: 13)
                                .overlay(ScribbleCircle(seed: Double(i) + 3).stroke(Theme.ink, lineWidth: 2))
                        }
                    }
                    .frame(width: 28, height: 38)
                    Text(stop.title)
                        .font(.app(17))
                        .foregroundStyle(Theme.ink.opacity(stop.line == nil ? 0.75 : 1))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let t = stop.time {
                        Text(t).font(.app(16)).foregroundStyle(Theme.dim)
                    }
                }
            }
        }
    }
}
