import Foundation

public struct Configuration: Decodable, Sendable {
    public struct Probe: Decodable, Sendable {
        public let executable: String
        public let arguments: [String]
    }

    public struct MachineProfile: Decodable, Sendable {
        let engine: Machine.Engine
        let home: String?
        let name: String
        let launchdService: String?
        let busyProbe: Probe?
        let affectedServices: [String]?
    }

    public struct Group: Decodable, Sendable {
        let name: String
        let containers: [String]
        let busyProbe: Probe?
    }

    public struct PodmanHost: Decodable, Sendable {
        public enum BootPolicy: String, Decodable, Sendable { case existing, onDemand }
        let home: String?
        let vm: String
        let rootful: Bool
        let bootPolicy: BootPolicy
        let readyTimeout: TimeInterval?
        let groups: [Group]
    }

    let tartHome: String?
    let limaHomes: [String]
    let machines: [MachineProfile]
    let podman: [PodmanHost]

    private enum CodingKeys: String, CodingKey { case tartHome, limaHomes, machines, podman }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        tartHome = try values.decodeIfPresent(String.self, forKey: .tartHome)
        limaHomes = try values.decodeIfPresent([String].self, forKey: .limaHomes) ?? []
        machines = try values.decodeIfPresent([MachineProfile].self, forKey: .machines) ?? []
        podman = try values.decodeIfPresent([PodmanHost].self, forKey: .podman) ?? []
    }

    public static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/VirtualizationManager/config.json")
    }

    public static func load(at url: URL = configURL) throws -> Configuration {
        let data = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : Data("{}".utf8)
        let configuration = try JSONDecoder().decode(Configuration.self, from: data)
        try configuration.validate()
        return configuration
    }

    public var tartDirectory: String {
        Self.path(tartHome ?? ProcessInfo.processInfo.environment["TART_HOME"] ?? "~/.tart")
    }

    func limaDirectory(_ value: String?) -> String {
        Self.path(value ?? ProcessInfo.processInfo.environment["LIMA_HOME"] ?? "~/.lima")
    }

    var limaDirectories: [String] {
        let locations = [limaDirectory(nil)] + limaHomes.map(limaDirectory) + podman.map { limaDirectory($0.home) }
        var seen = Set<String>()
        return locations.filter { seen.insert($0).inserted }
    }

    func profile(for machine: Machine) -> MachineProfile? {
        machines.first {
            let location = $0.engine == .tart ? ($0.home.map(Self.path) ?? tartDirectory) : limaDirectory($0.home)
            return $0.engine == machine.engine && $0.name == machine.name && location == machine.home
        }
    }

    private func validate() throws {
        var hosts = Set<String>()
        for host in podman {
            try Backends.validateName(host.vm)
            guard hosts.insert(limaDirectory(host.home) + "/" + host.vm).inserted else {
                throw ManagerError.action("Podman 虚拟机重复配置 \(host.vm)")
            }
            if let timeout = host.readyTimeout, !(1...300).contains(timeout) {
                throw ManagerError.action("服务超时必须在 1 到 300 秒之间")
            }
            var names = Set(["其他容器"])
            for group in host.groups {
                guard !group.name.isEmpty, names.insert(group.name).inserted, !group.containers.isEmpty else {
                    throw ManagerError.action("容器服务组配置无效 \(group.name)")
                }
                for container in group.containers { try Backends.validateName(container) }
            }
            _ = try ServiceOrder.starting(host.groups.map(\.containers))
        }
        for profile in machines { try Backends.validateName(profile.name) }
    }

    static func path(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }
}
