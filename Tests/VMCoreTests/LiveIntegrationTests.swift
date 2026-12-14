import Foundation
import XCTest
import VMCore

final class LiveIntegrationTests: XCTestCase {
    func testDisposableLimaStartAndGracefulStopThroughManager() async throws {
        guard let path = ProcessInfo.processInfo.environment["VMBAR_TEST_LIMA_HOME"],
              URL(fileURLWithPath: path).lastPathComponent.hasPrefix("vmbar.") else {
            throw XCTSkip("Requires an isolated vmbar-integration fixture")
        }
        let data = try JSONEncoder().encode(["limaHomes": [path]])
        let configuration = try JSONDecoder().decode(Configuration.self, from: data)
        let manager = Manager(configuration: configuration)
        let first = await manager.snapshot()
        let machine = try XCTUnwrap(first.machines.first { $0.name == "vmbar-integration" && $0.home == path })
        XCTAssertEqual(machine.state, .stopped)
        try await manager.start(.machine(machine))
        let running = await manager.snapshot()
        let runningMachine = try XCTUnwrap(running.machines.first { $0.id == machine.id })
        XCTAssertEqual(runningMachine.state, .running)
        let impact = try await manager.stopImpact(.machine(runningMachine))
        try await manager.stop(.machine(runningMachine), accepting: impact)
        let stopped = await manager.snapshot()
        XCTAssertEqual(stopped.machines.first { $0.id == machine.id }?.state, .stopped)
    }

    func testReadsConfiguredRealInventory() async throws {
        guard ProcessInfo.processInfo.environment["VMBAR_TEST_LOCAL_INVENTORY"] == "1" else {
            throw XCTSkip("Enable to read the user's local inventory")
        }
        let snapshot = await Manager(configuration: try Configuration.load()).snapshot()
        XCTAssertTrue(snapshot.notices.isEmpty, snapshot.notices.joined(separator: "\n"))
        XCTAssertTrue(snapshot.machines.contains { $0.engine == .tart && $0.system == "macOS" })
        XCTAssertTrue(snapshot.machines.contains { $0.engine == .lima && $0.system == "Linux" })
        XCTAssertTrue(snapshot.services.contains { !$0.containers.isEmpty })
        print("Live inventory: \(snapshot.machines.count) VMs, \(snapshot.services.count) service groups, " +
              "\(snapshot.services.flatMap(\.containers).count) containers")
    }

    func testDisposablePodmanAppsPreserveSharedDependency() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let prefix = environment["VMBAR_TEST_PODMAN_PREFIX"], prefix.hasPrefix("vmbar-test-"),
              let home = environment["VMBAR_TEST_PODMAN_HOME"],
              let vm = environment["VMBAR_TEST_PODMAN_VM"] else {
            throw XCTSkip("Requires three disposable Podman test containers")
        }
        let database = prefix + "-db"
        let appA = prefix + "-a"
        let appB = prefix + "-b"
        let groups = [
            ["name": "Fixture A", "containers": [database, appA]],
            ["name": "Fixture B", "containers": [database, appB]],
        ]
        let json = try JSONSerialization.data(withJSONObject: [
            "podman": [["home": home, "vm": vm, "rootful": true, "bootPolicy": "existing", "readyTimeout": 10, "groups": groups]]
        ])
        let manager = Manager(configuration: try JSONDecoder().decode(Configuration.self, from: json))
        let first = await manager.snapshot()
        let a = try XCTUnwrap(first.services.first { $0.name == "Fixture A" && $0.state == .stopped })
        let b = try XCTUnwrap(first.services.first { $0.name == "Fixture B" && $0.state == .stopped })
        try await manager.start(.service(a))
        try await manager.start(.service(b))
        let impactA = try await manager.stopImpact(.service(a))
        XCTAssertEqual(impactA.affected, [appA])
        try await manager.stop(.service(a), accepting: impactA)
        let running = await manager.snapshot()
        XCTAssertEqual(running.services.first { $0.id == b.id }?.state, .running)
        XCTAssertEqual(running.services.first { $0.id == a.id }?.canStop, false)
        let impactB = try await manager.stopImpact(.service(b))
        XCTAssertEqual(impactB.affected, [appB, database])
        try await manager.stop(.service(b), accepting: impactB)
        let stopped = await manager.snapshot()
        XCTAssertEqual(stopped.services.first { $0.id == a.id }?.state, .stopped)
        XCTAssertEqual(stopped.services.first { $0.id == b.id }?.state, .stopped)
    }
}
