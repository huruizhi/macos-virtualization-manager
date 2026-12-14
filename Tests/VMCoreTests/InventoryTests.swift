import Foundation
import XCTest
@testable import VMCore

final class InventoryTests: XCTestCase {
    func testTartKeepsSuspendedSeparateAndShowsGuestSystem() throws {
        let data = Data(#"[{"Name":"mac","State":"suspended","Running":false},{"Name":"linux","State":"running","Running":true}]"#.utf8)
        let machines = try Inventory.tart(data, home: "/tart", systems: ["mac": "darwin", "linux": "linux"])
        XCTAssertEqual(machines.map(\.system), ["macOS", "Linux"])
        XCTAssertEqual(machines.map(\.state), [.suspended, .running])
    }

    func testSameNameInTwoLimaHomesHasDistinctIdentity() throws {
        let data = Data(#"{"name":"dev","status":"Stopped","dir":"/somewhere/dev"}"#.utf8)
        let local = try Inventory.lima(data, home: "/internal")
        let external = try Inventory.lima(data, home: "/external")
        XCTAssertEqual(local.map(\.state), [.stopped])
        XCTAssertNotEqual(local.first?.id, external.first?.id)
    }
}
