import Foundation
import XCTest
@testable import VMCore

final class ManagerTests: XCTestCase {
    func testTartInventoryReadsGuestStateWithoutInvokingTartCLI() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        _ = try makeTartMachine(home: home)
        let data = try JSONEncoder().encode(["tartHome": home.path])
        let configuration = try JSONDecoder().decode(Configuration.self, from: data)
        let commands = FixtureCommands(home: home.path, vmRunning: false, busy: false)
        let snapshot = await Manager(configuration: configuration, commands: commands).snapshot()
        let vm = try XCTUnwrap(snapshot.machines.first { $0.name == "test-mac" })
        XCTAssertEqual(vm.system, "macOS")
        XCTAssertEqual(vm.state, .stopped)
    }

    private func makeTartMachine(home: URL) throws -> URL {
        let vm = home.appendingPathComponent("vms/test-mac", isDirectory: true)
        try FileManager.default.createDirectory(at: vm, withIntermediateDirectories: true)
        let config = vm.appendingPathComponent("config.json")
        try Data(#"{"os":"darwin"}"#.utf8).write(to: config)
        for name in ["disk.img", "nvram.bin"] { try Data().write(to: vm.appendingPathComponent(name)) }
        return config
    }

    func testManagedVMReportsExitedLauncherBeforeTimingOut() async throws {
        try await expectFailedManagedStart(brieflyRunning: false)
    }

    func testManagedVMDoesNotTreatTransientRunningStateAsStarted() async throws {
        try await expectFailedManagedStart(brieflyRunning: true)
    }

    private func expectFailedManagedStart(brieflyRunning: Bool) async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let metadata = try makeTartMachine(home: home)
        let service = "gui/\(getuid())/local.vmbar-test"
        let data = try JSONSerialization.data(withJSONObject: [
            "tartHome": home.path,
            "machines": [["engine": "tart", "name": "test-mac", "launchdService": service]]
        ])
        let configuration = try JSONDecoder().decode(Configuration.self, from: data)
        let runner = ExitedLauncherCommands(metadata: brieflyRunning ? metadata : nil)
        let manager = Manager(configuration: configuration, commands: runner)
        let snapshot = await manager.snapshot()
        let vm = try XCTUnwrap(snapshot.machines.first { $0.name == "test-mac" })
        do {
            try await manager.start(.machine(vm))
            XCTFail("Expected the exited launcher to block startup")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("启动服务已退出"), error.localizedDescription)
        }
    }

    func testColdStartWithExistingBootPolicyDoesNotStartWholeVM() async throws {
        let (manager, runner, home) = try fixture(policy: "existing", vmRunning: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let snapshot = await manager.snapshot()
        let app = try XCTUnwrap(snapshot.services.first)
        XCTAssertEqual(app.state, .stopped)
        XCTAssertFalse(app.canStart)
        do {
            try await manager.start(.service(app))
            XCTFail("Expected cold start to require an on-demand host")
        } catch let error as ManagerError {
            XCTAssertTrue(error.localizedDescription.contains("整套服务"))
        }
        let mutations = await runner.mutations
        XCTAssertEqual(mutations, [])
    }

    func testOnDemandStartsOnlySelectedServiceAndItsDatabase() async throws {
        let (manager, runner, home) = try fixture(policy: "onDemand", vmRunning: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let snapshot = await manager.snapshot()
        let app = try XCTUnwrap(snapshot.services.first)
        XCTAssertTrue(app.canStart)
        try await manager.start(.service(app))
        let mutations = await runner.mutations
        XCTAssertEqual(mutations, ["start vm", "start db", "start app-a"])
        let after = await manager.snapshot()
        XCTAssertEqual(after.services.first?.state, .running)
        XCTAssertEqual(after.services.last?.state, .partial)
    }

    func testBusyProbePreventsVMStopAndLeavesContainersAlone() async throws {
        let (manager, runner, home) = try fixture(policy: "existing", vmRunning: true, busy: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let snapshot = await manager.snapshot()
        let machine = try XCTUnwrap(snapshot.machines.first { $0.name == "dev" })
        do {
            _ = try await manager.stopImpact(.machine(machine))
            XCTFail("Expected a busy VM to block stopping")
        } catch let error as ManagerError {
            XCTAssertTrue(error.localizedDescription.contains("正在运行的任务"))
        }
        let mutations = await runner.mutations
        XCTAssertEqual(mutations, [])
    }

    func testGroupStopKeepsSharedDatabaseAndOtherAppRunning() async throws {
        let (manager, runner, home) = try fixture(policy: "existing", vmRunning: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let before = await manager.snapshot()
        let target = try StopTarget.service(XCTUnwrap(before.services.first))
        let impact = try await manager.stopImpact(target)
        XCTAssertEqual(impact.affected, ["app-a"])
        try await manager.stop(target, accepting: impact)
        let mutations = await runner.mutations
        XCTAssertEqual(mutations, ["stop app-a"])
        let after = await manager.snapshot()
        XCTAssertEqual(after.services.last?.state, .running)
        XCTAssertEqual(after.services.first?.state, .partial)
        XCTAssertEqual(after.services.first?.canStop, false)
    }

    func testStopRechecksActiveWorkAfterConfirmation() async throws {
        let (manager, runner, home) = try fixture(policy: "existing", vmRunning: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let snapshot = await manager.snapshot()
        let target = try StopTarget.machine(XCTUnwrap(snapshot.machines.first { $0.name == "dev" }))
        let impact = try await manager.stopImpact(target)
        await runner.setBusy()
        do {
            try await manager.stop(target, accepting: impact)
            XCTFail("Expected a task detected after confirmation to block stopping")
        } catch let error as ManagerError {
            XCTAssertTrue(error.localizedDescription.contains("正在运行的任务"))
        }
        let mutations = await runner.mutations
        XCTAssertEqual(mutations, [])
    }

    func testOneIdleGroupProbeDoesNotCoverOtherGroupsOnVMShutdown() async throws {
        let (manager, _, home) = try fixture(policy: "existing", vmRunning: true, groupProbeOnly: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let snapshot = await manager.snapshot()
        let target = try StopTarget.machine(XCTUnwrap(snapshot.machines.first { $0.name == "dev" }))
        let impact = try await manager.stopImpact(target)
        XCTAssertEqual(impact.affected, ["A", "B"])
        XCTAssertTrue(impact.activityUnknown)
    }

    private func fixture(policy: String, vmRunning: Bool, busy: Bool = false, groupProbeOnly: Bool = false) throws
        -> (Manager, FixtureCommands, URL) {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let probe: [String: Any] = ["executable": "/fixture/probe", "arguments": []]
        var machine: [String: Any] = ["engine": "lima", "home": home.path, "name": "dev"]
        var groupA: [String: Any] = ["name": "A", "containers": ["db", "app-a"]]
        if groupProbeOnly { groupA["busyProbe"] = probe } else { machine["busyProbe"] = probe }
        let data = try JSONSerialization.data(withJSONObject: [
            "tartHome": home.path,
            "limaHomes": [home.path],
            "machines": [machine],
            "podman": [["home": home.path, "vm": "dev", "rootful": false, "bootPolicy": policy,
                        "groups": [groupA, ["name": "B", "containers": ["db", "app-b"]]]]]
        ])
        let configuration = try JSONDecoder().decode(Configuration.self, from: data)
        let runner = FixtureCommands(home: home.path, vmRunning: vmRunning, busy: busy)
        return (Manager(configuration: configuration, commands: runner), runner, home)
    }
}

private actor ExitedLauncherCommands: CommandRunning {
    private let metadata: URL?
    private var launcher: Process?

    init(metadata: URL?) {
        self.metadata = metadata
    }

    func run(_ command: Command) async throws -> Output {
        XCTAssertNotEqual(command.executable, "tart", "Inventory must not ask Tart to size the disk")
        guard command.executable == "/bin/launchctl" else { return Output() }
        guard let metadata else { return Output(stdout: Data("\(Int32.max)\n".utf8)) }

        // F_GETLK only sees locks held by another process.
        let child = Process()
        let signal = Pipe()
        child.standardOutput = signal
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-c", """
            import fcntl, sys, time
            with open(sys.argv[1], 'r+') as config:
                fcntl.lockf(config, fcntl.LOCK_EX)
                print('1', end='', flush=True)
                time.sleep(0.8)
            """, metadata.path]
        try child.run()
        guard try signal.fileHandleForReading.read(upToCount: 1) == Data("1".utf8) else {
            throw ManagerError.action("The fixture did not acquire the Tart lock")
        }
        launcher = child
        return Output(stdout: Data("\(child.processIdentifier)\n".utf8))
    }

    func launch(_ command: Command) async throws {
        XCTFail("Expected a managed VM to launch through launchd")
    }
}

private actor FixtureCommands: CommandRunning {
    let home: String
    var vmRunning: Bool
    var busy: Bool
    var running: Set<String>
    var mutations: [String] = []

    init(home: String, vmRunning: Bool, busy: Bool) {
        self.home = home
        self.vmRunning = vmRunning
        self.busy = busy
        running = vmRunning ? ["db", "app-a", "app-b"] : []
    }

    func setBusy() { busy = true }

    func run(_ command: Command) async throws -> Output {
        if command.executable == "tart" {
            XCTFail("Inventory must not ask Tart to size the disk")
            return text("[]")
        }
        if command.executable == "/fixture/probe" { return Output(status: busy ? 0 : 1) }
        let args = command.arguments
        if args.first == "list" {
            guard command.environment["LIMA_HOME"] == home else { return text("") }
            let status = vmRunning ? "Running" : "Stopped"
            return text("{\"name\":\"dev\",\"status\":\"\(status)\"}\n")
        }
        if args.first == "start" {
            vmRunning = true
            mutations.append("start vm")
            return text("")
        }
        if args.first == "stop" {
            vmRunning = false
            mutations.append("stop vm")
            return text("")
        }
        guard let index = args.firstIndex(of: "podman") else { return Output(status: 1) }
        let tail = Array(args.dropFirst(index + 1))
        if tail.first == "ps" {
            let entries = ["db", "app-a", "app-b"].map { name in
                ["Names": [name], "State": running.contains(name) ? "running" : "exited"] as [String: Any]
            }
            return Output(stdout: try JSONSerialization.data(withJSONObject: entries))
        }
        guard let name = tail.last else { return Output(status: 1) }
        switch tail.first {
        case "start":
            running.insert(name)
            mutations.append("start \(name)")
        case "kill":
            running.remove(name)
            mutations.append("stop \(name)")
        case "inspect":
            return tail.contains("{{.Config.StopSignal}}") ? text("SIGTERM") : text("running healthy")
        default: return Output(status: 1)
        }
        return text("")
    }

    func launch(_ command: Command) async throws {
        XCTFail("Unexpected launch \(command.executable)")
    }

    private func text(_ string: String) -> Output {
        Output(stdout: Data(string.utf8))
    }
}
