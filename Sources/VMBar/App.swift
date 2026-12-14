import AppKit
import SwiftUI
import VMCore

@main
@MainActor
enum VirtualizationManagerApp {
    static func main() {
        let app = NSApplication.shared
        let menu = StatusMenu()
        app.setActivationPolicy(.accessory)
        app.delegate = menu
        withExtendedLifetime(menu) { app.run() }
    }
}

@MainActor
private final class StatusMenu: NSObject, NSApplicationDelegate {
    private let model = MenuModel()
    private let popover = NSPopover()
    private var item: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: ResourceMenu(model: model))

        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "server.rack", accessibilityDescription: "虚拟化管理")
            button.toolTip = "虚拟化管理"
            button.target = self
            button.action = #selector(toggleMenu)
        }
        item = statusItem
    }

    @objc private func toggleMenu() {
        if popover.isShown {
            popover.close()
            return
        }
        guard let button = item?.button else { return }
        model.cancelStop()
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        Task { await model.refresh(preservingFailure: true) }
    }
}

@MainActor
final class MenuModel: ObservableObject {
    private enum Activity {
        case reading
        case starting(StopTarget)
        case checkingStop(StopTarget)
        case stopping(StopTarget)

        var label: String {
            switch self {
            case .reading: return "正在读取状态"
            case .starting(let target): return "正在启动「\(target.name)」"
            case .checkingStop(let target): return "正在检查「\(target.name)」的运行任务"
            case .stopping(let target): return "「\(target.name)」正在\(target.stopVerb)"
            }
        }

        var failureTitle: String {
            switch self {
            case .reading: return "读取状态失败"
            case .starting(let target): return "启动「\(target.name)」失败"
            case .checkingStop(let target), .stopping(let target): return "「\(target.name)」\(target.stopVerb)失败"
            }
        }
    }

    struct Confirmation {
        let target: StopTarget
        let impact: StopImpact
    }

    @Published private(set) var snapshot = Snapshot()
    @Published private var activity: Activity?
    @Published private(set) var lastRead: Date?
    @Published private(set) var failure: String?
    @Published private(set) var confirmation: Confirmation?
    private var manager: Manager?

    var progress: String? { activity?.label }
    var busy: Bool { activity != nil || confirmation != nil }

    func pendingState(for target: StopTarget) -> ResourceState? {
        switch activity {
        case .starting(let resource) where resource.rowID == target.rowID: return .starting
        case .stopping(let resource) where resource.rowID == target.rowID: return .stopping
        default: return nil
        }
    }

    func refresh(preservingFailure: Bool = false) async {
        guard !busy else { return }
        activity = .reading
        defer { activity = nil }
        if !preservingFailure { failure = nil }
        do {
            let current = Manager(configuration: try Configuration.load())
            manager = current
            snapshot = await current.snapshot()
            lastRead = Date()
        } catch {
            manager = nil
            snapshot = Snapshot()
            lastRead = nil
            failure = "无法读取配置。\n\(error.localizedDescription)"
        }
    }

    func start(_ target: StopTarget) async {
        guard !busy, let manager else { return }
        await perform(.starting(target), with: manager) { try await manager.start(target) }
    }

    func prepareStop(_ target: StopTarget) async {
        guard !busy, let manager else { return }
        await perform(.checkingStop(target), with: manager) {
            let impact = try await manager.stopImpact(target)
            if impact.needsConfirmation {
                confirmation = Confirmation(target: target, impact: impact)
            } else {
                activity = .stopping(target)
                try await manager.stop(target, accepting: impact)
            }
        }
    }

    func cancelStop() { confirmation = nil }

    func confirmStop() async {
        guard let confirmation, let manager else { return }
        self.confirmation = nil
        await perform(.stopping(confirmation.target), with: manager) {
            try await manager.stop(confirmation.target, accepting: confirmation.impact)
        }
    }

    private func perform(_ phase: Activity, with manager: Manager, operation: () async throws -> Void) async {
        activity = phase
        failure = nil
        defer { activity = nil }
        do { try await operation() }
        catch {
            let title = activity?.failureTitle ?? phase.failureTitle
            failure = "\(title)\n\(error.localizedDescription)"
            activity = .reading
        }
        snapshot = await manager.snapshot()
        lastRead = Date()
    }
}

extension StopTarget {
    var stopVerb: String {
        switch self {
        case .machine: return "关机"
        case .service: return "停止"
        }
    }

    fileprivate var rowID: String {
        switch self {
        case .machine(let machine): return "machine:" + machine.id
        case .service(let service): return "service:" + service.id
        }
    }
}
