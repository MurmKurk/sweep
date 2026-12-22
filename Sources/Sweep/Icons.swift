import SwiftUI

/// The few icons of the app, drawn with one pen so they belong to each other.
enum Icon: Equatable {
    /// 0 is closed, 1 wide open.
    case trash(lid: Double)
    case check, undo, sort, back, soundOn, soundOff, play, pause, picture

    /// The square each one is drawn in.
    private var box: Double {
        switch self {
        case .trash, .check, .sort, .back, .picture: 24
        case .undo, .soundOn, .soundOff: 18
        case .play, .pause: 16
        }
    }

    @ViewBuilder func view(_ side: CGFloat = 18, pen: CGFloat = 1.7) -> some View {
        let shape = path.applying(CGAffineTransform(scaleX: side / box, y: side / box))
        Group {
            if self == .play || self == .pause {
                shape.fill()
            } else {
                shape.stroke(style: StrokeStyle(lineWidth: pen, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private var path: Path {
        Path { p in
            func line(_ points: (Double, Double)...) { p.addLines(points.map { CGPoint(x: $0.0, y: $0.1) }) }
            switch self {
            case .trash(let lid):
                p.move(to: CGPoint(x: 5.6, y: 9))
                p.addLine(to: CGPoint(x: 6.5, y: 19.4))
                p.addQuadCurve(to: CGPoint(x: 8.9, y: 21.6), control: CGPoint(x: 6.7, y: 21.6))
                p.addLine(to: CGPoint(x: 15.1, y: 21.6))
                p.addQuadCurve(to: CGPoint(x: 17.5, y: 19.4), control: CGPoint(x: 17.3, y: 21.6))
                p.addLine(to: CGPoint(x: 18.4, y: 9))
                var top = Path()
                top.addLines([CGPoint(x: 3.8, y: 6), CGPoint(x: 20.2, y: 6)])
                top.addLines([CGPoint(x: 9.2, y: 6), CGPoint(x: 9.8, y: 3.2), CGPoint(x: 14.2, y: 3.2), CGPoint(x: 14.8, y: 6)])
                // It opens towards the card.
                let hinge = CGAffineTransform(translationX: 3.8, y: 6 - 1.2 * lid).rotated(by: -0.5 * lid).translatedBy(x: -3.8, y: -6)
                p.addPath(top, transform: hinge)
            case .check:
                line((4.4, 12.8), (9.7, 18), (19.6, 6.6))
            case .undo:
                line((6.2, 3.2), (2.8, 6.6), (6.2, 10))
                line((3, 6.6), (10.4, 6.6))
                p.arc(to: 10.4, 15, radius: 4.2)
                p.addLine(to: CGPoint(x: 6.6, y: 15))
            case .sort:
                line((3.6, 7), (20.4, 7))
                line((7, 12.4), (17, 12.4))
                line((10.4, 17.8), (13.6, 17.8))
            case .back:
                line((14.6, 5), (7.6, 12), (14.6, 19))
            case .soundOn, .soundOff:
                line((2.4, 7), (2.4, 11), (4.8, 11), (8.6, 14), (8.6, 4), (4.8, 7))
                p.closeSubpath()
                if self == .soundOn {
                    p.move(to: CGPoint(x: 11.4, y: 6.6)); p.arc(to: 11.4, 11.4, radius: 3.4)
                    p.move(to: CGPoint(x: 13.6, y: 4.6)); p.arc(to: 13.6, 13.4, radius: 6.2)
                } else {
                    line((12, 7), (16, 11))
                    line((16, 7), (12, 11))
                }
            case .play:
                line((4, 1.8), (4, 14.2), (14.2, 8))
                p.closeSubpath()
            case .pause:
                p.addRect(CGRect(x: 3, y: 2, width: 3.5, height: 12))
                p.addRect(CGRect(x: 9.5, y: 2, width: 3.5, height: 12))
            case .picture:
                p.addEllipse(in: CGRect(x: 14.6, y: 4.4, width: 4.6, height: 4.6))
                line((1.6, 19.4), (8.6, 9.4), (13.4, 16), (16, 13), (22.4, 19.4))
                p.closeSubpath()
            }
        }
    }
}

private extension Path {
    /// The short way round to a point, clockwise.
    mutating func arc(to x: Double, _ y: Double, radius: Double) {
        guard let from = currentPoint else { return }
        let dx = x - from.x, dy = y - from.y, chord = (dx * dx + dy * dy).squareRoot()
        let away = max(0, radius * radius - chord * chord / 4).squareRoot()
        let center = CGPoint(x: (from.x + x) / 2 - dy / chord * away, y: (from.y + y) / 2 + dx / chord * away)
        addArc(center: center, radius: radius, startAngle: .radians(atan2(from.y - center.y, from.x - center.x)),
               endAngle: .radians(atan2(y - center.y, x - center.x)), clockwise: false)
    }
}
