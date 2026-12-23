import CoreGraphics
import Testing

@MainActor
struct WindowGeometryTests {
    @Test func resizingInFourWindowGroupChangesOnlyImmediateNeighbor() throws {
        let frames = (0..<4).map { CGRect(x: $0 * 400, y: 25, width: 400, height: 800) }
        let source = CGRect(x: 400, y: 25, width: 500, height: 800)
        let result = try #require(WindowGroupGeometry.resizedFrames(source: source, index: 1, previous: frames))
        #expect(result[0] == frames[0])
        #expect(result[1] == source)
        #expect(result[2] == CGRect(x: 900, y: 25, width: 300, height: 800))
        #expect(result[3] == frames[3])
        #expect(WindowGroupGeometry.isChain(result))
    }

    @Test func middleWindowCanResizeItsLeftEdge() throws {
        let frames = (0..<3).map { CGRect(x: -1200 + $0 * 400, y: -900, width: 400, height: 800) }
        let source = CGRect(x: -900, y: -900, width: 500, height: 800)
        let result = try #require(WindowGroupGeometry.resizedFrames(source: source, index: 1, previous: frames))
        #expect(result[0] == CGRect(x: -1200, y: -900, width: 300, height: 800))
        #expect(result[1] == source)
        #expect(result[2] == frames[2])
    }

    @Test func groupRejectsOuterEdgesMovesAndCollapsedNeighbors() {
        let frames = (0..<3).map { CGRect(x: $0 * 400, y: 25, width: 400, height: 800) }
        #expect(WindowGroupGeometry.resizedFrames(
            source: CGRect(x: -100, y: 25, width: 500, height: 800), index: 0, previous: frames) == nil)
        #expect(WindowGroupGeometry.resizedFrames(
            source: CGRect(x: 500, y: 25, width: 400, height: 800), index: 1, previous: frames) == nil)
        #expect(WindowGroupGeometry.resizedFrames(
            source: CGRect(x: 400, y: 25, width: 800, height: 800), index: 1, previous: frames) == nil)
        #expect(WindowGroupGeometry.resizedFrames(source: frames[0], index: 4, previous: frames) == nil)
        #expect(!WindowGroupGeometry.isChain([frames[0], frames[2]]))
        #expect(!WindowGroupGeometry.isChain([frames[0], frames[0]]))
    }

    @Test func smallJunctionResizeLeavesTheOtherJunctionUntouched() throws {
        let left = CGRect(x: 0, y: 25, width: 399, height: 800)
        let center = CGRect(x: 400, y: 25, width: 400, height: 800)
        let right = CGRect(x: 800, y: 25, width: 400, height: 800)
        let source = CGRect(x: 400, y: 25, width: 401, height: 800)
        let result = try #require(WindowGroupGeometry.resizedFrames(
            source: source, index: 1, previous: [left, center, right]))
        #expect(result == [left, source, CGRect(x: 801, y: 25, width: 399, height: 800)])
    }

    @Test func smallWindowMovesAndOuterEdgeResizesDoNotMoveTheJunction() {
        let left = CGRect(x: 0, y: 25, width: 400, height: 800)
        let right = CGRect(x: 400, y: 25, width: 400, height: 800)
        for source in [
            left.offsetBy(dx: 1, dy: 0),
            left.offsetBy(dx: 0, dy: 1),
            CGRect(x: 1, y: 25, width: 399, height: 800)
        ] {
            #expect(WindowGroupGeometry.resizedFrames(source: source, index: 0, previous: [left, right]) == nil)
        }
    }

    @Test func junctionResizeToleratesSmallChangesOnAnchoredEdges() throws {
        let left = CGRect(x: 0, y: 25, width: 400, height: 800)
        let right = CGRect(x: 400, y: 25, width: 400, height: 800)
        let resizedLeft = CGRect(x: 1, y: 26, width: 430, height: 801)
        let firstResult = try #require(WindowGroupGeometry.resizedFrames(
            source: resizedLeft, index: 0, previous: [left, right]))
        #expect(firstResult == [resizedLeft, CGRect(x: 431, y: 25, width: 369, height: 800)])

        let resizedRight = CGRect(x: 375, y: 26, width: 426, height: 799)
        let secondResult = try #require(WindowGroupGeometry.resizedFrames(
            source: resizedRight, index: 1, previous: [left, right]))
        #expect(secondResult == [CGRect(x: 0, y: 25, width: 375, height: 800), resizedRight])
    }

    @Test func draggingTheJunctionResizesBothWindowsAndPreservesTheirOuterEdges() throws {
        let left = CGRect(x: -800, y: -400, width: 400, height: 600)
        let right = CGRect(x: -400, y: -399, width: 400, height: 600)
        let pair = [left, right]
        #expect(WindowPairGeometry.junction(for: pair) == CGRect(x: -400, y: -399, width: 0, height: 599))
        #expect(WindowPairGeometry.resizedTogether(pair, offset: 75) == [
            CGRect(x: -800, y: -400, width: 475, height: 600),
            CGRect(x: -325, y: -399, width: 325, height: 600)
        ])
        #expect(WindowPairGeometry.resizedTogether(pair, offset: -1) == [
            CGRect(x: -800, y: -400, width: 399, height: 600),
            CGRect(x: -401, y: -399, width: 401, height: 600)
        ])
    }

    @Test func draggingTheJunctionStopsBeforeEitherWindowCollapses() throws {
        let pair = [CGRect(x: 0, y: 25, width: 400, height: 800),
                    CGRect(x: 402, y: 25, width: 398, height: 800)]
        #expect(WindowPairGeometry.resizedTogether(pair, offset: 0) == pair)
        let towardsLeft = try #require(WindowPairGeometry.resizedTogether(pair, offset: -1000))
        let towardsRight = try #require(WindowPairGeometry.resizedTogether(pair, offset: 1000))
        #expect(towardsLeft[0].width == 1)
        #expect(towardsRight[1].width == 1)
        #expect(towardsLeft[1].maxX == pair[1].maxX)
        #expect(towardsRight[0].minX == pair[0].minX)
        #expect(WindowPairGeometry.resizedTogether(pair + [pair[1]], offset: 1) == nil)
    }

    @Test func fractionalDragUsesOneWholePointForBothWindows() throws {
        let pair = [CGRect(x: 0, y: 25, width: 1400, height: 1410),
                    CGRect(x: 1400, y: 25, width: 1600, height: 1410)]
        let offset: CGFloat = 186.70703125
        let oldTarget = CGRect(x: 1400 + offset, y: 25, width: 1600 - offset, height: 1410)
        let oldReadback = CGRect(x: oldTarget.minX.rounded(.down), y: 25,
                                 width: oldTarget.width.rounded(.down), height: 1410)
        #expect(!WindowGroupGeometry.matchesReadback(oldReadback, target: oldTarget))

        let targets = try #require(WindowPairGeometry.resizedTogether(pair, offset: offset))
        #expect(targets[0].maxX == 1587)
        #expect(targets[0].maxX == targets[1].minX)
        #expect(targets[1].maxX == pair[1].maxX)
        let readback = CGRect(x: targets[1].minX.rounded(.down), y: 25,
                              width: targets[1].width.rounded(.down), height: 1410)
        #expect(WindowGroupGeometry.matchesReadback(readback, target: targets[1]))
    }

    @Test func roundingKeepsMeasuredLimitsAndNeverMovesAgainstTheDrag() throws {
        let pair = [CGRect(x: -800, y: 25, width: 400.75, height: 800),
                    CGRect(x: -399.25, y: 25, width: 399.5, height: 800)]
        #expect(WindowPairGeometry.resizedTogether(pair, offset: -0.01) == pair)
        let left = try #require(WindowPairGeometry.resizedTogether(pair, offset: -275, minimumLeftWidth: 200.25))
        let right = try #require(WindowPairGeometry.resizedTogether(pair, offset: 275, minimumRightWidth: 200.75))
        #expect(left[0].maxX == -599)
        #expect(right[1].minX == -201)
        #expect(left[0].minX == pair[0].minX)
        #expect(right[1].maxX == pair[1].maxX)
        let narrowRange = try #require(WindowPairGeometry.resizedTogether(
            pair, offset: 1, minimumLeftWidth: 400.25, minimumRightWidth: 399.375))
        #expect(narrowRange[1].minX == -399.125)
    }

    @Test func readbackDetectsARefusedOnePointResize() {
        let target = CGRect(x: 401, y: 25, width: 399, height: 800)
        #expect(WindowGroupGeometry.matchesReadback(target.offsetBy(dx: 0.5, dy: 0), target: target))
        #expect(!WindowGroupGeometry.matchesReadback(
            CGRect(x: 400, y: 25, width: 400, height: 800), target: target))
        #expect(!WindowGroupGeometry.matchesReadback(
            CGRect(x: 401.5, y: 25, width: 399.5, height: 800), target: target))
    }

    @Test func measuredMinimumSetsTheJunctionAndKeepsBothOuterEdges() throws {
        let pair = [CGRect(x: -800, y: 25, width: 400, height: 800),
                    CGRect(x: -400, y: 25, width: 400, height: 800)]
        let requestedRight = CGRect(x: -160, y: 25, width: 160, height: 800)
        let clampedRight = CGRect(x: -160, y: 25, width: 200, height: 800)
        let rightResult = try #require(WindowPairGeometry.resizedAtWidthLimit(
            pair, requested: requestedRight, observed: clampedRight, shrinking: 1))
        #expect(rightResult == [CGRect(x: -800, y: 25, width: 600, height: 800),
                                CGRect(x: -200, y: 25, width: 200, height: 800)])
        #expect(WindowPairGeometry.resizedTogether(pair, offset: 240, minimumRightWidth: 200) == rightResult)

        let requestedLeft = CGRect(x: -800, y: 25, width: 160, height: 800)
        let clampedLeft = CGRect(x: -800, y: 25, width: 210, height: 800)
        let leftResult = try #require(WindowPairGeometry.resizedAtWidthLimit(
            pair, requested: requestedLeft, observed: clampedLeft, shrinking: 0))
        #expect(leftResult == [clampedLeft, CGRect(x: -590, y: 25, width: 590, height: 800)])
        #expect(WindowPairGeometry.resizedTogether(pair, offset: -240, minimumLeftWidth: 210) == leftResult)
    }

    @Test func widthLimitRejectsReadbacksWithUnrelatedGeometryChanges() {
        let pair = [CGRect(x: 0, y: 25, width: 400, height: 800),
                    CGRect(x: 400, y: 25, width: 400, height: 800)]
        let requested = CGRect(x: 650, y: 25, width: 150, height: 800)
        for observed in [
            CGRect(x: 650, y: 40, width: 200, height: 800),
            CGRect(x: 650, y: 25, width: 200, height: 700),
            CGRect(x: 570, y: 25, width: 200, height: 800),
            CGRect(x: 650, y: 25, width: 450, height: 800)
        ] {
            #expect(WindowPairGeometry.resizedAtWidthLimit(
                pair, requested: requested, observed: observed, shrinking: 1) == nil)
        }
        // Apps can clamp while preserving the original right edge instead of the requested origin.
        #expect(WindowPairGeometry.resizedAtWidthLimit(
            pair, requested: requested, observed: CGRect(x: 600, y: 25, width: 200, height: 800), shrinking: 1)?
            .last?.minX == 600)
    }

    @Test func associationSkipsOtherScreensAndOverlappingCandidates() {
        let screens = [CGRect(x: -1200, y: 0, width: 1200, height: 900),
                       CGRect(x: 0, y: 0, width: 1200, height: 900)]
        let source = CGRect(x: 0, y: 25, width: 400, height: 800)
        let otherScreen = CGRect(x: -400, y: 25, width: 400, height: 800)
        let preferred = CGRect(x: 400, y: 25, width: 400, height: 800)
        let competing = CGRect(x: 400, y: 25, width: 300, height: 800)
        let farRight = CGRect(x: 800, y: 25, width: 400, height: 800)
        #expect(WindowGroupGeometry.connectedCandidates(
            to: source, candidates: [[otherScreen], [farRight], [preferred], [competing]], screens: screens) == [2, 1])
        #expect(WindowGroupGeometry.connectedCandidates(
            to: source, candidates: [[otherScreen, preferred], [competing]], screens: screens) == [1])
    }

    @Test func associationCanBridgeTwoExistingGroups() {
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let frames = (0..<5).map { CGRect(x: $0 * 200, y: 25, width: 200, height: 800) }
        #expect(WindowGroupGeometry.connectedCandidates(
            to: frames[2], candidates: [[frames[0], frames[1]], [frames[3], frames[4]]], screens: [screen]) == [0, 1])
    }

    @Test func reverseDragSelectsSameRectangle() {
        let selection = GridSelection(startColumn: 3, startRow: 2, endColumn: 1, endRow: 0)
        #expect(selection.columns == 1...3)
        #expect(selection.rows == 0...2)
        #expect(WindowGeometry.gridRect(selection, columns: 4, rows: 3,
                                       in: CGRect(x: -1200, y: -900, width: 1200, height: 900)) ==
                CGRect(x: -900, y: -900, width: 900, height: 900))
    }

    @Test func adjacentGridZonesCoverOddUsableArea() throws {
        let usable = CGRect(x: -1919, y: 25, width: 1919, height: 1001)
        var totalArea: CGFloat = 0
        for row in 0..<3 {
            var previousRight = usable.minX
            for column in 0..<4 {
                let selection = GridSelection(startColumn: column, startRow: row,
                                              endColumn: column, endRow: row)
                let rect = try #require(WindowGeometry.gridRect(selection, columns: 4, rows: 3, in: usable))
                #expect(rect.minX == previousRight)
                #expect(usable.contains(rect))
                previousRight = rect.maxX
                totalArea += rect.width * rect.height
            }
            #expect(previousRight == usable.maxX)
        }
        #expect(totalArea == usable.width * usable.height)
        let full = GridSelection(startColumn: 0, startRow: 0, endColumn: 3, endRow: 2)
        #expect(WindowGeometry.gridRect(full, columns: 4, rows: 3, in: usable) == usable)
    }

    @Test func gridRejectsInvalidDimensionsAndSelection() {
        let usable = CGRect(x: 0, y: 25, width: 1440, height: 835)
        let cell = GridSelection(startColumn: 0, startRow: 0, endColumn: 0, endRow: 0)
        #expect(WindowGeometry.gridRect(cell, columns: 0, rows: 3, in: usable) == nil)
        #expect(WindowGeometry.gridRect(cell, columns: 4, rows: -1, in: usable) == nil)
        #expect(WindowGeometry.gridRect(cell, columns: 4, rows: 3, in: .zero) == nil)
        let outside = GridSelection(startColumn: -1, startRow: 0, endColumn: 4, endRow: 3)
        #expect(WindowGeometry.gridRect(outside, columns: 4, rows: 3, in: usable) == nil)
    }

    @Test func singleCellGridUsesWholeUsableArea() {
        let usable = CGRect(x: 0, y: 25, width: 1440, height: 835)
        let cell = GridSelection(startColumn: 0, startRow: 0, endColumn: 0, endRow: 0)
        #expect(WindowGeometry.gridRect(cell, columns: 1, rows: 1, in: usable) == usable)
    }

    @Test func resizingLeftWindowPreservesPairOuterBounds() throws {
        let left = CGRect(x: -1200, y: 25, width: 600, height: 800)
        let right = CGRect(x: -600, y: 25, width: 600, height: 800)
        let resized = CGRect(x: -1200, y: 25, width: 800, height: 800)
        let neighbor = try #require(WindowPairGeometry.neighborFrame(source: resized, previous: left, neighbor: right))
        #expect(neighbor == CGRect(x: -400, y: 25, width: 400, height: 800))
        #expect(resized.maxX == neighbor.minX)
        #expect(resized.union(neighbor) == left.union(right))
    }

    @Test func resizingRightWindowAdjustsLeftNeighbor() throws {
        let left = CGRect(x: 0, y: -900, width: 700, height: 900)
        let right = CGRect(x: 700, y: -900, width: 700, height: 900)
        let resized = CGRect(x: 900, y: -900, width: 500, height: 900)
        let neighbor = try #require(WindowPairGeometry.neighborFrame(source: resized, previous: right, neighbor: left))
        #expect(neighbor == CGRect(x: 0, y: -900, width: 900, height: 900))
        #expect(neighbor.maxX == resized.minX)
        #expect(neighbor.union(resized) == left.union(right))
    }

    @Test func synchronizationRejectsMovesOuterEdgesAndCollapsedNeighbor() {
        let left = CGRect(x: 0, y: 25, width: 700, height: 800)
        let right = CGRect(x: 700, y: 25, width: 700, height: 800)
        for invalid in [
            CGRect(x: 100, y: 25, width: 700, height: 800),
            CGRect(x: -100, y: 25, width: 800, height: 800),
            CGRect(x: 0, y: 100, width: 800, height: 800),
            CGRect(x: 0, y: 25, width: 800, height: 700),
            CGRect(x: 0, y: 25, width: 1400, height: 800)
        ] {
            #expect(WindowPairGeometry.neighborFrame(source: invalid, previous: left, neighbor: right) == nil)
        }
    }

    @Test func pairingRequiresCompleteHorizontalAdjacency() {
        let left = CGRect(x: 0, y: 25, width: 700, height: 800)
        #expect(WindowPairGeometry.areAdjacent(left, CGRect(x: 702, y: 25, width: 698, height: 800)))
        #expect(!WindowPairGeometry.areAdjacent(left, CGRect(x: 720, y: 25, width: 680, height: 800)))
        #expect(!WindowPairGeometry.areAdjacent(left, CGRect(x: 650, y: 25, width: 750, height: 800)))
        #expect(!WindowPairGeometry.areAdjacent(left, CGRect(x: 700, y: 25, width: 700, height: 400)))
        #expect(!WindowPairGeometry.areAdjacent(left, CGRect(x: 0, y: 825, width: 700, height: 800)))
    }

    @Test func automaticAssociationFindsAdjacentGridColumns() throws {
        let usable = CGRect(x: -1600, y: 25, width: 1600, height: 900)
        let third = try #require(WindowGeometry.gridRect(
            GridSelection(startColumn: 2, startRow: 0, endColumn: 2, endRow: 2),
            columns: 4, rows: 3, in: usable))
        let fourth = try #require(WindowGeometry.gridRect(
            GridSelection(startColumn: 3, startRow: 0, endColumn: 3, endRow: 2),
            columns: 4, rows: 3, in: usable))
        let distant = CGRect(x: -1600, y: 25, width: 400, height: 900)
        #expect(WindowPairGeometry.adjacentIndex(for: fourth, candidates: [distant, third]) == 1)
        #expect(WindowPairGeometry.adjacentIndex(for: fourth, candidates: [distant]) == nil)
        #expect(WindowPairGeometry.adjacentIndex(for: fourth, candidates: []) == nil)
        #expect(WindowPairGeometry.adjacentIndex(for: fourth, candidates: [fourth]) == nil)
    }

    @Test func automaticAssociationPrefersLatestEligibleNeighbor() {
        let center = CGRect(x: 400, y: 25, width: 400, height: 900)
        let left = CGRect(x: 0, y: 25, width: 400, height: 900)
        let right = CGRect(x: 800, y: 25, width: 400, height: 900)
        let partial = CGRect(x: 800, y: 25, width: 400, height: 450)
        #expect(WindowPairGeometry.adjacentIndex(for: center, candidates: [left, right, partial]) == 1)
        #expect(WindowPairGeometry.adjacentIndex(for: center, candidates: [right, left]) == 1)
    }

    @Test func usableAreaIsSplitWithoutGap() {
        let usable = CGRect(x: 0, y: 25, width: 1440, height: 835)
        #expect(WindowGeometry.half(.left, of: usable) == CGRect(x: 0, y: 25, width: 720, height: 835))
        #expect(WindowGeometry.half(.right, of: usable) == CGRect(x: 720, y: 25, width: 720, height: 835))
    }

    @Test func oddWidthKeepsAllPointsOnNegativeScreen() {
        let usable = CGRect(x: -1920, y: -300, width: 1919, height: 1000)
        let left = WindowGeometry.half(.left, of: usable)
        let right = WindowGeometry.half(.right, of: usable)
        #expect(left.width == 959)
        #expect(right.width == 960)
        #expect(left.maxX == right.minX)
        #expect(left.union(right) == usable)
    }

    @Test func appKitToAccessibilityConversionIsReversible() {
        let rect = CGRect(x: -1200, y: 1100, width: 1200, height: 850)
        let converted = WindowGeometry.accessibilityRect(rect, primaryTop: 1080)
        #expect(converted == CGRect(x: -1200, y: -870, width: 1200, height: 850))
        #expect(WindowGeometry.accessibilityRect(converted, primaryTop: 1080) == rect)
    }

    @Test func primaryVisibleFrameExcludesMenuAndDock() {
        let visible = CGRect(x: 0, y: 70, width: 1440, height: 805)
        #expect(WindowGeometry.accessibilityRect(visible, primaryTop: 900) ==
                CGRect(x: 0, y: 25, width: 1440, height: 805))
    }

    @Test func choosesLargestIntersectionAndStableTie() {
        let screens = [CGRect(x: -1000, y: 0, width: 1000, height: 800),
                       CGRect(x: 0, y: 0, width: 1000, height: 800)]
        #expect(WindowGeometry.screenIndex(for: CGRect(x: -100, y: 100, width: 500, height: 400), screens: screens) == 1)
        #expect(WindowGeometry.screenIndex(for: CGRect(x: -200, y: 100, width: 400, height: 400), screens: screens) == 0)
    }

    @Test func disconnectedOrEmptyScreensHaveNoMatch() {
        #expect(WindowGeometry.screenIndex(for: .zero, screens: []) == nil)
        #expect(WindowGeometry.screenIndex(for: CGRect(x: 3000, y: 0, width: 100, height: 100),
                                          screens: [CGRect(x: 0, y: 0, width: 1000, height: 800)]) == nil)
    }
}
