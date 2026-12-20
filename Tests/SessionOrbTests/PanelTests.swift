import Foundation
import XCTest
@testable import SessionOrb

final class PanelTests: XCTestCase {
    func testAnchoredResizeAndBridgeOnBothDisplays() {
        for x: CGFloat in [-1440,0] {
            let screen = CGRect(x: x, y: 42, width: 1440, height: 840)
            for offset: CGFloat in [26,720,1320] {
                let orb = CGRect(x: x + offset, y: 412, width: 36, height: 36)
                let pop = FloatingGeometry.popoverFrame(near: orb, height: 460, in: screen)
                let resized = FloatingGeometry.popoverFrame(near: orb, height: 190, in: screen, anchorTop: pop.maxY)
                XCTAssertEqual(pop.maxY, resized.maxY)
                XCTAssertTrue(screen.contains(pop))
                let middleX = pop.midX < orb.midX ? orb.minX - 4 : orb.maxX + 4
                XCTAssertTrue(FloatingGeometry.contains(CGPoint(x: middleX, y: orb.midY), orb: orb, popover: pop))
                XCTAssertFalse(FloatingGeometry.contains(CGPoint(x: middleX, y: orb.minY - 20), orb: orb, popover: pop))
                let bridge = CGPoint(x: middleX, y: (orb.maxY + resized.minY) / 2)
                XCTAssertTrue(FloatingGeometry.contains(bridge, orb: orb, popover: resized))
                let placement = ActivityPreviewController.placement(parent: pop, orb: orb, screen: screen)
                let preview = CGRect(x: placement.x, y: orb.minY, width: placement.width, height: 220)
                XCTAssertTrue(screen.contains(preview))
                XCTAssertFalse(pop.intersects(preview))
                XCTAssertFalse(orb.intersects(preview))
            }
        }
    }

    func testPreviewStaysAlongsideListOnNarrowScreens() {
        for width: CGFloat in [800, 900, 1024, 1280, 1440, 2560] {
            let screen = CGRect(x: -width, y: 40, width: width, height: 690)
            for offset in stride(from: CGFloat(20), through: width - 56, by: 11) {
                let orb = CGRect(x: screen.minX + offset, y: 200, width: 36, height: 36)
                let pop = FloatingGeometry.popoverFrame(near: orb, height: 492, in: screen)
                let result = ActivityPreviewController.placement(parent: pop, orb: orb, screen: screen)
                let frame = CGRect(x: result.x, y: 100, width: result.width, height: 200)
                XCTAssertTrue(screen.contains(frame))
                XCTAssertFalse(frame.intersects(pop))
                XCTAssertFalse(frame.intersects(orb))
                XCTAssertGreaterThanOrEqual(result.width, 164)
            }
        }
    }

    func testHeightIncludesChildrenBannerAndScrollLimit() {
        let child = AgentSession(id: "s", rawId: "s", source: .antigravity, title: "Side", status: .running,
                                 updatedAt: Date(), jumpTarget: .url("example://s"))
        var parent = child
        parent.sideChats = [child]
        XCTAssertEqual(PanelStyle.height(items: [parent], showBanner: false) - PanelStyle.height(items: [child], showBanner: false),
                       PanelStyle.sideHeight)
        XCTAssertEqual(PanelStyle.height(items: [], showBanner: true) - PanelStyle.height(items: [], showBanner: false),
                       PanelStyle.bannerHeight)
        XCTAssertEqual(PanelStyle.height(items: Array(repeating: parent, count: 18), showBanner: false), PanelStyle.maxHeight)
    }
}
