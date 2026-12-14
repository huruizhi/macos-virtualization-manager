import XCTest
@testable import VMCore

final class ServiceTests: XCTestCase {
    func testWholeMachineStopOrdersSharedDatabaseAfterBothApps() throws {
        let groups = [["db", "app-a"], ["db", "app-b"]]
        let order = try ServiceOrder.starting(groups)
        XCTAssertEqual(order, ["db", "app-a", "app-b"])
        XCTAssertEqual(Array(order.reversed()), ["app-b", "app-a", "db"])
    }

    func testConflictingOrdersAreRejected() {
        XCTAssertThrowsError(try ServiceOrder.starting([["a", "b"], ["b", "a"]]))
    }

    func testStoppingOneGroupKeepsDatabaseNeededByAnother() {
        XCTAssertEqual(
            ServiceOrder.stopping(["db", "app-a"], others: [["db", "app-b"]],
                                 active: ["db", "app-a", "app-b"]),
            ["app-a"]
        )
    }
}
