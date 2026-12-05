import SwiftUI
import AppKit
import MarginCore

// MARK: - Drag-and-Drop Reorder Delegates for Merged Excerpts & Comment Blocks

struct MergedExcerptReorderDropDelegate: DropDelegate {
    let targetExcerptID: String
    let nodeID: String
    let dragTypeIdentifier: String
    @Binding var draggedID: String?
    @Binding var dropTargetID: String?
    let onReorder: (String, String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        draggedID != nil && info.hasItemsConforming(to: [dragTypeIdentifier])
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info), let dragged = draggedID, dragged != targetExcerptID else { return }
        dropTargetID = targetExcerptID
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .cancel) }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropTargetID == targetExcerptID {
            dropTargetID = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            dropTargetID = nil
            draggedID = nil
        }
        guard validateDrop(info: info), let fromID = draggedID, fromID != targetExcerptID else { return false }
        onReorder(fromID, targetExcerptID)
        return true
    }
}

struct CommentBlockReorderDropDelegate: DropDelegate {
    let targetBlockID: String
    let dragTypeIdentifier: String
    @Binding var draggedID: String?
    @Binding var dropTargetID: String?
    let onReorder: (String, String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        draggedID != nil && info.hasItemsConforming(to: [dragTypeIdentifier])
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info), let dragged = draggedID, dragged != targetBlockID else { return }
        dropTargetID = targetBlockID
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .cancel) }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropTargetID == targetBlockID {
            dropTargetID = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            dropTargetID = nil
            draggedID = nil
        }
        guard validateDrop(info: info), let fromID = draggedID, fromID != targetBlockID else { return false }
        onReorder(fromID, targetBlockID)
        return true
    }
}

// MARK: - Handwriting sketch pad

struct CardHandwritingPadView: View {
    @Binding var strokes: [[CodablePoint]]
    let strokeColor: Color
    let palette: MarginThemePalette

    @State private var activeStroke: [CGPoint] = []
    @State private var lineWidth: CGFloat = 2.2

    init(strokes: Binding<[[CodablePoint]]>, strokeColor: Color, palette: MarginThemePalette) {
        self._strokes = strokes
        self.strokeColor = strokeColor
        self.palette = palette
    }

    private static func smoothBezierPath(for points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 2 {
            path.addLine(to: points[1])
        } else if points.count > 2 {
            for i in 1..<(points.count - 1) {
                let mid = CGPoint(
                    x: (points[i].x + points[i + 1].x) * 0.5,
                    y: (points[i].y + points[i + 1].y) * 0.5
                )
                path.addQuadCurve(to: mid, control: points[i])
            }
            if let last = points.last {
                path.addLine(to: last)
            }
        }
        return path
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                let maxX = max(4, geo.size.width - 2)
                let maxY = max(4, geo.size.height - 2)
                ZStack {
                    RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                        .fill(palette.cardElevatedBackground.color)

                    Canvas { context, size in
                        var gridPath = Path()
                        let step: CGFloat = 20
                        var gx: CGFloat = step
                        while gx < size.width {
                            gridPath.move(to: CGPoint(x: gx, y: 0))
                            gridPath.addLine(to: CGPoint(x: gx, y: size.height))
                            gx += step
                        }
                        var gy: CGFloat = step
                        while gy < size.height {
                            gridPath.move(to: CGPoint(x: 0, y: gy))
                            gridPath.addLine(to: CGPoint(x: size.width, y: gy))
                            gy += step
                        }
                        context.stroke(gridPath, with: .color(palette.divider.withOpacity(0.36).color), lineWidth: MarginTokens.Stroke.hairline)

                        for stroke in strokes where stroke.count >= 2 {
                            let smooth = Self.smoothBezierPath(for: stroke.map(\.cgPoint))
                            context.stroke(smooth, with: .color(strokeColor), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                        }

                        if activeStroke.count >= 2 {
                            let smoothActive = Self.smoothBezierPath(for: activeStroke)
                            context.stroke(smoothActive, with: .color(strokeColor), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let clamped = CGPoint(
                                    x: max(2, min(maxX, value.location.x)),
                                    y: max(2, min(maxY, value.location.y))
                                )
                                activeStroke.append(clamped)
                            }
                            .onEnded { _ in
                                if activeStroke.count >= 2 {
                                    strokes.append(activeStroke.map { CodablePoint($0) })
                                } else if let single = activeStroke.first {
                                    strokes.append([CodablePoint(single), CodablePoint(CGPoint(x: single.x + 0.8, y: single.y + 0.8))])
                                }
                                activeStroke.removeAll(keepingCapacity: true)
                            }
                    )

                    if strokes.isEmpty && activeStroke.isEmpty {
                        Text("触控板 / 鼠标手写批注")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.mutedText.color)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(height: 118)
            .overlay(
                RoundedRectangle(cornerRadius: MarginTokens.Radius.control, style: .continuous)
                    .strokeBorder(palette.divider.color, lineWidth: MarginTokens.Stroke.hairline)
            )

            HStack(spacing: 6) {
                ForEach([1.5, 2.2, 3.4], id: \.self) { w in
                    Button {
                        lineWidth = w
                    } label: {
                        Circle()
                            .fill(lineWidth == w ? strokeColor : palette.mutedText.color)
                            .frame(width: w * 2.5, height: w * 2.5)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if !strokes.isEmpty {
                    Button("撤销") {
                        _ = strokes.popLast()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(palette.secondaryText.color)

                    Button("清空") {
                        strokes.removeAll()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(palette.statusDanger.color)
                }
            }
        }
    }
}
