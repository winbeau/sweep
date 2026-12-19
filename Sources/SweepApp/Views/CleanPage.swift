import SweepCore
import SwiftUI

struct CleanPage: View {
    @Environment(Store.self) private var store

    var body: some View {
        let sections = Section.build(store.groups)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if sections.isEmpty { EmptyState(scanning: store.scanning) }
                ForEach(sections) { SectionView(section: $0) }
            }
            .padding(.horizontal, PanelMetrics.gutter)
            .padding(.bottom, 12)
        }
        .scrollIndicators(.never)
        .contentMargins(.bottom, 84, for: .scrollContent)
        .mask {   // 列表滑到操作条后面时淡出，免得文字叠着文字
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 36)
                Color.clear.frame(height: 58)
            }
        }
        .overlay(alignment: .bottom) { ActionBar() }
    }

    /// 按「该怎么对待它」分段，而不是按技术类别
    struct Section: Identifiable, Equatable {
        let id: String
        let title: String
        let detail: String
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
                Section(id: "easy", title: Tier.reclaimable.title, detail: Tier.reclaimable.detail, groups: tier(.reclaimable)),
                Section(id: "once", title: Tier.oneTime.title, detail: Tier.oneTime.detail, groups: tier(.oneTime)),
                Section(id: "returning", title: "清了还会长回来", detail: "急着腾空间时再清", groups: returning),
                Section(id: "resident", title: Tier.resident.title, detail: Tier.resident.detail, groups: groups.filter { $0.tier == .resident || locked($0) })
            ].filter { !$0.groups.isEmpty }
        }
    }
}

private struct EmptyState: View {
    let scanning: Bool

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: scanning ? "magnifyingglass" : "checkmark.circle")
                .font(.system(size: 28)).foregroundStyle(.secondary)
            Text(scanning ? "第一次扫描，几秒就好" : "很干净，没什么可清的").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 90)
    }
}

private struct SectionView: View {
    let section: CleanPage.Section

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(section.title).font(.system(size: 13, weight: .semibold))
                Text(section.detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.leading, 4)
            VStack(spacing: 0) {
                ForEach(section.groups) { group in
                    if group.id != section.groups.first?.id { Divider().padding(.leading, 42).opacity(0.6) }
                    GroupRow(group: group)
                }
            }
            .card()
        }
    }
}

private struct GroupRow: View {
    @Environment(Store.self) private var store
    let group: ScanGroup
    @State private var expanded = false

    var body: some View {
        let item = group.items[0]
        let selectable = group.items.contains(where: \.canSelect)
        VStack(spacing: 0) {
            Row(mark: selectable ? Mark(store.isSelected(group)) : readOnly(item) ? .open : .locked,
                title: group.title,
                note: group.isSingle ? note(item) : "\(group.items.count) 个 · \(group.note)",
                bytes: group.bytes,
                path: group.isSingle ? item.path : nil,
                expanded: group.isSingle ? nil : $expanded,
                action: {
                    if selectable { store.toggle(group) } else if readOnly(item) { store.reveal(item.path) }
                })
            if expanded {
                ForEach(group.items) { item in
                    Row(mark: item.canSelect ? Mark(store.selection.contains(item.id)) : readOnly(item) ? .open : .locked,
                        title: item.target.title, note: item.canSelect ? nil : note(item), bytes: item.bytes,
                        path: item.path, expanded: nil,
                        action: { readOnly(item) ? store.reveal(item.path) : store.toggle(item) })
                        .padding(.leading, 18)
                }
            }
        }
    }

    private func readOnly(_ item: ScanItem) -> Bool { item.target.tier == .resident || item.blocked != nil }

    private func note(_ item: ScanItem) -> String {
        if item.blocked != nil { return item.target.note + "。在受保护的位置，只能自己删" }
        if item.inUse { return "正在使用，退出对应的 App 后才能清" }
        if item.isTreadmill, let t = item.treadmill {
            let days = max(1, Int(t.intervalDays.rounded()))
            return "清过 \(t.count) 次，大约 \(days) 天就长回来"
        }
        return item.target.note
    }
}

private enum Mark {
    case on, off, mixed, locked, open

    init(_ selected: Bool?) { self = selected == nil ? .mixed : selected! ? .on : .off }

    var symbol: String {
        switch self {
        case .on: return "checkmark.circle.fill"
        case .off: return "circle"
        case .mixed: return "minus.circle.fill"
        case .locked: return "lock.fill"
        case .open: return "folder"
        }
    }
    var isSelected: Bool { self == .on || self == .mixed }
}

private struct Row: View {
    @Environment(Store.self) private var store
    let mark: Mark
    let title: String
    let note: String?
    let bytes: Int64
    let path: String?
    let expanded: Binding<Bool>?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: mark.symbol)
                        .font(.system(size: mark == .locked ? 11 : mark == .open ? 13 : 16))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(mark.isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary), Color.accentColor)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(mark == .locked ? .secondary : .primary)
                        if let note {
                            Text(note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    Text(Fmt.bytes(bytes)).font(.system(size: 13, weight: .medium)).monospacedDigit()
                        .foregroundStyle(mark == .locked ? .secondary : .primary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(mark.isSelected ? "已选" : "")
            if let expanded {
                Button { withAnimation(.snappy(duration: 0.2)) { expanded.wrappedValue.toggle() } } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                        .frame(width: 24, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded.wrappedValue ? "收起" : "展开，逐个挑选")
            }
        }
        .padding(.leading, 10).padding(.trailing, expanded == nil ? 12 : 4).padding(.vertical, 7)
        .background(.primary.opacity(hovering ? 0.04 : 0))
        .onHover { hovering = $0 }
        .contextMenu {
            if let path { Button("在访达中显示") { store.reveal(path) } }
        }
        .help(path.map { (mark == .open ? "在访达中显示 " : "") + ($0 as NSString).abbreviatingWithTildeInPath } ?? "")
    }
}

/// 悬浮在列表上的操作条：选了多少 → 确认 → 进度 → 结果，都在同一个位置
private struct ActionBar: View {
    @Environment(Store.self) private var store

    var body: some View {
        Group {
            switch store.cleanState {
            case .idle: idle
            case .confirming: confirming
            case .running(let done, let total): running(done, total)
            case .finished(let text, let failures): finished(text, failures)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 40)
        .padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 9)
        .floatingGlass(corner: 22)
        .padding(.horizontal, 10).padding(.bottom, 10)
        .animation(.snappy(duration: 0.22), value: store.cleanState)
    }

    private var idle: some View {
        HStack {
            label(store.selection.isEmpty ? "还没选" : Fmt.bytes(store.selectedBytes),
                  store.selection.isEmpty ? "勾上想清的再点清理" : "已选 \(store.selection.count) 项")
            Spacer()
            Button { store.askClean() } label: { Text("清理").padding(.horizontal, 10) }
                .primaryButton()
                .disabled(store.selection.isEmpty)
        }
    }

    private var confirming: some View {
        HStack(spacing: 8) {
            label("永久删除 \(Fmt.bytes(store.selectedBytes))？", "共 \(store.selection.count) 项，不进废纸篓")
            Spacer(minLength: 4)
            Button("取消") { store.cancelClean() }.quietButton().controlSize(.large)
            Button { store.confirmClean() } label: { Text("删除") }
                .primaryButton(.red)
        }
    }

    private func running(_ done: Int, _ total: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("正在清理，\(done) / \(total)").font(.system(size: 12, weight: .medium)).monospacedDigit()
            ProgressView(value: Double(done), total: Double(total)).controlSize(.small)
        }
        .padding(.trailing, 8)
    }

    private func finished(_ text: String, _ failures: [String]) -> some View {
        HStack(spacing: 10) {
            Image(systemName: failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 20)).foregroundStyle(failures.isEmpty ? .green : .orange)
            label(text, failures.isEmpty ? "现在还剩 \(Fmt.bytes(store.freeBytes))"
                                         : "\(failures.count) 项没清掉：\(failures.joined(separator: "；"))")
                .help(failures.joined(separator: "\n"))
            Spacer()
            Button("好") { store.cancelClean() }.quietButton().controlSize(.large)
        }
    }

    private func label(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.system(size: 14, weight: .semibold)).monospacedDigit().lineLimit(1)
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
        }
    }
}
