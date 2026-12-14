import AppKit
import SwiftUI
import VMCore

struct ResourceMenu: View {
    @ObservedObject var model: MenuModel
    @MainActor private static let linuxIcon = Bundle.module.url(forResource: "Tux", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if let confirmation = model.confirmation {
                stopConfirmation(confirmation)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            }
            if let failure = model.failure {
                notice(failure, icon: "exclamationmark.circle", color: .red)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.snapshot.machines.isEmpty && model.snapshot.services.isEmpty {
                        if model.progress == nil && model.failure == nil {
                            Label("未检测到虚拟机或容器服务", systemImage: "tray")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 28)
                        }
                    } else {
                        resourceSection("虚拟机", items: model.snapshot.machines, row: machineRow)
                        resourceSection("容器服务", items: model.snapshot.services, row: serviceRow)
                    }
                    ForEach(Array(model.snapshot.notices.enumerated()), id: \.offset) { _, message in
                        notice(message, icon: "exclamationmark.triangle", color: .orange)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            Divider()
            footer
        }
        .frame(width: 414, height: 512)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "server.rack")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            Text("虚拟化管理")
                .font(.system(size: 16, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button {
                Task { await model.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("刷新状态")
            .accessibilityLabel("刷新状态")
            .disabled(model.busy)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let progress = model.progress {
                ProgressView().controlSize(.small)
                Text(progress)
            } else if let lastRead = model.lastRead {
                let time = lastRead.formatted(date: .omitted, time: .standard)
                Text("读取于 \(time)").monospacedDigit()
            }
            Spacer()
            Button("退出") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .disabled(model.progress != nil)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .frame(height: 34)
    }

    @ViewBuilder
    private func resourceSection<Item: Identifiable, Row: View>(
        _ title: String, items: [Item], @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.leading, 4)
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider().padding(.leading, 46) }
                        row(item)
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func machineRow(_ machine: Machine) -> some View {
        let resuming = machine.engine == .tart && machine.state == .suspended
        let target = StopTarget.machine(machine)
        return HStack(spacing: 10) {
            resourceTitle(machine.name, detail: machine.system + (machine.engine == .tart ? " · Tart" : " · Lima")) {
                machineIcon(for: machine.system)
            }
            .help(machine.home)
            Spacer(minLength: 2)
            stateBadge(model.pendingState(for: target) ?? machine.state)
            actions(for: target, canStart: machine.state == .stopped || resuming,
                    canStop: machine.state == .running, resuming: resuming)
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 45)
    }

    @ViewBuilder
    private func machineIcon(for system: String) -> some View {
        if system == "macOS" {
            Image(systemName: "apple.logo")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.primary)
        } else if system == "Linux", let icon = Self.linuxIcon {
            Image(nsImage: icon)
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
        } else {
            Image(systemName: "desktopcomputer")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    private func serviceRow(_ service: Service) -> some View {
        let target = StopTarget.service(service)
        return ServiceRow(service: service, displayedState: model.pendingState(for: target) ?? service.state) {
            actions(for: target, canStart: service.canStart, canStop: service.canStop)
        }
    }

    private func actions(for target: StopTarget, canStart: Bool, canStop: Bool, resuming: Bool = false) -> some View {
        let isPending = model.pendingState(for: target) != nil
        return HStack(spacing: 4) {
            if canStart && !isPending {
                Button(resuming ? "继续" : "启动") { Task { await model.start(target) } }
                    .tint(.accentColor)
            }
            if canStop && !isPending {
                Button(target.stopVerb) { Task { await model.prepareStop(target) } }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(minWidth: 44, alignment: .trailing)
        .disabled(model.busy)
    }

    private func stopConfirmation(_ value: MenuModel.Confirmation) -> some View {
        let (verb, confirmLabel): (String, String)
        switch value.target {
        case .machine: (verb, confirmLabel) = ("关闭", "确认关机")
        case .service: (verb, confirmLabel) = ("停止", "停止服务")
        }
        return VStack(alignment: .leading, spacing: 8) {
            Label("\(verb)「\(value.target.name)」？", systemImage: "exclamationmark.circle")
                .font(.callout.weight(.semibold))
            stopSummary(value)
                .font(.caption)
                .foregroundStyle(.secondary)
            if !value.impact.affected.isEmpty {
                DisclosureGroup("查看影响范围") {
                    ViewThatFits(in: .vertical) {
                        Text(value.impact.affected.joined(separator: "、"))
                            .fixedSize(horizontal: false, vertical: true)
                        ScrollView {
                            Text(value.impact.affected.joined(separator: "、"))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(maxHeight: 60)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if value.impact.activityUnknown {
                Text("操作前请确认没有仍需运行的任务。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("取消", action: model.cancelStop)
                Button(confirmLabel, role: .destructive) {
                    Task { await model.confirmStop() }
                }
            }
            .controlSize(.small)
            .disabled(model.progress != nil)
        }
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func stopSummary(_ value: MenuModel.Confirmation) -> Text {
        switch value.target {
        case .machine:
            return Text(value.impact.affected.isEmpty
                        ? "虚拟机会正常关机，关机后释放它占用的内存。"
                        : "关机会停止这台虚拟机上的相关服务，随后释放它占用的内存。")
        case .service(let service):
            return Text("将停止 \(value.impact.affected.count) 个容器。虚拟机 \(service.machine.name) 会继续运行。")
        }
    }

    private func notice(_ message: String, icon: String, color: Color) -> some View {
        Label {
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }
}

private struct ServiceRow<Actions: View>: View {
    let service: Service
    let displayedState: ResourceState
    @ViewBuilder let actions: () -> Actions
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        resourceTitle(service.name, detail: service.machine.name) {
                            Image(systemName: "shippingbox")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(service.name)
                .accessibilityValue(expanded ? "容器详情已展开" : "容器详情已收起")
                stateBadge(displayedState)
                actions()
            }
            .frame(minHeight: 45)

            if expanded || (service.message != nil && !service.canStart && !service.canStop) {
                VStack(alignment: .leading, spacing: 6) {
                    if expanded {
                        ForEach(service.containers) { container in
                            HStack(spacing: 8) {
                                Text(container.name).textSelection(.enabled)
                                Spacer(minLength: 2)
                                Text(stateLabel(container.state)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if let message = service.message {
                        Text(message).foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                .padding(.leading, 36)
                .padding(.bottom, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
    }
}

private func resourceTitle<Icon: View>(_ title: String, detail: String, @ViewBuilder icon: () -> Icon) -> some View {
    HStack(spacing: 8) {
        icon()
            .frame(width: 28, height: 28)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout.weight(.semibold)).lineLimit(1)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

private func stateBadge(_ state: ResourceState) -> some View {
    let color: Color = switch state {
    case .running: .green
    case .starting, .stopping, .partial, .suspended: .orange
    case .stopped, .unavailable: .secondary
    }
    return HStack(spacing: 4) {
        if state == .starting || state == .stopping {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.65)
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
        } else {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
        }
        Text(stateLabel(state))
            .font(.caption)
            .foregroundStyle(.secondary)
    }
    .padding(.horizontal, 7)
    .padding(.vertical, 3)
    .background(color.opacity(0.12), in: Capsule())
    .lineLimit(1)
    .frame(minWidth: 72, alignment: .trailing)
    .fixedSize(horizontal: true, vertical: false)
}

private func stateLabel(_ state: ResourceState) -> String {
    switch state {
    case .running: return "运行中"
    case .stopped: return "已停止"
    case .suspended: return "已挂起"
    case .starting: return "启动中"
    case .stopping: return "停止中"
    case .partial: return "部分运行"
    case .unavailable: return "不可用"
    }
}
