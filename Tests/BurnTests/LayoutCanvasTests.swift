import Foundation
import Testing
@testable import Burn

struct LayoutCanvasTests {
    @Test func canvasMetricsSnapDragsAndResizes() {
        let m = LayoutCanvasMetrics(width: 304, gap: 6)
        #expect(abs(m.rect(for: LayoutFrame(x: 0, y: 0, w: 12, h: 1)).width - 304) < 0.001)
        let half = m.rect(for: LayoutFrame(x: 6, y: 1, w: 6, h: 2))
        #expect(abs(half.maxX - 304) < 0.001)
        #expect(half.minY == m.rowStride)

        let origin = LayoutFrame(x: 0, y: 0, w: 6, h: 2)
        #expect(m.moving(origin, by: CGSize(width: m.columnStride * 5.6, height: m.rowStride * 2.4)) == LayoutFrame(x: 6, y: 2, w: 6, h: 2))
        #expect(m.moving(origin, by: CGSize(width: -500, height: -500)) == origin)
        #expect(m.moving(origin, by: CGSize(width: 5000, height: 0)).x == 6)

        #expect(m.resizing(origin, edges: .trailing, by: CGSize(width: m.columnStride * 2, height: 0)).w == 8)
        #expect(m.resizing(origin, edges: .trailing, by: CGSize(width: 5000, height: 0)).w == 12)
        #expect(m.resizing(origin, edges: [.trailing, .bottom], by: CGSize(width: -5000, height: -5000)) == LayoutFrame(x: 0, y: 0, w: 1, h: 1))
        let left = m.resizing(LayoutFrame(x: 6, y: 0, w: 6, h: 2), edges: .leading, by: CGSize(width: -m.columnStride * 2, height: 0))
        #expect(left == LayoutFrame(x: 4, y: 0, w: 8, h: 2))

        #expect(LayoutCanvasMetrics.columns(forWidth: 304, editing: false) == 12)
        #expect(LayoutCanvasMetrics.columns(forWidth: 200, editing: false) == 6)
        #expect(LayoutCanvasMetrics.columns(forWidth: 120, editing: false) == 4)
        #expect(LayoutCanvasMetrics.columns(forWidth: 120, editing: true) == 12)
    }
}
