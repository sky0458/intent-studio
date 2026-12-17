import AppKit
import Testing
@testable import MarkdownEngine

@Test func sourceViewportClipsInsetsOnlyWhileActuallyCrossingTheirEmptyBand() throws {
    let inset = CGPoint(x: 14, y: 12)
    let top = try #require(SourceViewportGeometry.containerBounds(
        of: CGRect(x: 0, y: 0, width: 450, height: 360), origin: inset))
    #expect(top == CGRect(x: 0, y: 0, width: 436, height: 348))
    let afterScroll = try #require(SourceViewportGeometry.containerBounds(
        of: CGRect(x: 34, y: 650, width: 450, height: 360), origin: inset))
    #expect(afterScroll == CGRect(x: 20, y: 638, width: 450, height: 360))
    #expect(afterScroll.intersects(CGRect(x: 20, y: 995, width: 50, height: 20)))
    #expect(SourceViewportGeometry.containerBounds(
        of: CGRect(x: 0, y: -20, width: 100, height: 15), origin: inset) == nil)
}
