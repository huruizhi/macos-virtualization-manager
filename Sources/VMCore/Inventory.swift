import Foundation

public struct Machine: Identifiable, Equatable, Sendable {
    public enum Engine: String, Codable, Sendable { case tart, lima }
    public let engine: Engine
    public let home: String
    public let name: String
    public let system: String
    public let state: ResourceState

    public var id: String { "\(engine.rawValue):\(home)/\(name)" }
}

public enum ResourceState: String, Equatable, Sendable {
    case running, stopped, suspended, starting, stopping, partial, unavailable
}

public enum ManagerError: LocalizedError, Equatable {
    case action(String)

    public var errorDescription: String? {
        switch self { case .action(let message): return message }
    }
}

enum Inventory {
    struct TartEntry: Decodable {
        let name: String
        let state: String
        enum CodingKeys: String, CodingKey { case name = "Name", state = "State" }
    }

    struct LimaEntry: Decodable {
        let name: String
        let status: String
    }
    static func tart(_ json: Data, home: String, systems: [String: String]) throws -> [Machine] {
        try JSONDecoder().decode([TartEntry].self, from: json).map { entry in
            Machine(engine: .tart, home: home, name: entry.name,
                    system: systems[entry.name] == "darwin" ? "macOS" :
                        (systems[entry.name] == "linux" ? "Linux" : "系统未知"),
                    state: state(entry.state))
        }
    }

    static func lima(_ json: Data, home: String) throws -> [Machine] {
        let decoder = JSONDecoder()
        return try String(decoding: json, as: UTF8.self).split(whereSeparator: { $0.isNewline }).map { line in
            let entry = try decoder.decode(LimaEntry.self, from: Data(line.utf8))
            return Machine(engine: .lima, home: home, name: entry.name, system: "Linux", state: state(entry.status))
        }
    }
    private static func state(_ value: String) -> ResourceState {
        ResourceState(rawValue: value.lowercased()) ?? .unavailable
    }
}
