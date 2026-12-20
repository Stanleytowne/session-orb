import Foundation
import XCTest
@testable import SessionOrb

final class SideChatTests: XCTestCase {
    // Mirrors the AX structure of Antigravity 2.42.0. These are made-up titles.
    private let target = AntigravitySideQuestion(id: "child", title: "Palette", parentId: "main", parentTitle: "Design")
    private typealias Node = AntigravitySidePanel.Node
    private func snapshot(_ additions: [Node] = [], parent: String = "Design") -> AntigravitySidePanel {
        let roots = [
            Node(parent: nil, role: "AXWindow", label: ""),
            Node(parent: 0, role: "AXGroup", label: "Breadcrumb"),
            Node(parent: 1, role: "AXButton", label: "Conversation: \(parent)"),
            Node(parent: 0, role: "AXButton", label: "Toggle Side Panel", inToolbar: true),
            Node(parent: 0, role: "AXGroup", label: "")
        ]
        return AntigravitySidePanel(nodes: roots + additions, target: target)
    }
    private var strip: [Node] {
        [Node(parent: 4, role: "AXGroup", label: ""),
         Node(parent: 4, role: "AXButton", label: "New Tab", inToolbar: true)]
    }
    private var tab: [Node] {
        strip + [
            Node(parent: 5, role: "AXButton", label: "Palette"),
            Node(parent: 5, role: "AXButton", label: "Close Palette")
        ]
    }
    private var confirmed: [Node] {
        tab + [
            Node(parent: 4, role: "AXGroup", label: "Side Question"),
            Node(parent: 9, role: "AXGroup", label: "Side Question header"),
            Node(parent: 10, role: "AXGroup", label: "Side Question: Palette"),
            Node(parent: 11, role: "AXButton", label: "Edit side question title: Palette")
        ]
    }
    private var picker: [Node] {
        strip + [
            Node(parent: 4, role: "AXGroup", label: ""),
            Node(parent: 7, role: "AXTextField", label: "Search for content to open"),
            Node(parent: 7, role: "AXButton", label: "Side Question"),
            Node(parent: 7, role: "AXGroup", label: "Side Questions 2"),
            Node(parent: 7, role: "AXButton", label: "Palette Delete side question: Palette"),
            Node(parent: 11, role: "AXStaticText", label: "Palette"),
            Node(parent: 11, role: "AXButton", label: "Delete side question: Palette")
        ]
    }

    func testClosedTabIsRecoveredFromPlusOnlyOnceThenConfirmed() {
        var navigation = SideChatNavigation()
        XCTAssertEqual(navigation.next(snapshot(strip), elapsed: 0), .press(.plus, 6))
        XCTAssertEqual(navigation.next(snapshot(strip), elapsed: 0.25), .wait)
        XCTAssertEqual(navigation.next(snapshot(picker), elapsed: 0.4), .press(.history, 11))
        XCTAssertEqual(navigation.next(snapshot(picker), elapsed: 0.65), .wait)
        XCTAssertEqual(navigation.next(snapshot(tab), elapsed: 0.8), .wait)
        XCTAssertEqual(navigation.next(snapshot(confirmed), elapsed: 1), .opened)
    }

    func testHiddenPanelAndDelayedOpenDoNotRepeatedlyToggle() {
        var navigation = SideChatNavigation()
        XCTAssertEqual(navigation.next(snapshot(), elapsed: 0), .wait)
        XCTAssertEqual(navigation.next(snapshot(), elapsed: 0.3), .press(.panel, 3))
        XCTAssertEqual(navigation.next(snapshot(), elapsed: 0.6), .wait)
        XCTAssertEqual(navigation.next(snapshot(strip), elapsed: 0.8), .press(.plus, 6))
        XCTAssertEqual(navigation.next(snapshot(picker), elapsed: 1.2), .press(.history, 11))
        XCTAssertEqual(navigation.next(snapshot(confirmed), elapsed: 1.5), .opened)
    }

    func testVisibleTabUsesTabFirstAndDoesNotAssumeSuccess() {
        var navigation = SideChatNavigation()
        XCTAssertEqual(navigation.next(snapshot(tab), elapsed: 0), .press(.tab, 7))
        XCTAssertEqual(navigation.next(snapshot(tab), elapsed: 0.1), .wait)
        XCTAssertEqual(navigation.next(snapshot(confirmed), elapsed: 0.15), .opened)
        var other = SideChatNavigation()
        XCTAssertEqual(other.next(snapshot(tab), elapsed: 0), .press(.tab, 7))
        XCTAssertEqual(other.next(snapshot(tab), elapsed: 0.5), .press(.plus, 6))
    }

    func testOverviewOpensOuterRowWithoutTouchingPlusOrDelete() {
        var nodes = picker
        nodes[2] = Node(parent: 4, role: "AXGroup", label: "Overview")
        nodes[3] = Node(parent: 7, role: "AXButton", label: "Files")
        nodes[5] = Node(parent: 7, role: "AXButton", label: "Side Questions 2")
        nodes[6] = Node(parent: 7, role: "AXButton", label: "Palette Open Delete side question: Palette")
        var navigation = SideChatNavigation()
        XCTAssertEqual(navigation.next(snapshot(nodes), elapsed: 0), .press(.history, 11))
        XCTAssertEqual(navigation.next(snapshot(confirmed), elapsed: 0.3), .opened)
    }

    func testTranscriptNewChatAndUnrelatedButtonsCannotMatch() {
        let panel = snapshot([
            Node(parent: 0, role: "AXStaticText", label: "Palette"),
            Node(parent: 0, role: "AXButton", label: "New Tab"),
            Node(parent: 0, role: "AXButton", label: "+", inToolbar: true),
            Node(parent: 0, role: "AXButton", label: "Side Question", inToolbar: true),
            Node(parent: 0, role: "AXButton", label: "Delete side question: Palette"),
            Node(parent: 0, role: "AXButton", label: "Edit side question title: Palette"),
            Node(parent: 0, role: "AXGroup", label: "Side Question: Palette"),
            Node(parent: 0, role: "AXButton", label: "Palette")
        ])
        XCTAssertNil(panel.tab)
        XCTAssertNil(panel.historyRow)
        XCTAssertNil(panel.newTab)
        XCTAssertFalse(panel.active)
        var navigation = SideChatNavigation()
        XCTAssertEqual(navigation.next(snapshot(Array(picker.dropLast(3))), elapsed: 0.5), .wait)
    }

    func testWrongParentCannotJumpAndParentChangeStopsNavigation() {
        var navigation = SideChatNavigation()
        XCTAssertEqual(navigation.next(snapshot(confirmed, parent: "Different"), elapsed: 0), .wait)
        XCTAssertEqual(navigation.next(snapshot(strip), elapsed: 0.3), .press(.plus, 6))
        XCTAssertEqual(navigation.next(snapshot(picker, parent: "Different"), elapsed: 0.6), .stop)
    }

    func testAmbiguousTitlesStopUnlessThereIsAnExactIdentifier() {
        var nodes = picker + [
            Node(parent: 7, role: "AXButton", label: "Palette Delete side question: Palette"),
            Node(parent: 14, role: "AXButton", label: "Delete side question: Palette")
        ]
        var navigation = SideChatNavigation()
        XCTAssertEqual(navigation.next(snapshot(nodes), elapsed: 0), .stop)
        nodes[9].identifier = "other"
        nodes[6].identifier = "child"
        XCTAssertEqual(navigation.next(snapshot(nodes), elapsed: 0.25), .press(.history, 11))
    }

    func testNewTabSearchIsNeverFilledWithAConversationTitle() {
        for label in ["Search for content to open", "Search or enter a URL", "搜索或输入网址"] {
            XCTAssertFalse(AXSidebarNavigator.canFillSearchField(role: "AXTextField", subrole: "AXSearchField",
                                                                  labels: [label], value: ""))
        }
    }

    func testConversationPickerMayFocusItsFirstResultInsteadOfItsInput() {
        func canFill(_ label: String, list: Bool, value: String? = "", role: String = "AXComboBox") -> Bool {
            AXSidebarNavigator.canFillSearchField(role: role, subrole: nil, labels: [label], value: value,
                                                  focused: false, conversationList: list)
        }
        XCTAssertTrue(canFill("Search for conversations...", list: true))
        XCTAssertTrue(canFill("搜索对话…", list: true))
        XCTAssertFalse(canFill("Search for conversations...", list: false))
        XCTAssertFalse(canFill("Search for conversations...", list: true, value: nil))
        XCTAssertFalse(canFill("Search for conversations...", list: true, value: "user query"))
        XCTAssertFalse(canFill("Search for conversations...", list: true, role: "AXTextArea"))
        XCTAssertFalse(canFill("Search for content to open", list: true))
        XCTAssertFalse(canFill("Search", list: true))
    }

    func testClientAddressCanVerifyIDsButCannotProveThePanelIsVisible() throws {
        let ids = TestFiles()
        let target = AntigravitySideQuestion(id: ids.thread, title: "Palette", parentId: ids.launch, parentTitle: "Design")
        func address(_ host: String, _ parent: String, _ side: String) throws -> AntigravitySidePanel.Location? {
            let url = try XCTUnwrap(URL(string: "http://\(host):8080/c/\(parent)?project=demo&tab=side_question__\(side)"))
            return AntigravitySidePanel.Location(url)
        }
        let route = try XCTUnwrap(address("127.0.0.1", ids.launch, ids.thread))
        XCTAssertNil(try address("example.com", ids.launch, ids.thread))
        XCTAssertNil(try address("127.0.0.1", "invalid", ids.thread))
        let hidden = AntigravitySidePanel(nodes: [], target: target, location: route)
        XCTAssertTrue(hidden.parentMatches)
        XCTAssertFalse(hidden.active)
        let visible = [
            Node(parent: nil, role: "AXGroup", label: "Side Question header"),
            Node(parent: 0, role: "AXGroup", label: ""),
            Node(parent: 1, role: "AXButton", label: "Edit side question title: Palette")
        ]
        XCTAssertTrue(AntigravitySidePanel(nodes: visible, target: target, location: route).active)
        let other = try address("localhost", ids.launch, ids.launch)
        XCTAssertFalse(AntigravitySidePanel(nodes: visible, target: target, location: other).active)
        let otherParent = try address("127.0.0.1", ids.thread, ids.thread)
        XCTAssertFalse(AntigravitySidePanel(nodes: visible, target: target, location: otherParent).parentMatches)
    }

    func testChineseControlsAndWhitespaceMatchTheSameChat() {
        let nodes = [
            Node(parent: nil, role: "AXWindow", label: ""),
            Node(parent: 0, role: "AXGroup", label: "面包屑导航"),
            Node(parent: 1, role: "AXButton", label: "对话： Design "),
            Node(parent: 0, role: "AXButton", label: "切换侧边面板", inToolbar: true),
            Node(parent: 0, role: "AXGroup", label: ""),
            Node(parent: 4, role: "AXButton", label: "新建标签页", inToolbar: true),
            Node(parent: 4, role: "AXGroup", label: "子会话（1）"),
            Node(parent: 4, role: "AXButton", label: "Palette"),
            Node(parent: 7, role: "AXButton", label: "删除子会话： Palette")
        ]
        let panel = AntigravitySidePanel(nodes: nodes, target: target)
        XCTAssertTrue(panel.parentMatches)
        XCTAssertEqual(panel.newTab, 5)
        XCTAssertEqual(panel.showPanel, 3)
        XCTAssertEqual(panel.historyRow, 7)
    }

    func testInterruptedSnapshotWaitsButNeverActsOnASubstituteParent() {
        var navigation = SideChatNavigation()
        XCTAssertEqual(navigation.next(snapshot(strip), elapsed: 0), .press(.plus, 6))
        let missing = AntigravitySidePanel(nodes: [], target: target)
        XCTAssertEqual(navigation.next(missing, elapsed: 0.1), .wait)
        XCTAssertEqual(navigation.next(snapshot(confirmed, parent: "Other"), elapsed: 0.2), .stop)
    }

    func testExistingPickerWorksEvenWhenHeadingHasNoAccessibleName() {
        var withoutHeading = picker
        withoutHeading[5] = Node(parent: 7, role: "AXStaticText", label: "")
        var navigation = SideChatNavigation()
        XCTAssertEqual(navigation.next(snapshot(withoutHeading), elapsed: 0), .press(.history, 11))
    }

    func testNestedActionWrapperStillSelectsOnlyTheMatchingRow() {
        var wrapped = Array(picker.dropLast()) + [
            Node(parent: 11, role: "AXGroup", label: ""),
            Node(parent: 13, role: "AXButton", label: "Delete side question: Palette")
        ]
        XCTAssertEqual(snapshot(wrapped).historyRow, 11)
        wrapped[6] = Node(parent: 7, role: "AXButton", label: "Side Question")
        XCTAssertNil(snapshot(wrapped).historyRow)
    }

    func testElectronWrapsTabStripSearchAndRowsInSeparateGroups() {
        // The native AX tree includes layout groups that UI inspectors fold.
        let chooser = strip + [
            Node(parent: 5, role: "AXGroup", label: ""),
            Node(parent: 7, role: "AXButton", label: "Other"),
            Node(parent: 7, role: "AXButton", label: "Close Other"),
            Node(parent: 4, role: "AXGroup", label: ""),
            Node(parent: 10, role: "AXGroup", label: ""),
            Node(parent: 10, role: "AXGroup", label: ""),
            Node(parent: 11, role: "AXTextField", label: "Search for content to open"),
            Node(parent: 12, role: "AXButton", label: "Side Question"),
            Node(parent: 12, role: "AXButton", label: "Palette Delete side question: Palette"),
            Node(parent: 15, role: "AXGroup", label: ""),
            Node(parent: 16, role: "AXButton", label: "Delete side question: Palette")
        ]
        var navigation = SideChatNavigation()
        XCTAssertEqual(navigation.next(snapshot(chooser), elapsed: 0), .press(.history, 15))
        var opened = Array(chooser.prefix(5))
        opened.append(Node(parent: 7, role: "AXButton", label: "Palette"))
        opened.append(Node(parent: 7, role: "AXGroup", label: ""))
        opened.append(Node(parent: 11, role: "AXButton", label: "Close Palette"))
        XCTAssertEqual(snapshot(opened).tab, 10)
    }
}
