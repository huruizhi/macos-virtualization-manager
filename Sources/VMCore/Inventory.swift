import Foundation
import Darwin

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
    private struct TartMetadata: Decodable {
        let os: String?
    }

    struct LimaEntry: Decodable {
        let name: String
        let status: String
    }
    static func tart(home: String) throws -> [Machine] {
        let base = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("vms", isDirectory: true)
        let directories: [URL]
        do {
            directories = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        return try directories.compactMap { try tartMachine(in: $0, home: home) }
    }

    private static func tartMachine(in directory: URL, home: String) throws -> Machine? {
        let files = FileManager.default
        let configuration = directory.appendingPathComponent("config.json")
        let hasDisk = files.fileExists(atPath: directory.appendingPathComponent("disk.img").path)
        let hasOverlay = files.fileExists(atPath: directory.appendingPathComponent("overlay.asif").path)
        let hasStack = hasOverlay && files.fileExists(atPath: directory.appendingPathComponent("manifest.json").path)
        guard files.fileExists(atPath: directory.appendingPathComponent("nvram.bin").path),
              hasDisk ? !hasOverlay : hasStack else { return nil }

        // Tart holds a POSIX write lock on config.json. Querying it without taking a lock
        // avoids the disk-size probes in `tart list` and `tart get`, which contend with ASIF startup.
        let descriptor = open(configuration.path, O_RDONLY | O_CLOEXEC)
        if descriptor == -1 {
            if errno == ENOENT { return nil }
            throw ManagerError.action("无法读取 Tart 虚拟机 \(directory.lastPathComponent) 的配置")
        }
        defer { close(descriptor) }
        var lock = flock(l_start: 0, l_len: 0, l_pid: 0, l_type: Int16(F_RDLCK), l_whence: Int16(SEEK_SET))
        guard fcntl(descriptor, F_GETLK, &lock) == 0 else {
            throw ManagerError.action("无法读取 Tart 虚拟机 \(directory.lastPathComponent) 的运行状态")
        }

        let savedState = directory.appendingPathComponent("state.vzvmsave")
        let state: ResourceState = lock.l_type != F_UNLCK ? .running :
            (files.fileExists(atPath: savedState.path) ? .suspended : .stopped)
        let metadata = try? JSONDecoder().decode(TartMetadata.self, from: Data(contentsOf: configuration))
        let system: String = switch metadata?.os {
        case "darwin": "macOS"
        case "linux": "Linux"
        default: "系统未知"
        }
        return Machine(engine: .tart, home: home, name: directory.lastPathComponent, system: system, state: state)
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
