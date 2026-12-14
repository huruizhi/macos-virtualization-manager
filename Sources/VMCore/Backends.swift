import Foundation
import Darwin

struct Backends: Sendable {
    let configuration: Configuration
    let commands: any CommandRunning

    private struct TartDetails: Decodable {
        let OS: String
    }

    func tartMachines() async throws -> [Machine] {
        let home = configuration.tartDirectory
        let listing = try await checked(tart(["list", "--source", "local", "--format", "json"]))
        let entries = try JSONDecoder().decode([Inventory.TartEntry].self, from: listing)
        var systems: [String: String] = [:]
        for entry in entries {
            guard Self.validName(entry.name) else { continue }
            if let data = try? await checked(tart(["get", "--format", "json", "--", entry.name])),
               let details = try? JSONDecoder().decode(TartDetails.self, from: data) {
                systems[entry.name] = details.OS
            }
        }
        return try Inventory.tart(listing, home: home, systems: systems)
    }

    func limaMachines(home: String) async throws -> [Machine] {
        guard FileManager.default.fileExists(atPath: home) else {
            if home == Configuration.path("~/.lima") { return [] }
            throw ManagerError.action("Lima 目录不可用 \(home)")
        }
        let listing = try await checked(lima(["list", "--json"], home: home))
        return try Inventory.lima(listing, home: home)
    }

    func machine(matching machine: Machine) async throws -> Machine {
        let rows: [Machine]
        switch machine.engine {
        case .tart:
            let listing = try await checked(tart(["list", "--source", "local", "--format", "json"]))
            rows = try Inventory.tart(listing, home: machine.home, systems: [:])
        case .lima:
            rows = try await limaMachines(home: machine.home)
        }
        guard let found = rows.first(where: { $0.id == machine.id }) else {
            throw ManagerError.action("找不到 \(machine.name)，请刷新列表")
        }
        return found
    }

    func start(_ machine: Machine) async throws {
        try Self.validateName(machine.name)
        let current = try await self.machine(matching: machine)
        if current.state == .running { return }
        guard current.state == .stopped || (machine.engine == .tart && current.state == .suspended) else {
            throw ManagerError.action("\(machine.name) 当前无法启动")
        }
        var launcherPID: pid_t?
        if let service = configuration.profile(for: machine)?.launchdService {
            try Self.validateLaunchdService(service)
            let output = try await checked(Command(executable: "/bin/launchctl", arguments: ["kickstart", "-p", service]))
            launcherPID = pid_t(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            switch machine.engine {
            case .tart:
                try await commands.launch(tart(["run", "--no-graphics", "--", machine.name]))
            case .lima:
                _ = try await checked(lima(["start", "--tty=false", "--timeout=110s", "--", machine.name],
                                           home: machine.home, timeout: 120))
            }
        }
        try await waitForMachine(machine, state: .running, seconds: 60, launcherPID: launcherPID)
    }

    func stop(_ machine: Machine) async throws {
        try Self.validateName(machine.name)
        let current = try await self.machine(matching: machine)
        if current.state == .stopped { return }
        guard current.state == .running else { throw ManagerError.action("\(machine.name) 当前无法停止") }

        switch machine.engine {
        case .tart:
            if let service = configuration.profile(for: machine)?.launchdService {
                try Self.validateLaunchdService(service)
                _ = try await checked(Command(executable: "/bin/launchctl", arguments: ["kill", "SIGINT", service]))
            } else {
                // Tart sends SIGINT first and only forces a stop after its own timeout.
                // Reap the stop helper much earlier than its force deadline.
                _ = try await checked(tart(["stop", "--timeout", "3600", "--", machine.name], timeout: 45))
            }
        case .lima:
            _ = try await checked(lima(["stop", "--tty=false", "--", machine.name], home: machine.home, timeout: 100))
        }
        try await waitForMachine(machine, state: .stopped, seconds: 45)
    }

    private func waitForMachine(_ machine: Machine, state: ResourceState, seconds: TimeInterval,
                                launcherPID: pid_t? = nil) async throws {
        var runningSince: TimeInterval?
        try await wait(seconds, message: "\(machine.name) 等待状态更新超时") {
            let matches = try await self.machine(matching: machine).state == state
            guard let launcherPID, launcherPID > 0 else { return matches }
            if kill(launcherPID, 0) == -1, errno == ESRCH {
                throw ManagerError.action("启动服务已退出，虚拟机仍未运行。请检查启动服务日志。")
            }
            guard matches else {
                runningSince = nil
                return false
            }
            // Tart's running state can appear as soon as the launcher holds the VM lock.
            // Wait through the initial device setup so an immediate exit is reported as a failure.
            let now = ProcessInfo.processInfo.systemUptime
            let firstSeen = runningSince ?? now
            runningSince = firstSeen
            return now - firstSeen >= 2
        }
    }

    private struct PodmanEntry: Decodable {
        let Names: [String]
        let State: String
    }

    func containers(in machine: Machine, host: Configuration.PodmanHost) async throws -> [Container] {
        let data = try await podman(["ps", "--all", "--format", "json"], in: machine, host: host)
        let entries = try JSONDecoder().decode([PodmanEntry]?.self, from: data) ?? []
        return entries.compactMap { entry in
            guard let name = entry.Names.first else { return nil }
            let state: ResourceState
            switch entry.State.lowercased() {
            case "running": state = .running
            case "created", "initialized", "stopped", "exited", "configured": state = .stopped
            case "paused": state = .suspended
            case "stopping", "removing": state = .stopping
            default: state = .unavailable
            }
            return Container(name: name, state: state)
        }
    }

    func startContainer(_ name: String, in machine: Machine, host: Configuration.PodmanHost) async throws {
        try Self.validateName(name)
        _ = try await podman(["start", "--", name], in: machine, host: host)
        try await waitUntilReady(name, in: machine, host: host)
    }

    func waitUntilReady(_ name: String, in machine: Machine, host: Configuration.PodmanHost) async throws {
        try Self.validateName(name)
        try await wait(host.readyTimeout ?? 90, message: "\(name) 未在规定时间内就绪") {
            let format = #"{{.State.Status}} {{if .Config.Healthcheck}}{{if and .Config.Healthcheck.Test (ne (index .Config.Healthcheck.Test 0) "NONE")}}{{if .State.Health}}{{.State.Health.Status}}{{end}}{{end}}{{end}}"#
            let data = try await podman(["inspect", "--format", format, "--", name], in: machine, host: host)
            let status = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if status.hasPrefix("exited") || status.hasPrefix("stopped") {
                throw ManagerError.action("\(name) 启动后已退出，请检查服务日志")
            }
            return status == "running" || status == "running healthy"
        }
    }

    func stopContainer(_ name: String, in machine: Machine, host: Configuration.PodmanHost) async throws {
        try Self.validateName(name)
        let data = try await podman(["inspect", "--format", "{{.Config.StopSignal}}", "--", name],
                                    in: machine, host: host)
        let signal = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let graceful = signal.isEmpty || signal == "0" || signal == "<no value>" ? "TERM" : signal
        guard ["TERM", "INT", "QUIT", "USR1", "USR2", "HUP", "15", "2", "3", "10", "12", "1"]
            .contains(graceful.replacingOccurrences(of: "SIG", with: "")) else {
            throw ManagerError.action("\(name) 的停止信号 \(graceful) 需要手动处理")
        }
        _ = try await podman(["kill", "--signal", graceful, "--", name], in: machine, host: host)
        try await wait(host.readyTimeout ?? 90, message: "\(name) 尚未退出，请检查服务状态") {
            try await containers(in: machine, host: host).first(where: { $0.name == name })?.state == .stopped
        }
    }

    private func podman(_ args: [String], in machine: Machine, host: Configuration.PodmanHost) async throws -> Data {
        try Self.validateName(machine.name)
        let executable = host.rootful ? ["sudo", "-n", "podman"] : ["podman"]
        return try await checked(lima(["shell", machine.name, "--"] + executable + args,
                                      home: machine.home, timeout: 20))
    }

    private func tart(_ args: [String], timeout: TimeInterval = 12) -> Command {
        Command(executable: "tart", arguments: args,
                environment: ["TART_HOME": configuration.tartDirectory], timeout: timeout)
    }

    private func lima(_ args: [String], home: String, timeout: TimeInterval = 12) -> Command {
        Command(executable: "limactl", arguments: args, environment: ["LIMA_HOME": home], timeout: timeout)
    }

    private func checked(_ command: Command) async throws -> Data {
        try await commands.run(command).checked(command)
    }

    private func wait(_ seconds: TimeInterval, message: String, until condition: () async throws -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        repeat {
            if try await condition() { return }
            try await Task.sleep(nanoseconds: 500_000_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw ManagerError.action(message)
    }

    private static func validName(_ name: String) -> Bool {
        name.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]*$"#, options: .regularExpression) != nil
    }

    static func validateName(_ name: String) throws {
        guard validName(name) else { throw ManagerError.action("不支持的实例或容器名称 \(name)") }
    }

    private static func validateLaunchdService(_ service: String) throws {
        let prefix = "gui/\(getuid())/"
        guard service.hasPrefix(prefix), validName(String(service.dropFirst(prefix.count))) else {
            throw ManagerError.action("启动服务必须属于当前登录用户")
        }
    }
}
