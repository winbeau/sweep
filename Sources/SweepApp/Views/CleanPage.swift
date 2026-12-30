import SweepCore
import SwiftUI

struct CleanPage: View {
    @Environment(Store.self) private var store

    var body: some View {
        let sections = Section.build(store.groups)
        Module(maxHeight: 420) {
            Capacity()
        } content: {
            if store.awaitingFirstScan {
                LoadingRows()
            } else if sections.isEmpty {
                Text(L("没有可清理的项目"))
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            }
            ForEach(sections) { section in
                if section.id != sections.first?.id { SectionDivider() }
                SectionTitle(title: section.title)
                ForEach(section.groups) { GroupRow(group: $0) }
            }
        }
        if store.awaitingFirstScan { LoadingAction(title: L("正在扫描"), detail: L("第一次需要几秒")) } else { CleanAction() }
    }

    /// 按删除后的影响分段，而不是按技术类别
    struct Section: Identifiable, Equatable {
        let id: String
        let title: String
        let groups: [ScanGroup]

        static func build(_ groups: [ScanGroup]) -> [Section] {
            let returning = groups.filter { $0.tier == .reclaimable && $0.items.allSatisfy { $0.isTreadmill && $0.blocked == nil } }
            let returningIDs = Set(returning.map(\.id))
            // 安全校验不放行的，和用户数据放在一起：只显示，不给勾
            func locked(_ g: ScanGroup) -> Bool { g.items.allSatisfy { $0.blocked != nil } }
            func tier(_ t: Tier) -> [ScanGroup] {
                groups.filter { $0.tier == t && !returningIDs.contains($0.id) && !locked($0) }
            }
            return [
                Section(id: "easy", title: Tier.reclaimable.title, groups: tier(.reclaimable)),
                Section(id: "refetch", title: Tier.refetch.title, groups: tier(.refetch)),
                Section(id: "once", title: Tier.oneTime.title, groups: tier(.oneTime)),
                Section(id: "returning", title: L("反复增长的缓存"), groups: returning),
                Section(id: "resident", title: Tier.resident.title, groups: groups.filter { $0.tier == .resident || locked($0) })
            ].filter { !$0.groups.isEmpty }
        }
    }
}

private struct Capacity: View {
    @Environment(Store.self) private var store

    var body: some View {
        let critical = store.health == .critical
        let used = store.totalBytes - store.freeBytes
        let easy = min(store.easyBytes, used)
        Overview(value: store.totalBytes == 0 ? nil : Fmt.bytes(store.freeBytes),
                 label: critical ? L("可用，空间不足") : L("可用，共 \(Fmt.bytes(store.totalBytes))"),
                 color: critical ? .red : .primary,
                 legend: easy > 0 ? L("可清理 \(Fmt.bytes(easy))") : nil,
                 parts: [(used - easy, AnyShapeStyle(.primary.opacity(0.45))), (easy, AnyShapeStyle(Color.accentColor)),
                         (store.freeBytes, AnyShapeStyle(.primary.opacity(0.12)))])
    }
}

private struct GroupRow: View {
    @Environment(Store.self) private var store
    let group: ScanGroup
    @State private var expanded = false

    var body: some View {
        let item = group.items[0]
        let selectable = group.items.contains(where: \.canSelect)
        Row(mark: selectable ? Mark(store.isSelected(group)) : readOnly(item) ? .open : .locked,
            title: L(group.title),
            note: groupNote,
            bytes: group.bytes,
            path: group.isSingle ? item.path : nil,
            expanded: group.isSingle ? nil : $expanded,
            push: browse,
            action: {
                if selectable { store.toggle(group) } else if let browse { browse() }
                else if group.isSingle { store.reveal(item.path) } else { withAnimation(.snappy(duration: 0.2)) { expanded.toggle() } }
            })
        if expanded {
            ForEach(group.items) { item in
                Row(mark: item.canSelect ? Mark(store.selection.contains(item.id)) : readOnly(item) ? .open : .locked,
                    title: L(item.target.title), note: item.canSelect ? item.target.note : note(item), bytes: item.bytes,
                    path: item.path, indent: 20,
                    action: { readOnly(item) ? store.reveal(item.path) : store.toggle(item) })
            }
        }
    }

    private var groupNote: String {
        let busy = group.items.count(where: \.inUse)
        if !group.isSingle, busy > 0, group.tier.selectable {
            return group.items[0].target.requiresQuit != nil ? L("\(busy) 个要先退出应用") : L("\(busy) 个正在使用")
        }
        // 这几组的说明各条不同，写在展开后的每一行
        let shared = group.tier.selectable && group.items[0].target.simulator == nil
        let own = group.isSingle ? note(group.items[0]) : shared ? group.note : ""
        if own.isEmpty, group.id == "Rust 编译产物", group.bytes > 20_000_000_000 { return L("关闭增量编译可减小体积") }
        return own.isEmpty ? store.groupNotes[group.title] ?? "" : own
    }

    /// 能在面板里看到具体文件的大项
    private var browse: (() -> Void)? {
        switch group.items[0].target.id {
        case "wechat-data" where store.wechatAccess != .missing: return { store.page = .wechat }
        case "papers": return { store.browse(.folder(title: "Papers", path: group.items[0].path), title: group.title) }
        default: return nil
        }
    }

    private func readOnly(_ item: ScanItem) -> Bool { item.target.tier == .resident || item.blocked != nil }

    private func note(_ item: ScanItem) -> String {
        if let reason = item.blocked { return reason.hasPrefix("已加入白名单") ? "已加入白名单" : L("需要在访达中手动删除") }
        if item.inUse { return item.target.requiresQuit != nil ? L("退出应用后可清理") : L("正在使用") }
        if item.isTreadmill, let t = item.treadmill {
            return L("已清理 \(t.count) 次，约 \(max(1, Int(t.intervalDays.rounded()))) 天恢复原大小")
        }
        return item.target.note
    }
}

private struct CleanAction: View {
    @Environment(Store.self) private var store

    var body: some View {
        Group {
            switch store.cleanState {
            case .idle:
                ActionRow(title: store.selection.isEmpty ? L("未选择项目") : Fmt.bytes(store.selectedBytes),
                          detail: store.selection.isEmpty ? L("勾选后可清理") : L("已选 \(store.selection.count) 项")) {
                    Button { store.askClean() } label: { Text(L("清理")).padding(.horizontal, 26) }
                        .buttonStyle(GlassButtonStyle(tint: .accentColor))
                        .disabled(store.selection.isEmpty)
                }
            case .confirming:
                ActionRow(title: L("删除 \(store.selection.count) 个项目？"), detail: L("不会移到废纸篓")) {
                    Button { store.cancelClean() } label: { Text(L("取消")).padding(.horizontal, 14) }
                        .buttonStyle(GlassButtonStyle())
                    Button { store.confirmClean() } label: { Text(L("删除")).padding(.horizontal, 14) }
                        .buttonStyle(GlassButtonStyle(tint: .red))
                }
            case .running(let done, let total):
                ActionRow(title: L("正在删除 \(done)/\(total)"), detail: "", progress: Double(done) / Double(max(1, total))) {}
            case .finished(let text, let failures):
                ActionRow(symbol: failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                          symbolColor: failures.isEmpty ? .green : .orange, title: text,
                          detail: failures.isEmpty ? L("可用空间 \(Fmt.bytes(store.freeBytes))") : L("\(failures.count) 项未删除：\(failures[0])")) {
                    Button { store.cancelClean() } label: { Text(L("完成")).padding(.horizontal, 14) }
                        .buttonStyle(GlassButtonStyle())
                }
                .help(failures.joined(separator: "\n"))
            }
        }
        .animation(.snappy(duration: 0.25), value: store.cleanState)
    }
}
