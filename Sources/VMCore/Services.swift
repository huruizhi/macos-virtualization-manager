import Foundation

public struct Container: Identifiable, Equatable, Sendable {
    public let name: String
    public let state: ResourceState
    public var id: String { name }
}

public struct Service: Identifiable, Equatable, Sendable {
    public let machine: Machine
    public let name: String
    public let containers: [Container]
    public let state: ResourceState
    public let message: String?
    public let canStart: Bool
    public let canStop: Bool

    public var id: String { machine.id + "/" + name }
}

enum ServiceOrder {
    static func starting(_ groups: [[String]], selecting selection: [String]? = nil) throws -> [String] {
        var dependencies: [String: [String]] = [:]
        for group in groups {
            guard Set(group).count == group.count else {
                throw ManagerError.action("同一个服务组中出现重复容器")
            }
            for (dependency, name) in zip(group, group.dropFirst()) {
                dependencies[name, default: []].append(dependency)
            }
        }
        var ordered: [String] = []
        var visited = Set<String>()
        var visiting = Set<String>()
        func visit(_ name: String) throws {
            if visited.contains(name) { return }
            guard visiting.insert(name).inserted else { throw ManagerError.action("容器启动顺序存在冲突") }
            for dependency in dependencies[name, default: []] { try visit(dependency) }
            visiting.remove(name)
            visited.insert(name)
            ordered.append(name)
        }
        for name in selection ?? groups.flatMap({ $0 }) { try visit(name) }
        return ordered
    }

    static func stopping(_ group: [String], others: [[String]], active: Set<String>) throws -> [String] {
        let groups = [group] + others
        let selected = try starting(groups, selecting: group)
        let members = Set(selected)
        let survivors = others.flatMap { $0 }.filter { active.contains($0) && !members.contains($0) }
        let needed = Set(try starting(groups, selecting: survivors))
        return selected.reversed().filter { active.contains($0) && !needed.contains($0) }
    }
}
