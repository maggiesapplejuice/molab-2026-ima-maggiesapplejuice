import SwiftUI

/// A subway line bullet ("L", "5"), hand-drawn: official line color, marker letter, wobbly outline.
struct LineBullet: View {
    let line: String
    var size: CGFloat = 26

    var body: some View {
        Text(line)
            .font(.marker(size * 0.56))
            .foregroundStyle(LineBullet.textColor(line))
            .frame(width: size, height: size)
            .background(Circle().fill(LineBullet.color(line)))
            .overlay(BulletRing(seed: Double(line.unicodeScalars.first?.value ?? 1))
                .stroke(Color(red: 0.122, green: 0.169, blue: 0.478), style: StrokeStyle(lineWidth: max(1.2, size / 16), lineCap: .round)))
            .textCase(nil)  // "L", not "l"
            .accessibilityLabel("\(line) train")
    }

    static func color(_ line: String) -> Color {
        switch line.uppercased() {
        case "1", "2", "3": return Color(red: 0.933, green: 0.208, blue: 0.180)
        case "4", "5", "6": return Color(red: 0.0, green: 0.576, blue: 0.235)
        case "7": return Color(red: 0.725, green: 0.200, blue: 0.678)
        case "A", "C", "E": return Color(red: 0.0, green: 0.224, blue: 0.651)
        case "B", "D", "F", "M": return Color(red: 1.0, green: 0.388, blue: 0.098)
        case "G": return Color(red: 0.424, green: 0.745, blue: 0.271)
        case "J", "Z": return Color(red: 0.600, green: 0.400, blue: 0.200)
        case "L": return Color(red: 0.655, green: 0.663, blue: 0.675)
        case "N", "Q", "R", "W": return Color(red: 0.988, green: 0.800, blue: 0.039)
        default: return Color(red: 0.502, green: 0.506, blue: 0.514)
        }
    }

    static func textColor(_ line: String) -> Color {
        ["N", "Q", "R", "W"].contains(line.uppercased()) ? .black : .white
    }
}

/// A slightly-off hand-drawn ring (shared by the app and the widget).
private struct BulletRing: Shape {
    var seed: Double
    func path(in r: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: r.midX, y: r.midY)
        for i in 0...60 {
            let t = Double(i) / 60
            let a = -1.4 + t * 2.15 * .pi
            let k = 1 + 0.04 * sin(t * 9 + seed) - t * 0.03
            let pt = CGPoint(x: c.x + cos(a) * r.width / 2 * k, y: c.y + sin(a) * r.height / 2 * k)
            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
        }
        return p
    }
}
