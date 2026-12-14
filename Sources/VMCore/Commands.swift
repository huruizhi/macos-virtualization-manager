import Foundation
import Darwin

struct Command: Equatable, Sendable {
    let executable: String
    var arguments: [String] = []
    var environment: [String: String] = [:]
    var timeout: TimeInterval = 12
}

struct Output: Sendable {
    var status: Int32 = 0
    var stdout = Data()
    var stderr = Data()

    func checked(_ command: Command) throws -> Data {
        guard status == 0 else {
            let detail = String(decoding: stderr.isEmpty ? stdout : stderr, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ManagerError.action(detail.isEmpty ? "\(command.executable) 退出码 \(status)" : String(detail.prefix(500)))
        }
        return stdout
    }
}

protocol CommandRunning: Sendable {
    func run(_ command: Command) async throws -> Output
    func launch(_ command: Command) async throws
}

struct SystemCommands: CommandRunning {
    static func executable(_ name: String) -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        let candidates = name.hasPrefix("/") ? [name] :
            (path + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]).map { $0 + "/" + name }
        return candidates.first(where: FileManager.default.isExecutableFile(atPath:))
    }

    private func process(_ command: Command) throws -> Process {
        guard let executable = Self.executable(command.executable) else {
            throw ManagerError.action("找不到 \(command.executable)")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = command.arguments
        process.standardInput = FileHandle.nullDevice
        process.environment = ProcessInfo.processInfo.environment.merging(command.environment) { _, new in new }
        return process
    }

    func run(_ command: Command) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try self.capture(command) })
            }
        }
    }

    private func capture(_ command: Command) throws -> Output {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }

        let stdout = directory.appendingPathComponent("stdout")
        let stderr = directory.appendingPathComponent("stderr")
        try Data().write(to: stdout)
        try Data().write(to: stderr)
        let out = try FileHandle(forWritingTo: stdout)
        defer { try? out.close() }
        let err = try FileHandle(forWritingTo: stderr)
        defer { try? err.close() }
        let process = try process(command)
        process.standardOutput = out
        process.standardError = err

        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        if ended.wait(timeout: .now() + command.timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            if ended.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                _ = ended.wait(timeout: .now() + 1)
            }
            throw ManagerError.action("\(command.executable) 操作超时，请刷新确认实际状态")
        }

        return Output(status: process.terminationStatus,
                      stdout: try Data(contentsOf: stdout),
                      stderr: try Data(contentsOf: stderr))
    }

    func launch(_ command: Command) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let stderr = directory.appendingPathComponent("startup.log")
        try Data().write(to: stderr)
        let handle = try FileHandle(forWritingTo: stderr)
        defer { try? handle.close() }

        let process = try process(command)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = handle
        try process.run()
        try await Task.sleep(nanoseconds: 800_000_000)
        if !process.isRunning {
            let output = Output(status: process.terminationStatus, stderr: try Data(contentsOf: stderr))
            _ = try output.checked(command)
            throw ManagerError.action("\(command.executable) 已退出，虚拟机未启动")
        }
    }
}
