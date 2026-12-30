import SweepCore
import SwiftUI

/// 外置硬盘：看容量、推出、格式化，把占地方的东西搬过去再搬回来
struct DisksPage: View {
    @Environment(Store.self) private var store
    private var model: DisksModel { store.disks }

    var body: some View {
        Module(maxHeight: 412) {
            overview
        } content: {
            if model.isLoading { LoadingRows(height: Row.tall) }
            notices
            ForEach(model.disks ?? []) { disk in
                if disk.id != model.disks?.first?.id { SectionDivider() }
                DiskRows(disk: disk)
            }
            if !model.moved.isEmpty {
                if model.disks?.isEmpty == false { SectionDivider() }
                SectionTitle(title: L("已搬走"))
                ForEach(model.moved) { MovedItemRow(row: $0) }
            }
        }
        if model.isLoading { LoadingAction(title: L("正在读取硬盘"), detail: L("请稍候")) } else { DisksAction() }
    }

    private var overview: some View {
        let disks = model.disks ?? [], free = disks.reduce(0) { $0 + $1.free }, total = disks.reduce(0) { $0 + $1.bytes }
        let used = max(0, total - free), moved = min(used, model.moved.filter { $0.state != .offline }.reduce(0) { $0 + $1.item.bytes })
        let offline = !model.isLoading && disks.isEmpty
        return Overview(value: model.isLoading ? nil : Fmt.bytes(offline ? model.movedBytes : free),
                        label: offline ? L("已搬走，硬盘未连接") : L("可用，共 \(Fmt.bytes(total))"),
                        legend: moved > 0 ? L("从电脑搬来 \(Fmt.bytes(moved))") : nil,
                        parts: offline ? [(Int64(1), AnyShapeStyle(.primary.opacity(0.12)))]
                            : [(used - moved, AnyShapeStyle(.primary.opacity(0.45))), (moved, AnyShapeStyle(Color.accentColor)),
                               (max(free, 1), AnyShapeStyle(.primary.opacity(0.12)))])
    }

    @ViewBuilder
    private var notices: some View {
        ForEach(model.notices, id: \.self) { Note(text: $0) }
        if !model.skipped.isEmpty {
            SectionTitle(title: L("跳过的"))
            ForEach(model.skipped) { Row(mark: .locked, title: $0.name, note: $0.reason, bytes: $0.bytes, action: {}) }
            SectionDivider()
        }
    }
}

/// 列表里的一段说明
private struct Note: View {
    let text: String
    var color: Color = .secondary

    var body: some View {
        Text(L(text)).font(.system(size: 11)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PanelMetrics.inset).padding(.vertical, 4)
    }
}

private struct DiskRows: View {
    @Environment(Store.self) private var store
    let disk: ExternalDisk

    private var volumes: [DiskVolume] { store.disks.volumes(of: disk) }
    /// 只有一个卷时，盘和卷是一回事，合成一行
    private var only: DiskVolume? { volumes.count == 1 && volumes[0].mountPoint != nil ? volumes[0] : nil }

    var body: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(only.map { L($0.title) } ?? title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle).help(L("硬盘型号：\(disk.name)"))
                Text(only.map(note) ?? L("整块盘 \(Fmt.bytes(disk.bytes))")).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            .contentShape(Rectangle())
            .onTapGesture { if let mount = only?.mountPoint { store.openFolder(mount) } }
            Spacer()
            Button(L("推出")) { store.disks.eject(disk) }.buttonStyle(InlineButtonStyle())
            Button(L("格式化…")) { store.disks.openFormat(disk) }.buttonStyle(InlineButtonStyle()).disabled(store.disks.isBusy)
        }
        .frame(height: 36)
        .padding(.horizontal, PanelMetrics.inset)
        ForEach(only == nil ? volumes : []) { v in
            Row(mark: v.mountPoint == nil ? .locked : .drive, title: L(v.title), note: note(v), bytes: v.used ?? 0, path: v.mountPoint) {
                if let mount = v.mountPoint { store.openFolder(mount) }
            }
        }
    }

    /// 型号多半是硬盘盒里芯片的名字，用户认不出来，用最大那个卷的名字
    private var title: String {
        disk.volumes.filter { !$0.name.isEmpty }.max { ($0.used ?? 0) < ($1.used ?? 0) }.map { $0.name + L(" 硬盘") } ?? disk.name
    }

    private func note(_ v: DiskVolume) -> String {
        guard v.mountPoint != nil else { return v.format + L("，没有挂载") }
        return [v.format, v.free.map { L("可用 \(Fmt.bytes($0))") }].compactMap { $0 }.joined(separator: L("，"))
    }
}

private struct MovedItemRow: View {
    @Environment(Store.self) private var store
    let row: DisksModel.MovedRow

    var body: some View {
        Row(mark: row.canReturn ? Mark(store.disks.returning.contains(row.id)) : .locked, title: row.item.name, note: note,
            bytes: row.item.bytes, path: row.item.path) { store.disks.toggleReturn(row) }
    }

    private var note: String {
        let place = row.item.volumeName.isEmpty ? L("硬盘") : row.item.volumeName
        switch row.state {
        case .linked: return L("在 \(place)，原位置照常能打开")
        case .offline: return L("在 \(place)，硬盘没接")
        case .replaced: return L("被换成了新文件夹，会重新搬走")
        case .broken(let reason): return reason
        }
    }
}

private struct DisksAction: View {
    @Environment(Store.self) private var store
    private var model: DisksModel { store.disks }

    var body: some View {
        Group {
            if let work = model.work {
                WorkRow(work: work)
            } else if let outcome = model.outcome {
                ActionRow(symbol: outcome.good ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                          symbolColor: outcome.good ? .green : .orange, title: outcome.title, detail: outcome.detail) {
                    Button { model.clearOutcome() } label: { Text(L("完成")).padding(.horizontal, 14) }
                        .buttonStyle(GlassButtonStyle())
                }
                .help(outcome.detail)
            } else if !model.returningRows.isEmpty {
                let rows = model.returningRows
                ActionRow(title: Fmt.bytes(rows.reduce(0) { $0 + $1.item.bytes }), detail: L("已选 \(rows.count) 项，搬回原位置")) {
                    Button { model.moveBack() } label: { Text(L("搬回电脑")).padding(.horizontal, 14) }
                        .buttonStyle(GlassButtonStyle(tint: .accentColor))
                }
            } else {
                ActionRow(title: L("搬到硬盘"), detail: model.targetProblem ?? L("原位置留下链接")) {
                    Button { model.choose() } label: { Text(L("选择")).padding(.horizontal, 20) }
                        .buttonStyle(GlassButtonStyle(tint: .accentColor))
                        .disabled(model.target == nil)
                }
                .help(model.targetProblem ?? L("照原来的路径就能打开"))
            }
        }
        .animation(.snappy(duration: 0.25), value: model.outcome)
    }
}

private struct WorkRow: View {
    @Environment(Store.self) private var store
    let work: DisksModel.Work

    var body: some View {
        switch work {
        case .moving(let name, let index, let count, let back, let p):
            ActionRow(title: title(p, count > 1 ? "\(index)/\(count) " : ""), detail: "", progress: p.total > 0 ? Double(p.done) / Double(p.total) : 0) {
                Button { store.disks.cancelMove() } label: { Text(L("取消")).padding(.horizontal, 14) }
                    .buttonStyle(GlassButtonStyle()).disabled(p.phase == .finishing)
            }
            .help(L("\(back ? "正在搬回" : "正在搬走")\(name)"))
        case .cancelling: spinner(L("正在停下"), L("原件不会动"))
        case .quitting(let names): spinner(L("正在退出应用"), names)
        case .ejecting(let name): spinner(L("正在推出"), name)
        case .formatting(let name): spinner(L("正在格式化"), L("\(name)，不要拔掉"))
        }
    }

    private func title(_ p: MoveProgress, _ count: String) -> String {
        switch p.phase {
        case .checking: return L("\(count)正在检查")
        case .copying: return L("\(count)正在复制 \(Fmt.bytes(p.done))")
        case .comparing: return L("\(count)正在比对 \(Fmt.bytes(p.done))")
        case .finishing: return L("\(count)正在换成链接")
        }
    }

    private func spinner(_ title: String, _ detail: String) -> some View {
        ActionRow(title: title, detail: detail) {
            ProgressView().controlSize(.small).frame(width: PanelMetrics.actionHeight).glassCapsule(height: PanelMetrics.actionHeight)
        }
    }
}

// MARK: - 搬到硬盘

struct MovePage: View {
    @Environment(Store.self) private var store
    @State private var showsLocked = false
    private var model: DisksModel { store.disks }

    var body: some View {
        Module(maxHeight: 412) {
            overview
        } content: {
            if model.confirming { review } else { list }
        }
        .id(model.confirming)   // 换内容时回到最上面，提醒才看得到
        action
    }

    /// 确认时只列勾上的，可能是合同、证件的放在最前
    @ViewBuilder
    private var review: some View {
        let important = model.chosenPrivate, busy = model.chosenBusy, rest = model.chosen.filter { !$0.isPrivate && !$0.needsQuit }
        if !busy.isEmpty {
            SectionTitle(title: L("要先退出应用"))
            if model.quitting == nil { Note(text: L("正在查看是哪些应用…")) }
            else if model.quitNames.isEmpty { Note(text: L("应用已经退出了")) }
            else { Note(text: L("会强制退出 \(model.quitNames.joined(separator: "、"))，没保存的内容会丢失。搬完后重新打开。"), color: .red) }
            ForEach(busy) { CandidateRow(candidate: $0) }
            if !rest.isEmpty || !important.isEmpty { SectionDivider() }
        }
        if !important.isEmpty {
            SectionTitle(title: L("可能有合同或证件"))
            Note(text: L("搬走后，硬盘上就是唯一一份。"), color: .red)
            ForEach(important) { CandidateRow(candidate: $0) }
            if !rest.isEmpty { SectionDivider() }
        }
        if !rest.isEmpty {
            SectionTitle(title: L("要搬走的"))
            ForEach(rest) { CandidateRow(candidate: $0) }
        }
        Note(text: L("有脚本往里面移动文件的，先别搬：换了盘，改名会失败。"))
    }

    @ViewBuilder
    private var list: some View {
        SectionTitle(title: L("搬到 \(model.target?.title ?? "硬盘")")) { controls }
        if model.candidates == nil { LoadingRows(height: Row.tall) }
        else if model.allCandidates.isEmpty { empty }
        ForEach(Self.sections(model.allCandidates), id: \.title) { section in
            SectionTitle(title: section.title) {
                if section.items.contains(where: \.needsQuit) {
                    Button(L("强制退出并搬…")) { model.askQuitAndMove() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.accentColor)
                }
                if section.items.contains(where: \.isKeptByUser) { keepButton }
            }
            ForEach(section.items) { CandidateRow(candidate: $0) }
        }
        // 还没设置过的，也要有地方点
        if model.candidates != nil, !model.allCandidates.contains(where: \.isKeptByUser) { SectionTitle(title: L("留在 Mac")) { keepButton } }
        let locked = Self.locked(model.allCandidates)
        if !locked.isEmpty {
            Button { withAnimation(.snappy(duration: 0.2)) { showsLocked.toggle() } } label: {
                HStack(spacing: 4) {
                    Text(L("另有 \(locked.count) 项要留在原处")).font(.system(size: 11, weight: .semibold))
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(showsLocked ? 90 : 0))
                    Spacer()
                }
                .foregroundStyle(.secondary).frame(height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.horizontal, PanelMetrics.inset)
            if showsLocked { ForEach(locked) { CandidateRow(candidate: $0) } }
        }
        if model.candidates != nil {
            Note(text: L("搬走应用数据后，应用第一次打开时，系统可能询问是否允许访问“可移除的宗卷”。"))
        }
    }

    /// 按建议分段，建议搬的在最前。「留在 Mac」只放用户自己设置的，缓存单独一栏
    static func sections(_ all: [MoveCandidate]) -> [(title: String, items: [MoveCandidate])] {
        let others = all.filter { !$0.isCache && !$0.isKeptByUser }
        return [(L("建议搬"), others.filter { $0.advice.verdict == .move }), (L("退出应用后再搬"), others.filter { $0.advice.verdict == .busy }),
                (L("可以搬，你来决定"), others.filter { $0.advice.verdict == .stay }), (L("缓存和编译产物"), all.filter { $0.isCache && !$0.isKeptByUser }),
                (L("留在 Mac"), all.filter(\.isKeptByUser))].filter { !$0.1.isEmpty }
    }

    /// 命令行工具、系统的、应用更新要用的。搬了会影响使用，收起来，想看原因再点开
    static func locked(_ all: [MoveCandidate]) -> [MoveCandidate] {
        all.filter { !$0.isCache && !$0.isKeptByUser && [.locked, .kept].contains($0.advice.verdict) }
    }

    private var controls: some View {
        HStack(spacing: 8) {
            if model.refining { ProgressView().controlSize(.mini).help(L("正在更新")) }
            if model.targets.count > 1 {
                Menu {
                    ForEach(model.targets) { v in Button(L(v.title)) { model.targetID = v.id } }
                } label: {
                    Text(L("换一个")).font(.system(size: 11))
                }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L("搬到哪个卷"))
            }
            Button(L("选文件夹…")) { model.pickFolders() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.accentColor)
        }
    }

    private var keepButton: some View {
        Button(L("设置文件夹…")) { model.openKeep() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.accentColor)
    }

    private var empty: some View {
        Text(L("没有占地方的文件夹")).font(.system(size: 13)).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 80)
    }

    private var overview: some View {
        let free = model.target?.free ?? 0, total = model.target?.total ?? 0, moving = min(model.chosenBytes, free)
        return Overview(value: Fmt.bytes(free), label: L("\(model.target?.title ?? "硬盘") 可用"), color: model.chosenBytes > free ? .red : .primary,
                        legend: moving > 0 ? L("已选 \(Fmt.bytes(model.chosenBytes))") : nil,
                        parts: [(max(0, total - free), AnyShapeStyle(.primary.opacity(0.45))), (moving, AnyShapeStyle(Color.accentColor)),
                                (max(1, free - moving), AnyShapeStyle(.primary.opacity(0.12)))])
    }

    @ViewBuilder
    private var action: some View {
        let count = model.chosen.count, tooBig = model.chosenBytes > model.target?.free ?? 0
        Group {
            if model.candidates == nil, model.picked.isEmpty {
                LoadingAction(title: L("正在找占地方的文件夹"), detail: L("需要几秒"))
            } else if model.confirming {
                ActionRow(title: L("搬走 \(count) 项？"), detail: L("共 \(Fmt.bytes(model.chosenBytes))")) {
                    Button { model.cancelAsk() } label: { Text(L("取消")).padding(.horizontal, 14) }.buttonStyle(GlassButtonStyle())
                    let quits = !model.chosenBusy.isEmpty
                    Button { model.confirmMove() } label: { Text(quits ? L("退出并搬走") : L("搬走")).padding(.horizontal, quits ? 10 : 14) }
                        .buttonStyle(GlassButtonStyle(tint: quits ? .red : .accentColor)).disabled(quits && model.quitting == nil)
                }
            } else {
                ActionRow(title: count == 0 ? L("未选择项目") : Fmt.bytes(model.chosenBytes),
                          detail: tooBig ? L("硬盘空间不够") : count == 0 ? L("勾选后可搬走") : L("已选 \(count) 项，原位置留链接")) {
                    Button { model.askMove() } label: { Text(L("全部搬走")).padding(.horizontal, 14) }
                        .buttonStyle(GlassButtonStyle(tint: .accentColor)).disabled(count == 0 || tooBig)
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: model.confirming)
    }
}

private struct CandidateRow: View {
    @Environment(Store.self) private var store
    let candidate: MoveCandidate

    var body: some View {
        Row(mark: candidate.canSelect ? Mark(store.disks.selection.contains(candidate.id)) : .open, title: L(candidate.title),
            note: candidate.advice.reason, bytes: candidate.bytes, path: candidate.path) {
            if candidate.canSelect { store.disks.toggle(candidate) } else { store.reveal(candidate.path) }
        }
    }
}

// MARK: - 留在 Mac

/// 勾上的文件夹和里面的东西永远不搬
struct KeepPage: View {
    @Environment(Store.self) private var store
    private var model: DisksModel { store.disks }

    var body: some View {
        Module(maxHeight: 440) {
            Text(L("勾上的文件夹会一直留在 Mac，不会搬到硬盘。")).font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, PanelMetrics.inset).padding(.top, 14)
        } content: {
            if let choices = model.keepChoices {
                ForEach(choices) { KeepRow(choice: $0) }
            } else {
                LoadingRows(count: 8)
            }
            if !model.keepProblem.isEmpty { Note(text: model.keepProblem, color: .red) }
        }
        ActionRow(title: model.kept.isEmpty ? L("没有勾选") : L("已勾选 \(model.kept.count) 个"), detail: L("改动立即生效")) {
            Button { model.addKept() } label: { Text(L("其他…")).padding(.horizontal, 14) }.buttonStyle(GlassButtonStyle())
            Button { model.back() } label: { Text(L("完成")).padding(.horizontal, 14) }.buttonStyle(GlassButtonStyle(tint: .accentColor))
        }
    }
}

private struct KeepRow: View {
    @Environment(Store.self) private var store
    let choice: KeepList.Choice
    @State private var hovering = false

    var body: some View {
        let state = store.disks.keptState(choice.rel), mark: Mark = state == .off ? .off : state == .part ? .mixed : .on
        Button { store.disks.toggleKept(choice.rel) } label: {
            HStack(spacing: 8) {
                Image(systemName: mark.symbol).font(.system(size: 15))
                    .symbolRenderingMode(mark.isSelected ? .palette : .monochrome)
                    .foregroundStyle(mark.isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary), Color.accentColor)
                    .frame(width: 18)
                Text(choice.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if state == .inside { Text(L("随上层留下")).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .padding(.leading, 7 + CGFloat(choice.depth) * 18).padding(.trailing, 8)
            .frame(height: 28).contentShape(Rectangle())
            .background(.primary.opacity(hovering && state != .inside ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain).disabled(state == .inside).opacity(state == .inside ? 0.55 : 1)
        .padding(.horizontal, 8).onHover { hovering = $0 }
        .help("~/" + choice.rel)
        .accessibilityAddTraits(mark.isSelected ? .isSelected : [])
    }
}

// MARK: - 格式化

struct FormatPage: View {
    @Environment(Store.self) private var store
    private var model: DisksModel { store.disks }

    var body: some View {
        Module(maxHeight: 440) {
            Overview(value: model.plan.map { Fmt.bytes($0.disk.bytes) }, label: model.plan?.disk.name ?? "",
                     legend: model.plan.map { L("已用 \(Fmt.bytes($0.disk.used))") },
                     parts: [(model.plan?.disk.used ?? 0, AnyShapeStyle(Color.accentColor)),
                             (max(1, (model.plan?.disk.bytes ?? 1) - (model.plan?.disk.used ?? 0)), AnyShapeStyle(.primary.opacity(0.12)))])
        } content: {
            if let plan = model.plan {
                SectionTitle(title: L("会清空"))
                ForEach(plan.disk.volumes) { v in
                    Row(mark: .drive, title: L(v.title), note: v.format, bytes: v.used ?? 0, path: v.mountPoint) {
                        if let mount = v.mountPoint { store.openFolder(mount) }
                    }
                }
                if plan.disk.volumes.isEmpty { Note(text: L("盘上没有认得出来的卷")) }
                Note(text: summary(plan))
                SectionDivider()
                if let refusal = plan.refusal {
                    Note(text: refusal, color: .red)
                    ForEach(plan.moved) { Row(mark: .locked, title: $0.name, bytes: $0.bytes, action: {}) }
                } else {
                    form(plan)
                }
            } else if model.planMissing {
                Note(text: L("读不到这块硬盘")).frame(minHeight: 80)
            } else {
                LoadingRows(count: 4, height: Row.tall)
            }
        }
        if model.plan == nil, !model.planMissing {
            LoadingAction(title: L("正在检查硬盘"), detail: L("看看里面有什么"))
        } else {
            ActionRow(title: L("清空整块硬盘"), detail: model.plan?.refusal == nil ? L("格式化后无法恢复") : L("现在不能格式化")) {
                Button { model.format() } label: { Text(L("格式化")).padding(.horizontal, 20) }
                    .buttonStyle(GlassButtonStyle(tint: .red)).disabled(!model.canFormat)
            }
        }
    }

    private func summary(_ plan: FormatPlan) -> String {
        let files = plan.files.map { L("，约 \($0.formatted(.number.locale(.panel))) 个文件") } ?? ""
        return L("共 \(max(plan.disk.volumes.count, 1)) 个分区，已用 \(Fmt.bytes(plan.disk.used))\(files)，都会删除。")
    }

    @ViewBuilder
    private func form(_ plan: FormatPlan) -> some View {
        @Bindable var model = store.disks
        VStack(alignment: .leading, spacing: 8) {
            field(L("格式")) {
                Picker("", selection: $model.formatKind) { ForEach(FormatKind.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden()
            }
            Text(L(model.formatKind.note)).font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 68)
            field(L("新名称")) { TextField("", text: $model.formatName) }
            if let problem = model.nameProblem { Text(L(problem)).font(.system(size: 11)).foregroundStyle(.red).padding(.leading, 68) }
            field(L("确认")) { TextField("", text: $model.typedName, prompt: Text(L("输入 \(plan.confirmName)"))) }
        }
        .textFieldStyle(.roundedBorder).font(.system(size: 13))
        .padding(.horizontal, PanelMetrics.inset).padding(.vertical, 6)
    }

    private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title).frame(width: 60, alignment: .leading)
            content()
        }
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}
