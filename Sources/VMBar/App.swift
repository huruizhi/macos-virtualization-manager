import AppKit
import SwiftUI
import VMCore

@main
@MainActor
struct VirtualizationManagerApp: App {
    @StateObject private var model = MenuModel()

    var body: some Scene {
        MenuBarExtra("虚拟化管理", systemImage: "server.rack") {
            ResourceMenu(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class MenuModel: ObservableObject {
    struct Confirmation {
        let target: StopTarget
        let impact: StopImpact
    }

    @Published private(set) var snapshot = Snapshot()
    @Published private(set) var progress: String?
    @Published private(set) var failure: String?
    @Published private(set) var confirmation: Confirmation?
    private var manager: Manager?

    var busy: Bool { progress != nil || confirmation != nil }

    func refresh() async {
        guard !busy else { return }
        progress = "正在读取状态"
        defer { progress = nil }
        failure = nil
        do {
            let current = Manager(configuration: try Configuration.load())
            manager = current
            snapshot = await current.snapshot()
        } catch {
            manager = nil
            snapshot = Snapshot()
            failure = "无法读取配置。\n\(error.localizedDescription)"
        }
    }

    func start(_ target: StopTarget) async {
        guard !busy, let manager else { return }
        await perform("正在启动", with: manager) { try await manager.start(target) }
    }

    func prepareStop(_ target: StopTarget) async {
        guard !busy, let manager else { return }
        await perform("正在检查停机影响", with: manager) {
            let impact = try await manager.stopImpact(target)
            if impact.needsConfirmation {
                confirmation = Confirmation(target: target, impact: impact)
            } else {
                progress = "正在停止"
                try await manager.stop(target, accepting: impact)
            }
        }
    }

    func cancelStop() { confirmation = nil }

    func confirmStop() async {
        guard let confirmation, let manager else { return }
        self.confirmation = nil
        await perform("正在停止", with: manager) {
            try await manager.stop(confirmation.target, accepting: confirmation.impact)
        }
    }

    private func perform(_ label: String, with manager: Manager, operation: () async throws -> Void) async {
        progress = label
        failure = nil
        defer { progress = nil }
        do { try await operation() }
        catch { failure = error.localizedDescription }
        snapshot = await manager.snapshot()
    }
}
