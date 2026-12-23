import Foundation
import CoreGraphics

enum WindowHalf {
    case left, right
}

struct GridSelection: Equatable {
    let columns: ClosedRange<Int>
    let rows: ClosedRange<Int>

    init(startColumn: Int, startRow: Int, endColumn: Int, endRow: Int) {
        columns = min(startColumn, endColumn)...max(startColumn, endColumn)
        rows = min(startRow, endRow)...max(startRow, endRow)
    }
}

/// Pure calculations in global coordinates, expressed in points.
enum WindowGeometry {
    static func accessibilityRect(_ rect: CGRect, primaryTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryTop - rect.maxY, width: rect.width, height: rect.height)
    }

    static func half(_ side: WindowHalf, of rect: CGRect) -> CGRect {
        let leftWidth = floor(rect.width / 2)
        return CGRect(
            x: side == .left ? rect.minX : rect.minX + leftWidth,
            y: rect.minY,
            width: side == .left ? leftWidth : rect.width - leftWidth,
            height: rect.height
        )
    }

    /// Shared boundaries avoid gaps when the usable dimensions are not divisible by the grid.
    static func gridRect(_ selection: GridSelection, columns: Int, rows: Int, in rect: CGRect) -> CGRect? {
        guard columns > 0, rows > 0,
              selection.columns.lowerBound >= 0, selection.columns.upperBound < columns,
              selection.rows.lowerBound >= 0, selection.rows.upperBound < rows,
              rect.width > 0, rect.height > 0 else { return nil }
        let left = floor(rect.width * CGFloat(selection.columns.lowerBound) / CGFloat(columns))
        let right = floor(rect.width * CGFloat(selection.columns.upperBound + 1) / CGFloat(columns))
        let top = floor(rect.height * CGFloat(selection.rows.lowerBound) / CGFloat(rows))
        let bottom = floor(rect.height * CGFloat(selection.rows.upperBound + 1) / CGFloat(rows))
        return CGRect(x: rect.minX + left, y: rect.minY + top, width: right - left, height: bottom - top)
    }

    static func screenIndex(for window: CGRect, screens: [CGRect]) -> Int? {
        let areas = screens.map { screen -> CGFloat in
            let intersection = screen.intersection(window)
            return intersection.isNull ? 0 : intersection.width * intersection.height
        }
        guard let largest = areas.max(), largest > 0 else { return nil }
        return areas.firstIndex(of: largest)
    }
}

/// A horizontal chain with shared internal edges, in AX coordinates.
enum WindowGroupGeometry {
    private static let alignmentTolerance: CGFloat = 3
    static let readbackTolerance: CGFloat = 0.5

    static func isChain(_ frames: [CGRect]) -> Bool {
        guard frames.count >= 2 else { return false }
        return zip(frames, frames.dropFirst()).allSatisfy {
            $0.minX < $1.minX && $0.maxX < $1.maxX &&
            abs($0.maxX - $1.minX) <= alignmentTolerance &&
            WindowPairGeometry.areAdjacent($0, $1, tolerance: alignmentTolerance)
        }
    }

    /// Candidates are in placement priority order. An existing group is a single candidate.
    static func connectedCandidates(to source: CGRect, candidates: [[CGRect]], screens: [CGRect]) -> [Int] {
        guard let screen = WindowGeometry.screenIndex(for: source, screens: screens) else { return [] }
        var remaining = candidates.indices.filter { index in
            !candidates[index].isEmpty && candidates[index].allSatisfy {
                WindowGeometry.screenIndex(for: $0, screens: screens) == screen
            }
        }
        var frames = [source]
        var connected: [Int] = []
        while let position = remaining.firstIndex(where: { index in
            isChain((frames + candidates[index]).sorted { $0.minX < $1.minX })
        }) {
            let index = remaining.remove(at: position)
            connected.append(index)
            frames.append(contentsOf: candidates[index])
        }
        return connected
    }

    /// Keep the outer bounds fixed and adjust only the immediate neighbors.
    static func resizedFrames(source: CGRect, index: Int, previous: [CGRect]) -> [CGRect]? {
        guard previous.indices.contains(index), isChain(previous) else { return nil }
        let original = previous[index]
        if source == original { return previous }
        guard source.width > 0, source.height > 0,
              abs(source.minY - original.minY) <= alignmentTolerance,
              abs(source.maxY - original.maxY) <= alignmentTolerance else { return nil }
        let leftDelta = abs(source.minX - original.minX)
        let rightDelta = abs(source.maxX - original.maxX)
        // AX frames can drift slightly on the anchored edges. Select the moving
        // edge by its displacement, even when the shared edge moved only one point.
        guard source.width != original.width, leftDelta != rightDelta else { return nil }
        var result = previous
        result[index] = source
        if leftDelta > rightDelta {
            guard index > 0, rightDelta <= alignmentTolerance else { return nil }
            let neighbor = previous[index - 1]
            guard source.minX > neighbor.minX else { return nil }
            result[index - 1] = CGRect(x: neighbor.minX, y: neighbor.minY,
                                      width: source.minX - neighbor.minX, height: neighbor.height)
        } else {
            guard index < previous.count - 1, leftDelta <= alignmentTolerance else { return nil }
            let neighbor = previous[index + 1]
            guard source.maxX < neighbor.maxX else { return nil }
            result[index + 1] = CGRect(x: source.maxX, y: neighbor.minY,
                                      width: neighbor.maxX - source.maxX, height: neighbor.height)
        }
        return isChain(result) ? result : nil
    }

    static func matchesReadback(_ actual: CGRect, target: CGRect) -> Bool {
        let tolerance = readbackTolerance
        return abs(actual.minX - target.minX) <= tolerance &&
            abs(actual.minY - target.minY) <= tolerance &&
            abs(actual.maxX - target.maxX) <= tolerance &&
            abs(actual.maxY - target.maxY) <= tolerance
    }
}

/// Geometry for exactly two horizontally adjacent windows, in AX coordinates.
enum WindowPairGeometry {
    static func junction(for frames: [CGRect]) -> CGRect? {
        guard frames.count == 2, WindowGroupGeometry.isChain(frames) else { return nil }
        let top = max(frames[0].minY, frames[1].minY)
        let bottom = min(frames[0].maxY, frames[1].maxY)
        guard top < bottom else { return nil }
        return CGRect(x: (frames[0].maxX + frames[1].minX) / 2, y: top,
                      width: 0, height: bottom - top)
    }

    static func resizedTogether(_ frames: [CGRect], offset: CGFloat,
                                minimumLeftWidth: CGFloat = 1, minimumRightWidth: CGFloat = 1) -> [CGRect]? {
        guard offset.isFinite, let junction = junction(for: frames) else { return nil }
        if offset == 0 { return frames }
        let left = frames[0]
        let right = frames[1]
        let lowerBound = left.minX + minimumLeftWidth
        let upperBound = right.maxX - minimumRightWidth
        guard lowerBound <= upperBound else { return frames }
        // Quantize the shared edge once. Apps can round position and width independently.
        let requested = junction.minX + offset
        let firstWholePoint = lowerBound.rounded(.up)
        let lastWholePoint = upperBound.rounded(.down)
        let x: CGFloat
        if firstWholePoint <= lastWholePoint {
            x = min(max(requested.rounded(), firstWholePoint), lastWholePoint)
        } else {
            // A narrow interval between measured limits may contain no whole point.
            x = min(max(requested, lowerBound), upperBound)
        }
        guard offset > 0 ? x > junction.minX : x < junction.minX else { return frames }
        return framesAtJunction(x, left: left, right: right)
    }

    private static func framesAtJunction(_ x: CGFloat, left: CGRect, right: CGRect) -> [CGRect] {
        return [
            CGRect(x: left.minX, y: left.minY, width: x - left.minX, height: left.height),
            CGRect(x: x, y: right.minY, width: right.maxX - x, height: right.height)
        ]
    }

    /// Interpret a settled shrink readback as a width limit only when its position
    /// and height agree with the resize. The outer bounds come from the original pair.
    static func resizedAtWidthLimit(_ frames: [CGRect], requested: CGRect,
                                    observed: CGRect, shrinking index: Int) -> [CGRect]? {
        guard junction(for: frames) != nil, frames.indices.contains(index) else { return nil }
        let original = frames[index]
        let tolerance = WindowGroupGeometry.readbackTolerance
        guard requested.width < original.width,
              observed.width > requested.width + tolerance, observed.width <= original.width,
              abs(observed.minY - original.minY) <= tolerance,
              abs(observed.maxY - original.maxY) <= tolerance else { return nil }
        let matchesRequestedOrigin = abs(observed.minX - requested.minX) <= tolerance
        let keepsRightEdge = index == 1 && abs(observed.maxX - original.maxX) <= tolerance
        guard matchesRequestedOrigin || keepsRightEdge else { return nil }
        let x = index == 0 ? original.minX + observed.width : original.maxX - observed.width
        guard x >= frames[0].minX + 1, x <= frames[1].maxX - 1 else { return nil }
        return framesAtJunction(x, left: frames[0], right: frames[1])
    }

    /// Prefer the most recently placed eligible neighbor when both sides have candidates.
    static func adjacentIndex(for window: CGRect, candidates: [CGRect]) -> Int? {
        candidates.lastIndex { areAdjacent(window, $0) }
    }

    static func areAdjacent(_ first: CGRect, _ second: CGRect, tolerance: CGFloat = 3) -> Bool {
        guard first.width > 0, second.width > 0, first.height > 0, second.height > 0,
              abs(first.minY - second.minY) <= tolerance,
              abs(first.maxY - second.maxY) <= tolerance else { return false }
        return abs(first.maxX - second.minX) <= tolerance ||
               abs(second.maxX - first.minX) <= tolerance
    }

    /// Only the shared edge may move; changing an outer edge or moving the window unlinks the pair.
    static func neighborFrame(source: CGRect, previous: CGRect, neighbor: CGRect) -> CGRect? {
        let tolerance: CGFloat = 3
        guard areAdjacent(previous, neighbor),
              abs(source.minY - previous.minY) <= tolerance,
              abs(source.maxY - previous.maxY) <= tolerance,
              source.width > 0 else { return nil }
        if abs(previous.maxX - neighbor.minX) <= tolerance {
            guard abs(source.minX - previous.minX) <= tolerance,
                  source.maxX < neighbor.maxX else { return nil }
            return CGRect(x: source.maxX, y: neighbor.minY,
                          width: neighbor.maxX - source.maxX, height: neighbor.height)
        } else {
            guard abs(source.maxX - previous.maxX) <= tolerance,
                  source.minX > neighbor.minX else { return nil }
            return CGRect(x: neighbor.minX, y: neighbor.minY,
                          width: source.minX - neighbor.minX, height: neighbor.height)
        }
    }
}
