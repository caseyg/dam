import PlatformKit
import SwiftUI

/// An Agent's face: the character the platform draws for it everywhere,
/// with open eyes while the Agent is up and closed ones while it sleeps.
/// The shapes are the api-server's (`modules/agents/avatar/svg.ts`).
struct AgentIcon: View, Equatable {
    let character: AvatarCharacter
    var awake = true
    var size: CGFloat = 32

    var body: some View {
        let art = Art.of(character)
        Canvas(opaque: false, rendersAsynchronously: false) { context, canvas in
            let scale = canvas.width / art.size
            context.scaleBy(x: scale, y: scale)
            for eye in art.eyes {
                if awake {
                    context.fill(
                        Path(ellipseIn: CGRect(
                            x: eye.x - eye.r, y: eye.y - eye.r, width: eye.r * 2, height: eye.r * 2)),
                        with: .color(art.eyeColor))
                } else {
                    var lid = Path()
                    lid.addArc(
                        center: CGPoint(x: eye.x, y: eye.y), radius: eye.r,
                        startAngle: .degrees(180), endAngle: .zero, clockwise: true)
                    context.stroke(lid, with: .color(art.eyeColor), lineWidth: art.stroke)
                }
            }
            for piece in art.pieces {
                context.fill(piece.path, with: piece.color.map { .color($0) } ?? .foreground)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// One character's drawing, built once.
private struct Art {
    struct Eye { let x, y, r: CGFloat }
    /// A filled shape; a nil colour is the ink, drawn in the text colour.
    struct Piece {
        let path: Path
        let color: Color?
    }

    let size: CGFloat
    let stroke: CGFloat
    let eyes: [Eye]
    let eyeColor = Art.pink
    let pieces: [Piece]

    @MainActor private static var built: [AvatarCharacter: Art] = [:]

    @MainActor static func of(_ character: AvatarCharacter) -> Art {
        if let known = built[character] { return known }
        let art = make(character)
        built[character] = art
        return art
    }

    private static let pink = Color(red: 0xE8 / 255, green: 0x9D / 255, blue: 0xA8 / 255)
    private static let blue = Color(red: 0x5B / 255, green: 0x76 / 255, blue: 0xD2 / 255)
    private static let orange = Color(red: 0xDE / 255, green: 0x99 / 255, blue: 0x50 / 255)
    private static let rust = Color(red: 0xCA / 255, green: 0x60 / 255, blue: 0x40 / 255)
    private static let green = Color(red: 0x3F / 255, green: 0x6C / 255, blue: 0x45 / 255)

    private static func pair(_ y: CGFloat, r: CGFloat = 249.42) -> [Eye] {
        [Eye(x: 2094.25, y: y, r: r), Eye(x: 1391.43, y: y, r: r)]
    }

    private static func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> Path {
        Path(CGRect(x: x, y: y, width: w, height: h))
    }

    private static func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }

    /// The half of a disc on one side of the vertical line through `x`.
    private static func halfDisc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, left: Bool) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: x, y: y - r))
        path.addArc(
            center: CGPoint(x: x, y: y), radius: r, startAngle: .degrees(-90), endAngle: .degrees(90),
            clockwise: left)
        path.closeSubpath()
        return path
    }

    private static func make(_ character: AvatarCharacter) -> Art {
        switch character {
        case .stack:
            return Art(
                size: 3486, stroke: 160, eyes: pair(696.5),
                pieces: [
                    Piece(path: rect(935, 1125, 1616, 489.42), color: blue),
                    Piece(path: rect(935, 1837.52, 1616, 489.41), color: blue),
                    Piece(path: rect(935, 2550.04, 1616, 489.41), color: blue),
                ])
        case .shield:
            return Art(
                size: 3486, stroke: 160, eyes: pair(1425.5),
                pieces: [
                    Piece(path: rect(1189, 1898, 1126, 489), color: blue),
                    Piece(
                        path: Path(svg: "M966 2551C661.827 2408.46 450 2099.72 450 1742.07C450 1384.17 661.492 1077.41 966 935L966 2551Z"),
                        color: orange),
                    Piece(
                        path: Path(svg: "M2538 2551C2842.17 2408.46 3054 2099.72 3054 1742.07C3054 1384.17 2842.51 1077.41 2538 935V2551Z"),
                        color: orange),
                ])
        case .roller:
            return Art(
                size: 3486, stroke: 160, eyes: pair(716.5),
                pieces: [
                    Piece(path: rect(933, 1189, 1616, 489), color: blue),
                    Piece(
                        path: Path(svg: "M933 1901C1075.54 2205.17 1384.28 2417 1741.93 2417C2099.83 2417 2406.59 2205.51 2549 1901H933Z"),
                        color: orange),
                    Piece(path: disc(1046.43, 2789.5, 249.42), color: nil),
                    Piece(path: disc(2439.42, 2789.5, 249.42), color: nil),
                ])
        case .tower:
            return Art(
                size: 3486, stroke: 160, eyes: pair(1743.5),
                pieces: [
                    Piece(path: rect(2550, 936, 489, 1616), color: blue),
                    Piece(path: rect(446, 935, 489.417, 1616), color: blue),
                ])
        case .wave:
            return Art(
                size: 3486, stroke: 160, eyes: pair(1541.5),
                pieces: [
                    Piece(
                        path: Path(svg: "M1743 552C1279.54 552 875.172 799.73 655 1178.76V1389.86C917.95 1088.18 1307.39 895.43 1743 895.43C2178.61 895.43 2568.05 1088.18 2831 1389.86V1178.76C2610.83 799.73 2206.46 552 1743 552Z"),
                        color: rust),
                    Piece(
                        path: Path(svg: "M1743 2934C1279.54 2934 875.172 2686.27 655 2307.24V2096.14C917.95 2397.82 1307.39 2590.57 1743 2590.57C2178.61 2590.57 2568.05 2397.82 2831 2096.14V2307.24C2610.83 2686.27 2206.46 2934 1743 2934Z"),
                        color: rust),
                ])
        case .compass:
            return Art(
                size: 125, stroke: 5.74,
                eyes: [Eye(x: 75.74, y: 62.52, r: 8.94), Eye(x: 49.25, y: 62.52, r: 8.94)],
                pieces: [
                    "M88.32 85.79L108.71 67.84L108.72 95.73C108.63 100.73 106.21 106.37 99.75 108.40C93.04 110.52 85.81 106.77 83.69 100.05C81.90 94.36 84.20 89.45 88.32 85.79Z",
                    "M88.32 39.20L108.71 57.14L108.72 29.25C108.63 24.26 106.21 18.62 99.75 16.58C93.04 14.47 85.81 18.22 83.69 24.93C81.90 30.62 84.20 35.53 88.32 39.20Z",
                    "M36.43 39.20L16.04 57.14L16.03 29.25C16.12 24.26 18.54 18.62 24.99 16.58C31.71 14.47 38.94 18.22 41.06 24.93C42.85 30.62 40.55 35.53 36.43 39.20Z",
                    "M36.43 85.79L16.04 67.84L16.03 95.73C16.12 100.73 18.54 106.37 24.99 108.40C31.71 110.52 38.94 106.77 41.06 100.05C42.85 94.36 40.55 89.45 36.43 85.79Z",
                ].map { Piece(path: Path(svg: $0), color: green) })
        case .spark:
            return Art(
                size: 3486, stroke: 160, eyes: [Eye(x: 2094, y: 680, r: 249), Eye(x: 1391, y: 680, r: 249)],
                pieces: [
                    Piece(path: disc(1743, 1858, 611), color: rust),
                    Piece(path: halfDisc(750, 1858, 620, left: true), color: green),
                    Piece(path: halfDisc(2736, 1858, 620, left: false), color: green),
                ])
        case .lens:
            return Art(
                size: 3486, stroke: 160,
                eyes: [
                    Eye(x: 1100, y: 900, r: 340), Eye(x: 1900, y: 700, r: 280), Eye(x: 2500, y: 1150, r: 310),
                    Eye(x: 700, y: 1700, r: 300), Eye(x: 1650, y: 1650, r: 380), Eye(x: 2350, y: 2100, r: 260),
                    Eye(x: 1200, y: 2500, r: 320),
                ],
                pieces: [])
        }
    }
}

extension Path {
    /// A path from SVG path data that uses only absolute M, L, H, V, C and Z,
    /// which is all the avatar shapes use.
    fileprivate init(svg data: String) {
        self.init()
        var numbers: [CGFloat] = []
        var command: Character = "M"
        var point = CGPoint.zero
        var token = ""

        func flush(_ path: inout Path) {
            if !token.isEmpty, let value = Double(token) { numbers.append(CGFloat(value)) }
            token = ""
            switch command {
            case "M" where numbers.count == 2:
                point = CGPoint(x: numbers[0], y: numbers[1])
                path.move(to: point)
                numbers = []
            case "L" where numbers.count == 2:
                point = CGPoint(x: numbers[0], y: numbers[1])
                path.addLine(to: point)
                numbers = []
            case "H" where numbers.count == 1:
                point.x = numbers[0]
                path.addLine(to: point)
                numbers = []
            case "V" where numbers.count == 1:
                point.y = numbers[0]
                path.addLine(to: point)
                numbers = []
            case "C" where numbers.count == 6:
                point = CGPoint(x: numbers[4], y: numbers[5])
                path.addCurve(
                    to: point, control1: CGPoint(x: numbers[0], y: numbers[1]),
                    control2: CGPoint(x: numbers[2], y: numbers[3]))
                numbers = []
            default: break
            }
        }

        for character in data {
            if character.isLetter {
                flush(&self)
                if character == "Z" { closeSubpath() } else { command = character }
            } else if character == " " || character == "," {
                flush(&self)
            } else {
                token.append(character)
            }
        }
        flush(&self)
    }
}
