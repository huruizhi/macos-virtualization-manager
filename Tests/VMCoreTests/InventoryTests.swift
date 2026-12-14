import Foundation
import XCTest
@testable import VMCore

final class InventoryTests: XCTestCase {
    func testTartKeepsSuspendedSeparateAndShowsGuestSystem() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let mac = home.appendingPathComponent("vms/mac", isDirectory: true)
        let linux = home.appendingPathComponent("vms/linux", isDirectory: true)
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: linux, withIntermediateDirectories: true)
        try Data(#"{"os":"darwin"}"#.utf8).write(to: mac.appendingPathComponent("config.json"))
        for name in ["disk.img", "nvram.bin", "state.vzvmsave"] { try Data().write(to: mac.appendingPathComponent(name)) }
        try Data(#"{"os":"linux"}"#.utf8).write(to: linux.appendingPathComponent("config.json"))
        for name in ["overlay.asif", "manifest.json", "nvram.bin"] { try Data().write(to: linux.appendingPathComponent(name)) }
        let machines = try Inventory.tart(home: home.path).sorted { $0.name < $1.name }
        XCTAssertEqual(machines.map(\.system), ["Linux", "macOS"])
        XCTAssertEqual(machines.map(\.state), [.stopped, .suspended])
    }

    func testSameNameInTwoLimaHomesHasDistinctIdentity() throws {
        let data = Data(#"{"name":"dev","status":"Stopped","dir":"/somewhere/dev"}"#.utf8)
        let local = try Inventory.lima(data, home: "/internal")
        let external = try Inventory.lima(data, home: "/external")
        XCTAssertEqual(local.map(\.state), [.stopped])
        XCTAssertNotEqual(local.first?.id, external.first?.id)
    }
}
