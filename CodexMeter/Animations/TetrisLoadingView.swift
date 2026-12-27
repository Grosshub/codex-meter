import SwiftUI

struct TetrisLoadingView: View {
    var size: CGFloat = 120
    var speed: Double = 0.8

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date.now

    private struct Cell {
        let x: Int
        let y: Int
    }

    private struct Piece {
        let cells: [Cell]
        let color: Color
        let landingRow: Int
    }

    private let pieces = [
        Piece(cells: [.init(x: 0, y: 0), .init(x: 1, y: 0), .init(x: 0, y: 1), .init(x: 1, y: 1)],
              color: .blue, landingRow: 6),
        Piece(cells: [.init(x: 2, y: 0), .init(x: 3, y: 0), .init(x: 4, y: 0), .init(x: 3, y: 1)],
              color: .purple, landingRow: 6),
        Piece(cells: [.init(x: 4, y: 0), .init(x: 5, y: 0), .init(x: 5, y: 1), .init(x: 5, y: 2)],
              color: .teal, landingRow: 5)
    ]

    var body: some View {
        Group {
            if reduceMotion {
                ProgressView()
                    .controlSize(.small)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                    Canvas { context, canvasSize in
                        draw(context, size: canvasSize, elapsed: timeline.date.timeIntervalSince(startedAt))
                    }
                }
                .clipped()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func draw(_ context: GraphicsContext, size: CGSize, elapsed: TimeInterval) {
        let cell = min(size.width / 6, size.height / 8)
        let originX = (size.width - cell * 6) / 2
        let originY = (size.height - cell * 8) / 2

        func block(x: Int, y: CGFloat, color: Color) {
            let rect = CGRect(
                x: originX + CGFloat(x) * cell + 1,
                y: originY + y * cell + 1,
                width: cell - 2,
                height: cell - 2
            )
            context.fill(Path(roundedRect: rect, cornerRadius: cell * 0.2), with: .color(color))
        }

        for row in 0..<8 {
            for column in 0..<6 {
                block(x: column, y: CGFloat(row), color: .primary.opacity(0.06))
            }
        }

        let phase = (max(0, elapsed) * max(speed, 0.1))
            .truncatingRemainder(dividingBy: Double(pieces.count) + 0.4)
        for (index, piece) in pieces.enumerated() {
            let progress = phase - Double(index)
            guard progress >= 0 else { break }
            let offset = CGFloat(min(progress, 1)) * CGFloat(piece.landingRow)
            for cell in piece.cells {
                block(x: cell.x, y: CGFloat(cell.y) + offset, color: piece.color)
            }
        }
    }
}
