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
        Task { await model.refresh() }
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
    @Published private(set) var lastRead: Date?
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
        lastRead = Date()
    }
}
