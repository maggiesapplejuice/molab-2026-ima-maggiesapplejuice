import SwiftUI

/// The welcome screen's blueberry (the app icon), drawing itself in crayon: body outline, crown,
/// scribbled-in blue, eyes, shine, stick legs, then the stem swings over to the baby blueberry.
/// Afterwards it bobs and blinks. Reduce Motion shows the finished drawing.
/// Geometry is the icon's own SVG (viewBox 200 x 210).
struct BlueberrySketch: View {
    /// false: already drawn (small placements around the app); it still blinks.
    var animated = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var outline: CGFloat = 0
    @State private var crown: CGFloat = 0
    @State private var scribble: CGFloat = 0
    @State private var solid: Double = 0
    @State private var eyes: CGFloat = 0
    @State private var shine: CGFloat = 0
    @State private var legs: CGFloat = 0
    @State private var stem: CGFloat = 0
    @State private var baby: CGFloat = 0
    @State private var bob = false
    @State private var blink = false
    // Tap tricks
    @State private var tricks = 0
    @State private var jump: CGFloat = 0
    @State private var squashX: CGFloat = 1
    @State private var squashY: CGFloat = 1
    @State private var wiggle: Double = 0
    @State private var spin: Double = 0
    @State private var eyePop: CGFloat = 1
    @State private var babyPop: CGFloat = 1
    @State private var hearts: [Int] = []

    private static let line = Color(red: 0.118, green: 0.106, blue: 0.094)      // #1E1B18
    private static let berry = Color(red: 0.353, green: 0.471, blue: 0.788)     // #5A78C9
    private static let babyBlue = Color(red: 0.424, green: 0.533, blue: 0.831)  // #6C88D4
    private static let crownBlue = Color(red: 0.180, green: 0.247, blue: 0.478) // #2E3F7A
    private static let glow = Color(red: 0.616, green: 0.702, blue: 0.902)      // #9DB3E6
    private static let leaf = Color(red: 0.541, green: 0.604, blue: 0.243)      // #8A9A3E

    var body: some View {
        GeometryReader { geo in
            let k = min(geo.size.width / 200, geo.size.height / 210)  // stroke scale
            ZStack {
                // Stem first in the stack so the berries sit on top of it.
                Group {
                    Berry(.stem).trim(from: 0, to: stem).stroke(Self.line, style: st(10 * k))
                    Berry(.stem).trim(from: 0, to: stem).stroke(Self.leaf, style: st(4 * k))
                    Berry(.curl).trim(from: 0, to: stem > 0.95 ? 1 : 0).stroke(Self.line, style: st(3 * k))
                }
                Berry(.legs).trim(from: 0, to: legs).stroke(Self.line, style: st(5 * k))

                // Baby blueberry on the stem.
                Group {
                    Berry(.babyBody).fill(Self.babyBlue)
                    Berry(.babyBody).stroke(Self.line, style: st(6 * k))
                    Berry(.babyCrown).fill(Self.crownBlue)
                    Berry(.babyCrown).stroke(Self.line, style: st(3.5 * k))
                    Berry(.babyShine).stroke(Color.white, style: st(3 * k))
                }
                .scaleEffect(baby * babyPop, anchor: UnitPoint(x: 164 / 200, y: 100 / 210))

                // Big blueberry: crayon scribble, then the solid color settles in.
                Berry(.scribble).trim(from: 0, to: scribble).stroke(Self.berry, style: st(7 * k))
                Berry(.body).fill(Self.berry).opacity(solid)
                Berry(.glow).trim(from: 0, to: shine).stroke(Self.glow, style: st(4 * k))
                Berry(.body).trim(from: 0, to: outline).stroke(Self.line, style: st(7 * k))
                Berry(.sketch).trim(from: 0, to: outline).stroke(Self.line, style: st(2.5 * k))
                Berry(.crown).fill(Self.crownBlue).opacity(Double(crown))
                Berry(.crown).trim(from: 0, to: crown).stroke(Self.line, style: st(5 * k))
                Berry(.shine).trim(from: 0, to: shine).stroke(Color.white, style: st(5 * k))

                // Eyes: black ring, white, big pupil. Blinking squashes them.
                Group {
                    Berry(.eyeRings).fill(Self.line)
                    Berry(.eyeWhites).fill(Color.white)
                    Berry(.pupils).fill(Self.line)
                }
                .scaleEffect(eyes * eyePop)
                .scaleEffect(x: 1, y: blink ? 0.1 : 1, anchor: UnitPoint(x: 0.5, y: 90 / 210))
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .overlay(alignment: .top) {
                ZStack { ForEach(hearts, id: \.self) { FloatingHeart(seed: $0, size: max(10, geo.size.width * 0.12)) } }
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(200.0 / 210.0, contentMode: .fit)
        .rotationEffect(.degrees(wiggle), anchor: .bottom)
        .rotation3DEffect(.degrees(spin), axis: (x: 0, y: 1, z: 0))
        .scaleEffect(x: squashX, y: squashY, anchor: .bottom)
        .offset(y: jump)
        .offset(y: bob ? -3 : 3)
        .contentShape(Rectangle())
        .onTapGesture { trick() }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("tap for a trick")
        .accessibilityElement()
        .accessibilityLabel("chud, a little blueberry with big eyes, holding hands with a baby blueberry")
        .onAppear(perform: play)
        .task {
            guard !reduceMotion else { return }
            try? await Task.sleep(for: .seconds(animated ? 5 : Double.random(in: 1...4)))
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.09)) { blink = true }
                try? await Task.sleep(for: .seconds(0.14))
                withAnimation(.easeInOut(duration: 0.12)) { blink = false }
                try? await Task.sleep(for: .seconds(Double.random(in: 3.2...5.5)))
            }
        }
    }

    /// Tap: a different trick each time, plus a few hearts.
    private func trick() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let n = tricks % 4
        tricks += 1
        hearts.append(tricks)
        let id = tricks
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            hearts.removeAll { $0 == id }
        }
        if reduceMotion { return }
        Task { @MainActor in
            switch n {
            case 0:  // jump: crouch, spring up, land
                withAnimation(.easeOut(duration: 0.12)) { squashX = 1.12; squashY = 0.86 }
                try? await Task.sleep(for: .seconds(0.12))
                withAnimation(.spring(response: 0.28, dampingFraction: 0.5)) { jump = -30; squashX = 0.92; squashY = 1.1 }
                try? await Task.sleep(for: .seconds(0.28))
                withAnimation(.spring(response: 0.35, dampingFraction: 0.45)) { jump = 0; squashX = 1; squashY = 1 }
            case 1:  // wiggle
                for a in [12.0, -12, 9, -9, 5, 0] {
                    withAnimation(.easeInOut(duration: 0.08)) { wiggle = a }
                    try? await Task.sleep(for: .seconds(0.08))
                }
            case 2:  // spin
                withAnimation(.spring(response: 0.7, dampingFraction: 0.65)) { spin += 360 }
            default: // surprised: big eyes, the baby hops
                withAnimation(.spring(response: 0.25, dampingFraction: 0.4)) { eyePop = 1.3; babyPop = 1.35 }
                try? await Task.sleep(for: .seconds(0.35))
                withAnimation(.spring(response: 0.4, dampingFraction: 0.5)) { eyePop = 1; babyPop = 1 }
            }
        }
    }

    private func st(_ w: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: w, lineCap: .round, lineJoin: .round) }

    private func play() {
        if reduceMotion || !animated {
            outline = 1; crown = 1; scribble = 1; solid = 1; eyes = 1; shine = 1; legs = 1; stem = 1; baby = 1
            return
        }
        func step(_ delay: Double, _ dur: Double, _ change: @escaping () -> Void) {
            withAnimation(.easeInOut(duration: dur).delay(delay)) { change() }
        }
        step(0.2, 0.9) { outline = 1 }
        step(0.9, 0.4) { crown = 1 }
        step(1.2, 1.1) { scribble = 1 }
        step(2.1, 0.5) { solid = 1 }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.55).delay(2.5)) { eyes = 1 }
        step(2.8, 0.35) { shine = 1 }
        step(3.0, 0.45) { legs = 1 }
        step(3.4, 0.6) { stem = 1 }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.5).delay(3.9)) { baby = 1 }
        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true).delay(4.6)) { bob = true }
    }
}

/// Parts of the icon, from its SVG (viewBox 200 x 210), scaled into the view.
private struct Berry: Shape {
    enum Part { case body, sketch, scribble, glow, crown, shine, eyeRings, eyeWhites, pupils, legs, stem, curl,
                     babyBody, babyCrown, babyShine }
    let part: Part
    init(_ part: Part) { self.part = part }

    func path(in rect: CGRect) -> Path {
        let k = min(rect.width / 200, rect.height / 210)
        let ox = rect.midX - 100 * k, oy = rect.midY - 105 * k
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * k, y: oy + y * k) }
        func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, rotate deg: Double = 0, start: Double = -100) -> Path {
            // Drawn as a polyline starting near the top, so trim() draws it like a hand going around.
            var e = Path()
            let r = deg * .pi / 180
            for i in 0...120 {
                let t = (start * .pi / 180) + Double(i) / 120 * 2 * .pi
                let x = rx * cos(t), y = ry * sin(t)
                let q = p(cx + x * cos(r) - y * sin(r), cy + x * sin(r) + y * cos(r))
                i == 0 ? e.move(to: q) : e.addLine(to: q)
            }
            return e
        }
        var path = Path()
        switch part {
        case .body: return ellipse(91, 90, 61, 55)
        case .sketch: return ellipse(92, 89, 63, 54, rotate: -3, start: -80)
        case .scribble:
            // Back-and-forth crayon zigzag filling the body.
            var y: CGFloat = 40, ltr = true, first = true
            while y < 142 {
                let dy = (y - 90) / 53
                let half = 57 * sqrt(max(0, 1 - dy * dy))
                let a = p(ltr ? 91 - half : 91 + half, y - 3), b = p(ltr ? 91 + half : 91 - half, y + 3)
                if first { path.move(to: a); first = false } else { path.addLine(to: a) }
                path.addLine(to: b); ltr.toggle(); y += 7
            }
        case .glow:
            path.move(to: p(130, 112)); path.addQuadCurve(to: p(139, 88), control: p(138, 102))
            path.move(to: p(120, 128)); path.addQuadCurve(to: p(132, 118), control: p(128, 124))
        case .crown:
            let pts: [(CGFloat, CGFloat)] = [(78, 44), (80, 29), (86, 37), (91, 25), (96, 37), (102, 29), (104, 44)]
            path.move(to: p(pts[0].0, pts[0].1)); pts.dropFirst().forEach { path.addLine(to: p($0.0, $0.1)) }
            path.closeSubpath()
        case .shine:
            path.move(to: p(50, 74)); path.addQuadCurve(to: p(68, 53), control: p(54, 60))
        case .eyeRings, .eyeWhites, .pupils:
            for (cx, px) in [(CGFloat(72), CGFloat(70.5)), (110, 108.5)] {
                let (x, y, rx, ry): (CGFloat, CGFloat, CGFloat, CGFloat) =
                    part == .eyeRings ? (cx, 90, 19, 23) : part == .eyeWhites ? (cx, 90, 14.5, 18.5) : (px, 91.5, 12.5, 16.5)
                let o = p(x - rx, y - ry)
                path.addEllipse(in: CGRect(x: o.x, y: o.y, width: rx * 2 * k, height: ry * 2 * k))
            }
        case .legs:
            path.move(to: p(76, 136)); path.addLine(to: p(74, 192)); path.addLine(to: p(54, 195))
            path.move(to: p(104, 136)); path.addLine(to: p(106, 190)); path.addLine(to: p(128, 192))
        case .stem:
            path.move(to: p(91, 26))
            path.addCurve(to: p(144, 12), control1: p(91, 8), control2: p(122, 0))
            path.addCurve(to: p(164, 92), control1: p(160, 21), control2: p(166, 46))
        case .curl:
            path.move(to: p(139, 10))
            path.addCurve(to: p(154, 9), control1: p(143, 2), control2: p(153, 2))
            path.addCurve(to: p(145, 12), control1: p(155, 15), control2: p(147, 17))
        case .babyBody: return ellipse(164, 114, 19, 19)
        case .babyCrown:
            let pts: [(CGFloat, CGFloat)] = [(157, 100), (158, 91), (161, 96), (164, 88), (167, 96), (170, 91), (171, 100)]
            path.move(to: p(pts[0].0, pts[0].1)); pts.dropFirst().forEach { path.addLine(to: p($0.0, $0.1)) }
            path.closeSubpath()
        case .babyShine:
            path.move(to: p(153, 112)); path.addQuadCurve(to: p(160, 104), control: p(155, 106))
        }
        return path
    }
}

/// A little red heart that floats up and fades.
private struct FloatingHeart: View {
    var seed: Int
    var size: CGFloat
    @State private var up = false
    var body: some View {
        let dx = CGFloat((seed * 37) % 60) - 30
        Image(systemName: "heart.fill")
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(Theme.red)
            .offset(x: dx + (up ? dx * 0.4 : 0), y: up ? -size * 4 : 0)
            .opacity(up ? 0 : 1)
            .scaleEffect(up ? 1.2 : 0.6)
            .onAppear { withAnimation(.easeOut(duration: 1.2)) { up = true } }
    }
}

/// Paper-colored specks over the drawing: invisible on the paper, chalky gaps on the crayon.
private struct ChalkGrain: View {
    var body: some View {
        Canvas { ctx, size in
            var g = SeededRandom(seed: 41)
            for _ in 0..<Int(size.width * size.height / 40) {
                let x = g.next() * size.width, y = g.next() * size.height, r = 0.6 + g.next() * 1.2
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)), with: .color(Theme.paper.opacity(0.35)))
            }
        }
    }
}
