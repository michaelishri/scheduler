import AppKit
import SwiftUI

/// The design's own small drawings, so the icons match it line for line.
struct Glyph: View {
    enum Kind {
        case plus, play, stop, warning, expand, chevronLeft, chevronRight, chevronDown, sliders, copy, check, clock, folder, grip

        /// The size the drawing was made for.
        var size: CGSize {
            switch self {
            case .plus, .sliders: CGSize(width: 14, height: 14)
            case .play: CGSize(width: 10, height: 12)
            case .stop: CGSize(width: 10, height: 10)
            case .warning: CGSize(width: 18, height: 18)
            case .expand, .copy: CGSize(width: 12, height: 12)
            case .chevronLeft, .chevronRight: CGSize(width: 8, height: 12)
            case .chevronDown: CGSize(width: 10, height: 6)
            case .check: CGSize(width: 10, height: 8)
            case .clock, .folder: CGSize(width: 16, height: 16)
            case .grip: CGSize(width: 8, height: 14)
            }
        }

        /// The width of its lines, or nil for a solid shape.
        var lineWidth: CGFloat? {
            switch self {
            case .play, .stop, .grip: nil
            case .folder: 1.4
            case .plus, .warning, .chevronLeft, .chevronRight: 1.6
            case .check: 1.8
            case .expand, .chevronDown, .sliders, .copy, .clock: 1.5
            }
        }
    }

    let kind: Kind
    var scale: CGFloat = 1

    init(_ kind: Kind, scale: CGFloat = 1) {
        self.kind = kind
        self.scale = scale
    }

    var body: some View {
        Group {
            if let width = kind.lineWidth {
                Drawing(kind: kind).stroke(style: StrokeStyle(lineWidth: width * scale, lineCap: .round, lineJoin: .round))
            } else {
                Drawing(kind: kind).fill()
            }
        }
        .frame(width: kind.size.width * scale, height: kind.size.height * scale)
        .accessibilityHidden(true)
    }

    struct Drawing: Shape {
        let kind: Kind

        func path(in rect: CGRect) -> Path {
            var path = Path()
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            func line(_ points: (CGFloat, CGFloat)...) {
                guard let first = points.first else { return }
                path.move(to: point(first.0, first.1))
                for next in points.dropFirst() { path.addLine(to: point(next.0, next.1)) }
            }
            switch kind {
            case .plus:
                line((7, 2), (7, 12))
                line((2, 7), (12, 7))
            case .play:
                // A triangle with softened corners.
                let top = point(1, 0.11), tip = point(10.2, 6), bottom = point(1, 11.89)
                path.move(to: point(1, 6))
                path.addArc(tangent1End: top, tangent2End: tip, radius: 0.6)
                path.addArc(tangent1End: tip, tangent2End: bottom, radius: 0.6)
                path.addArc(tangent1End: bottom, tangent2End: top, radius: 0.6)
                path.closeSubpath()
            case .stop:
                path.addRoundedRect(in: CGRect(x: 0.5, y: 0.5, width: 9, height: 9), cornerSize: CGSize(width: 1.6, height: 1.6))
            case .warning:
                line((9, 2.5), (1.8, 15), (16.2, 15))
                path.closeSubpath()
                line((9, 7.5), (9, 11))
                line((9, 13.1), (9, 13.2))
            case .expand:
                line((7.5, 1.5), (10.5, 1.5), (10.5, 4.5))
                line((10.5, 1.5), (7, 5))
                line((4.5, 10.5), (1.5, 10.5), (1.5, 7.5))
                line((1.5, 10.5), (5, 7))
            case .chevronLeft:
                line((6.5, 1.5), (2, 6), (6.5, 10.5))
            case .chevronRight:
                line((1.5, 1.5), (6, 6), (1.5, 10.5))
            case .chevronDown:
                line((1.5, 1.25), (5, 4.75), (8.5, 1.25))
            case .sliders:
                line((1.5, 3.5), (6.5, 3.5))
                line((10, 3.5), (12.5, 3.5))
                line((1.5, 10.5), (4, 10.5))
                line((7.5, 10.5), (12.5, 10.5))
                path.addEllipse(in: CGRect(x: 8.2 - 1.7, y: 3.5 - 1.7, width: 3.4, height: 3.4))
                path.addEllipse(in: CGRect(x: 5.8 - 1.7, y: 10.5 - 1.7, width: 3.4, height: 3.4))
            case .copy:
                // The sheet in front, and the corner of the one behind it.
                path.addRoundedRect(in: CGRect(x: 4.5, y: 4.5, width: 6, height: 6), cornerSize: CGSize(width: 1.2, height: 1.2))
                path.move(to: point(7.5, 2.7))
                path.addArc(tangent1End: point(7.5, 1.5), tangent2End: point(1.5, 1.5), radius: 1.2)
                path.addArc(tangent1End: point(1.5, 1.5), tangent2End: point(1.5, 7.5), radius: 1.2)
                path.addArc(tangent1End: point(1.5, 7.5), tangent2End: point(2.7, 7.5), radius: 1.2)
                path.addLine(to: point(2.7, 7.5))
            case .check:
                line((1.5, 4.2), (3.9, 6.5), (8.5, 1.5))
            case .clock:
                path.addEllipse(in: CGRect(x: 1.8, y: 1.8, width: 12.4, height: 12.4))
                line((8, 4.5), (8, 8), (10.4, 9.6))
            case .folder:
                // A folder with its tab at the top left, corners rounded.
                path.move(to: point(1.8, 4.3))
                path.addQuadCurve(to: point(3, 3.1), control: point(1.8, 3.1))
                path.addLine(to: point(6, 3.1))
                path.addLine(to: point(7.4, 4.7))
                path.addLine(to: point(13, 4.7))
                path.addQuadCurve(to: point(14.2, 5.9), control: point(14.2, 4.7))
                path.addLine(to: point(14.2, 11.7))
                path.addQuadCurve(to: point(13, 12.9), control: point(14.2, 12.9))
                path.addLine(to: point(3, 12.9))
                path.addQuadCurve(to: point(1.8, 11.7), control: point(1.8, 12.9))
                path.closeSubpath()
            case .grip:
                for y in [2.0, 7.0, 12.0] {
                    for x in [2.0, 6.0] {
                        path.addEllipse(in: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4))
                    }
                }
            }
            let size = kind.size
            return path.applying(CGAffineTransform(scaleX: rect.width / size.width, y: rect.height / size.height))
                .offsetBy(dx: rect.minX, dy: rect.minY)
        }
    }

    /// The menu bar icon: the design's clock, with a dot beside it while a job is running.
    @MainActor
    static func menuBarImage(running: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: running ? 18 : 16, height: 16), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let clock = Drawing(kind: .clock).path(in: CGRect(x: 0, y: 0, width: 16, height: 16))
            context.setStrokeColor(NSColor.black.cgColor)
            context.setFillColor(NSColor.black.cgColor)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.addPath(clock.cgPath)
            context.strokePath()
            if running {
                // Clear a little room around the dot so it reads against the clock's rim.
                context.setBlendMode(.clear)
                context.fillEllipse(in: CGRect(x: 9.5, y: 8, width: 8.5, height: 8.5))
                context.setBlendMode(.normal)
                context.fillEllipse(in: CGRect(x: 11.25, y: 9.75, width: 5, height: 5))
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
