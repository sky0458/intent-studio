import Foundation
import Testing
@testable import StudioUI

@Test func oneComputedWorkspaceSlotPerBoundaryWithNoOverlapAndStableIndexesAfterClipping() {
    for count in [1, 2, 3, 6, 16] {
        let ids = (0..<count).map { _ in UUID() }
        let widths = ids.indices.map { 255 + CGFloat($0) * 17.0 }
        let width = widths.reduce(0, +) + CGFloat(count - 1) * StreamInsertionRail.separator
        let rail = StreamInsertionRail(order: ids, widths: widths)
        let bounds = CGRect(x: 0, y: 0, width: width, height: 530)
        let full = rail.slots(in: bounds, visible: bounds)
        #expect(full.map(\.gap.index) == Array(0...count))
        #expect(zip(full, full.dropFirst()).allSatisfy { $0.box.maxX <= $1.box.minX })
        #expect(full.allSatisfy { $0.gap.belongs(to: ids) })
        for i in 1..<count {
            let x = widths.prefix(i).reduce(0, +) + (CGFloat(i) - 0.5) * StreamInsertionRail.separator
            #expect(full[i].box.midX == x)
            #expect(full[i].box.contains(CGPoint(x: x - 1, y: 200)))
            #expect(full[i].box.contains(CGPoint(x: x + 1, y: 200)))
        }
        let cutoff = CGRect(x: 200, y: 0, width: 235, height: bounds.height)
        let clipped = rail.slots(in: bounds, visible: cutoff)
        #expect(!clipped.contains { $0.gap.index == 0 })
        for item in clipped {
            let expected = full.first { $0.gap == item.gap }
            #expect(expected?.box.intersection(cutoff) == item.box)
        }
    }
}

@Test func workspaceGapRejectsStaleNeighborGeometryAndBothAdjacentNoOps() {
    let ids = (0..<3).map { _ in UUID() }
    #expect(StreamLaneGap(1, in: ids).insertingAfterRemoval(of: 1) == nil)
    #expect(StreamLaneGap(2, in: ids).insertingAfterRemoval(of: 1) == nil)
    #expect(StreamLaneGap(0, in: ids).insertingAfterRemoval(of: 1) == 0)
    #expect(StreamLaneGap(3, in: ids).insertingAfterRemoval(of: 0) == 2)
    #expect(!StreamLaneGap(1, in: ids).belongs(to: [ids[1], ids[0], ids[2]]))
    #expect(!StreamLaneGap(3, in: ids).belongs(to: [ids[0], ids[1]]))
}

@Test @MainActor func compactAndExpandedRecordFramesUseSameFractionAndTabsOnlyHideGeometry() {
    for layout in [StreamEditorLayout.columns, .stacked] {
        let pair = StreamEditorPair(layout: layout, fraction: 0.64, isolated: nil)
        let compact = pair.regions(in: .init(x: 0, y: 0, width: 390, height: 108))
        let full = pair.regions(in: .init(x: 0, y: 0, width: 390, height: 384))
        if layout == .columns {
            #expect(compact[0].width == full[0].width && compact[2].minX == full[2].minX)
            #expect(compact[0].width > compact[2].width)
        } else {
            let shortShare = compact[0].height / (compact[0].height + compact[2].height)
            let fullShare = full[0].height / (full[0].height + full[2].height)
            #expect(abs(shortShare - fullShare) < 0.01)
        }
    }
    let tabs = StreamEditorPair(layout: .tabs, fraction: 0.64, isolated: .prompt)
    let bounds = CGRect(x: 0, y: 0, width: 255, height: 290)
    #expect(tabs.regions(in: bounds) == [.zero, .zero, bounds])
}
