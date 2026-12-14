import Foundation

public struct Snapshot: Sendable {
    public var machines: [Machine] = []
    public var services: [Service] = []
    public var notices: [String] = []
    public init() {}
}

public struct StopImpact: Equatable, Sendable {
    public let affected: [String]
    public let activityUnknown: Bool
    public var needsConfirmation: Bool { activityUnknown || !affected.isEmpty }
}

public enum StopTarget: Equatable, Sendable {
    case machine(Machine)
    case service(Service)

    public var name: String {
        switch self {
        case .machine(let machine): return machine.name
        case .service(let service): return service.name
        }
    }
}

public actor Manager {
    private let configuration: Configuration
    private let backends: Backends
    private var busyMachines = Set<String>()

    public init(configuration: Configuration) {
        self.init(configuration: configuration, commands: SystemCommands())
    }

    init(configuration: Configuration, commands: any CommandRunning) {
        self.configuration = configuration
        backends = Backends(configuration: configuration, commands: commands)
    }

    public func snapshot() async -> Snapshot {
        var result = Snapshot()
        do { result.machines = try await backends.tartMachines() }
        catch { result.notices.append("Tart · \(error.localizedDescription)") }

        for home in configuration.limaDirectories {
            do { result.machines += try await backends.limaMachines(home: home) }
            catch {
                let directory = URL(fileURLWithPath: home).lastPathComponent
                result.notices.append("Lima · \(directory) · \(error.localizedDescription)")
                if home.hasPrefix("/Volumes/") {
                    result.notices.append("请确认外置磁盘已挂载。如果 macOS 询问访问权限，允许后再刷新。")
                }
            }
        }

        for host in configuration.podman {
            let home = configuration.limaDirectory(host.home)
            let machine = result.machines.first { $0.engine == .lima && $0.home == home && $0.name == host.vm }
                ?? Machine(engine: .lima, home: home, name: host.vm, system: "Linux", state: .unavailable)
            if !result.machines.contains(where: { $0.id == machine.id }) {
                result.machines.append(machine)
            }

            do {
                let containers = machine.state == .running ? try await backends.containers(in: machine, host: host) : []
                result.services += services(in: machine, host: host, containers: containers)
            } catch {
                result.notices.append("Podman · \(machine.name) · \(error.localizedDescription)")
                result.services += services(in: machine, host: host, containers: [], inventoryFailed: true)
            }
        }

        result.machines.sort { ($0.engine == .tart ? 0 : 1, $0.name, $0.home) <
            ($1.engine == .tart ? 0 : 1, $1.name, $1.home) }
        return result
    }

    private func services(in machine: Machine, host: Configuration.PodmanHost,
                          containers: [Container], inventoryFailed: Bool = false) -> [Service] {
        let indexed = Dictionary(containers.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let active = Set(containers.filter { $0.state == .running }.map(\.name))
        let rows = host.groups.map { group -> Service in
            let members = group.containers.map { name in
                indexed[name] ?? Container(name: name, state: machine.state == .stopped ? .stopped : .unavailable)
            }
            let state: ResourceState
            if members.isEmpty || members.contains(where: { $0.state == .unavailable }) { state = .unavailable }
            else if members.allSatisfy({ $0.state == .running }) { state = .running }
            else if members.allSatisfy({ $0.state == .stopped }) { state = .stopped }
            else { state = .partial }

            let bootBlocked = machine.state == .stopped && host.bootPolicy == .existing
            let message = bootBlocked ? "此虚拟机开机会启动整套服务，请从虚拟机行启动。" : nil
            let canStart = !inventoryFailed && (machine.state == .running || machine.state == .stopped)
                && !bootBlocked && (state == .stopped || state == .partial)
            let others = host.groups.filter { $0.name != group.name }.map(\.containers)
            let stoppable = (try? ServiceOrder.stopping(group.containers, others: others, active: active)) ?? []
            let canStop = machine.state == .running && !stoppable.isEmpty
            return Service(machine: machine, name: group.name, containers: members, state: state,
                           message: message, canStart: canStart, canStop: canStop)
        }

        let managed = Set(host.groups.flatMap(\.containers))
        let remaining = containers.filter { !managed.contains($0.name) }.sorted { $0.name < $1.name }
        guard !remaining.isEmpty else { return rows }
        let otherState: ResourceState = remaining.allSatisfy { $0.state == .stopped } ? .stopped :
            (remaining.allSatisfy { $0.state == .running } ? .running : .partial)
        return rows + [Service(machine: machine, name: "其他容器", containers: remaining, state: otherState,
                               message: "在配置中加入服务组后可启停。", canStart: false, canStop: false)]
    }

    public func start(_ target: StopTarget) async throws {
        let machine = target.machine
        try begin(machine)
        defer { busyMachines.remove(machine.id) }

        switch target {
        case .machine:
            try await backends.start(machine)
        case .service(let service):
            let (host, group) = try configured(service)
            let order = try ServiceOrder.starting(host.groups.map(\.containers), selecting: group.containers)
            for name in order { try Backends.validateName(name) }
            let current = try await backends.machine(matching: machine)
            if current.state == .stopped {
                guard host.bootPolicy == .onDemand else {
                    throw ManagerError.action("此虚拟机开机会启动整套服务，请从虚拟机行启动")
                }
                try await backends.start(machine)
            } else if current.state != .running {
                throw ManagerError.action("\(machine.name) 当前无法启动服务")
            }

            let containers = try await backends.containers(in: machine, host: host)
            let states = Dictionary(containers.map { ($0.name, $0.state) }, uniquingKeysWith: { first, _ in first })
            guard group.containers.allSatisfy({ states[$0] == .running || states[$0] == .stopped }) else {
                throw ManagerError.action("有容器缺失或暂不可操作，请展开服务组查看")
            }

            for name in order {
                if states[name] == .running {
                    try await backends.waitUntilReady(name, in: machine, host: host)
                } else {
                    try await backends.startContainer(name, in: machine, host: host)
                }
            }
        }
    }

    public func stopImpact(_ target: StopTarget) async throws -> StopImpact {
        try await planStop(target).impact
    }

    public func stop(_ target: StopTarget, accepting accepted: StopImpact) async throws {
        let machine = target.machine
        try begin(machine)
        defer { busyMachines.remove(machine.id) }

        let plan = try await planStop(target)
        guard plan.impact == accepted else {
            throw ManagerError.action("运行状态发生了变化，请重新检查停机影响")
        }
        if let host = plan.host {
            for name in plan.containers {
                try await backends.stopContainer(name, in: machine, host: host)
            }
        }
        if case .machine = target { try await backends.stop(machine) }
    }

    private struct StopPlan {
        let impact: StopImpact
        let host: Configuration.PodmanHost?
        let containers: [String]
    }

    private func planStop(_ target: StopTarget) async throws -> StopPlan {
        let machine = target.machine
        let current = try await backends.machine(matching: machine)
        guard current.state == .running else { throw ManagerError.action("\(machine.name) 当前没有运行") }
        let profile = configuration.profile(for: machine)
        var affected: [String] = []
        if case .machine = target { affected = profile?.affectedServices ?? [] }
        var probes = [profile?.busyProbe].compactMap { $0 }
        var activityUnknown = probes.isEmpty
        let host = podmanHost(for: machine)
        var ordered: [String] = []

        if let host {
            let inventory = try await backends.containers(in: machine, host: host)
            let active = Set(inventory.filter { $0.state == .running }.map(\.name))
            switch target {
            case .machine:
                guard inventory.allSatisfy({ [.running, .stopped].contains($0.state) }) else {
                    throw ManagerError.action("有容器正在变更、已挂起或状态未知，请刷新后重试")
                }
                let activeGroups = host.groups.filter { !$0.containers.allSatisfy { !active.contains($0) } }
                affected += activeGroups.map(\.name)
                probes += activeGroups.compactMap(\.busyProbe)
                let other = active.subtracting(Set(host.groups.flatMap(\.containers)))
                affected += other.sorted()
                if profile?.busyProbe == nil {
                    activityUnknown = activeGroups.isEmpty || activeGroups.contains { $0.busyProbe == nil }
                        || !other.isEmpty || !(profile?.affectedServices ?? []).isEmpty
                }
                ordered = try ServiceOrder.starting(host.groups.map(\.containers)).reversed()
                    .filter { active.contains($0) } + other.sorted()
            case .service(let service):
                let (_, group) = try configured(service)
                if let probe = group.busyProbe {
                    probes.append(probe)
                    activityUnknown = false
                }
                let relevant = Set(try ServiceOrder.starting(host.groups.map(\.containers), selecting: group.containers))
                guard inventory.filter({ relevant.contains($0.name) }).allSatisfy({
                    [.running, .stopped].contains($0.state)
                }) else { throw ManagerError.action("服务组里有容器正在变更或无法停止，请刷新后重试") }
                ordered = try ServiceOrder.stopping(group.containers,
                    others: host.groups.filter { $0.name != group.name }.map(\.containers), active: active)
                if ordered.isEmpty {
                    throw ManagerError.action("没有可停止的容器，其他服务仍在使用共享依赖")
                }
                affected = ordered
            }
        } else if case .service = target {
            throw ManagerError.action("找不到该服务组的配置")
        }

        for probe in probes {
            let command = Command(executable: Configuration.path(probe.executable), arguments: probe.arguments, timeout: 8)
            let outcome = try? await backends.commands.run(command)
            if outcome?.status == 0 {
                throw ManagerError.action("检测到正在运行的任务，\(machine.name) 暂时无法停止")
            }
            if outcome?.status != 1 { activityUnknown = true }
        }
        return StopPlan(impact: StopImpact(affected: affected, activityUnknown: activityUnknown),
                        host: host, containers: ordered)
    }

    private func podmanHost(for machine: Machine) -> Configuration.PodmanHost? {
        guard machine.engine == .lima else { return nil }
        return configuration.podman.first { $0.vm == machine.name && configuration.limaDirectory($0.home) == machine.home }
    }

    private func configured(_ service: Service) throws -> (Configuration.PodmanHost, Configuration.Group) {
        guard let host = podmanHost(for: service.machine),
              let group = host.groups.first(where: { $0.name == service.name }),
              !group.containers.isEmpty else {
            throw ManagerError.action("找不到该服务组的配置")
        }
        return (host, group)
    }

    private func begin(_ machine: Machine) throws {
        guard busyMachines.insert(machine.id).inserted else {
            throw ManagerError.action("\(machine.name) 已有操作进行中")
        }
    }
}

private extension StopTarget {
    var machine: Machine {
        switch self {
        case .machine(let machine): return machine
        case .service(let service): return service.machine
        }
    }
}
