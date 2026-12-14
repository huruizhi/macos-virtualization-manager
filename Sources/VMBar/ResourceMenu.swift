import AppKit
import SwiftUI
import VMCore

struct ResourceMenu: View {
    @ObservedObject var model: MenuModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let confirmation = model.confirmation {
                        stopConfirmation(confirmation)
                    }
                    if let failure = model.failure {
                        Label(failure, systemImage: "exclamationmark.circle")
                            .font(.callout)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    section("虚拟机") {
                        if model.snapshot.machines.isEmpty && model.progress == nil {
                            Text("未找到虚拟机").foregroundStyle(.secondary).font(.callout)
                        }
                        ForEach(model.snapshot.machines) { machine in machineRow(machine) }
                    }
                    if !model.snapshot.services.isEmpty {
                        section("容器服务") {
                            ForEach(model.snapshot.services) { service in serviceRow(service) }
                        }
                    }
                    ForEach(Array(model.snapshot.notices.enumerated()), id: \.offset) { _, notice in
                        Label(notice, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(14)
            }
            Divider()
            HStack {
                if let progress = model.progress {
                    ProgressView().scaleEffect(0.65).frame(width: 16, height: 16)
                    Text(progress).foregroundStyle(.secondary).font(.caption)
                }
                Spacer()
                Button("退出") { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                    .disabled(model.progress != nil)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 372, height: 440)
        .task { await model.refresh() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "server.rack").foregroundStyle(.secondary)
            Text("虚拟化管理").font(.headline)
            Spacer()
            Button {
                Task { await model.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("刷新状态")
            .accessibilityLabel("刷新状态")
            .disabled(model.busy)
        }
        .padding(14)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0, content: content)
        }
    }

    private func machineRow(_ machine: Machine) -> some View {
        let target = StopTarget.machine(machine)
        let canStart = machine.state == .stopped || (machine.engine == .tart && machine.state == .suspended)
        return HStack(alignment: .center, spacing: 9) {
            Image(systemName: machine.engine == .tart ? "macwindow" : "server.rack")
                .frame(width: 20)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(machine.name).font(.callout.weight(.medium)).lineLimit(1)
                statusLine([machine.system, machine.engine == .tart ? "Tart" : "Lima"], state: machine.state)
            }
            Spacer(minLength: 4)
            actions(for: target, canStart: canStart, canStop: machine.state == .running)
        }
        .help(machine.home)
        .padding(.vertical, 7)
    }

    private func serviceRow(_ service: Service) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(service.containers) { container in
                            HStack(alignment: .firstTextBaseline) {
                                Text(container.name).lineLimit(2).textSelection(.enabled)
                                Spacer(minLength: 4)
                                Text(stateLabel(container.state)).foregroundStyle(.secondary)
                            }
                            .font(.caption)
                        }
                        if let message = service.message {
                            Text(message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(service.name).font(.callout.weight(.medium))
                        statusLine([service.machine.name], state: service.state)
                    }
                }
                actions(for: .service(service), canStart: service.canStart, canStop: service.canStop)
            }
            if let message = service.message, !service.canStart, !service.canStop {
                Text(message).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private func actions(for target: StopTarget, canStart: Bool, canStop: Bool) -> some View {
        HStack(spacing: 5) {
            if canStart {
                Button("启动") { Task { await model.start(target) } }
            }
            if canStop {
                Button("停止") { Task { await model.prepareStop(target) } }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(model.busy)
    }

    private func statusLine(_ context: [String], state: ResourceState) -> some View {
        HStack(spacing: 4) {
            Text(context.joined(separator: " · "))
                .foregroundStyle(.secondary)
            Circle()
                .fill(stateColor(state))
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text(stateLabel(state)).foregroundStyle(.secondary)
        }
        .font(.caption)
        .lineLimit(1)
    }

    private func stopConfirmation(_ value: MenuModel.Confirmation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("停止 \(value.target.name)？").font(.callout.weight(.semibold))
            if !value.impact.affected.isEmpty {
                Text("将停止 " + value.impact.affected.joined(separator: "、"))
                    .font(.caption)
            }
            if value.impact.activityUnknown {
                Text("无法确认是否有正在运行的任务，请确认当前可以停机。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消", action: model.cancelStop)
                Button("确认停止", role: .destructive) { Task { await model.confirmStop() } }
            }
            .controlSize(.small)
            .disabled(model.progress != nil)
        }
        .padding(10)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func stateColor(_ state: ResourceState) -> Color {
        switch state {
        case .running: return .green
        case .starting, .stopping, .partial, .suspended: return .orange
        case .stopped, .unavailable: return .secondary
        }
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
}
