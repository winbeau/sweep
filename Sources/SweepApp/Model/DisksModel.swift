import AppKit
import Observation
import SweepCore

/// 会碰到硬盘的操作。测试和演示时换成假的
struct DiskServices: Sendable {
    typealias Report = @Sendable (MoveProgress) -> Void

    var disks: @Sendable () -> [ExternalDisk]? = { Disks.external() }
    var recover: @Sendable () -> [String] = { Mover.recover() }
    var unclaimed: @Sendable ([DiskVolume]) -> [String] = {
        MovedItems.unclaimed(on: $0, includingDocuments: UserDefaults.standard.bool(forKey: Store.readsDocuments))
    }
    var claim: @Sendable ([String], [DiskVolume]) -> Void = { _ = try? MovedItems.claim($0, volumes: $1) }
    /// 数据库里存着的，用来立刻显示
    var stored: @Sendable () -> [MoveCandidate] = { MoveAdvisor.stored() }
    /// 去掉已经不在的，和刚设置成留在 Mac 的
    var current: @Sendable ([MoveCandidate]) -> [MoveCandidate] = { MoveAdvisor.current($0) }
    /// 只重新量变过的
    var candidates: @Sendable ([ScanItem]) -> [MoveCandidate] = { MoveAdvisor.candidates(items: $0) }
    /// 全部重新量，后台每天一次
    var remeasured: @Sendable ([ScanItem]) -> [MoveCandidate] = { MoveAdvisor.remeasured(items: $0) }
    var moveOut: @Sendable (String, DiskVolume, MoveControl, @escaping Report) -> Result<MovedItem, Error> = {
        Mover.moveOut($0, to: $1, control: $2, progress: $3)
    }
    var moveBack: @Sendable (MovedItem, MoveControl, @escaping Report) -> Result<Void, Error> = { Mover.moveBack($0, control: $1, progress: $2) }
    var holders: @Sendable ([String]) -> [AppQuit.Target] = { AppQuit.targets($0) }
    /// 返回没能退出的
    var quit: @Sendable ([String]) -> [String] = { AppQuit.quit($0) }
    var reopen: @MainActor @Sendable ([String]) -> Void = { AppQuit.reopen($0) }
    var eject: @Sendable (ExternalDisk) -> String? = { disk in
        ExternalMounts.whileLeaving(Set(disk.volumes.compactMap(\.uuid))) { DiskEject.eject(disk) }
    }
    var plan: @Sendable (_ disk: String, _ search: Bool) -> FormatPlan? = {
        DiskFormatter.plan($0, pinned: Set(ExternalMounts.entries().map(\.volume)),
                           documents: UserDefaults.standard.bool(forKey: Store.readsDocuments), search: $1)
    }
    var format: @Sendable (FormatPlan, String, FormatKind, String) -> String? = {
        DiskFormatter.format($0, typed: $1, as: $2, name: $3, pinned: Set(ExternalMounts.entries().map(\.volume)))
    }
}

/// 「硬盘」页的状态。读硬盘、搬文件都在后台，这里只收结果；面板关掉后照样继续。
@MainActor @Observable
final class DisksModel {
    enum Screen: Equatable {
        case choose, format, keep
        var title: String { switch self { case .choose: return "搬到硬盘"; case .format: return "格式化"; case .keep: return "留在 Mac" } }
    }

    enum Work: Equatable {
        case moving(name: String, index: Int, count: Int, back: Bool, progress: MoveProgress)
        case cancelling
        case quitting(String)
        case ejecting(String)
        case formatting(String)
    }

    struct Skipped: Identifiable, Equatable { let id: String; let name: String; let reason: String; let bytes: Int64 }
    struct Outcome: Equatable { let title: String; let detail: String; let good: Bool }
    struct MovedRow: Identifiable, Equatable {
        let item: MovedItem
        let state: MovedState
        var id: String { item.id }
        var canReturn: Bool { state != .offline }
    }

    /// nil 是还没读过
    private(set) var disks: [ExternalDisk]?
    private(set) var moved: [MovedRow] = []
    private(set) var kept: [String] = []
    private(set) var keepProblem = ""
    /// 勾选「留在 Mac」时列出来的文件夹；nil 是还在读
    private(set) var keepChoices: [KeepList.Choice]?
    /// 每次后台扫描之后，把建议搬的自动搬走，被换掉的链接重新建好
    private(set) var autoMove = false
    /// 上次有没有硬盘。沿用它，免得标签页过一会才冒出来
    private(set) var wasShown = false

    private(set) var screen: Screen?
    private(set) var work: Work?
    private(set) var outcome: Outcome?
    private(set) var skipped: [Skipped] = []
    /// 放着应用数据、由 Sweep 自动挂载的卷
    private(set) var pinned = Set<String>()

    /// 要列出来的卷。替应用单独划的（比如放微信旧文件的）和别的卷在同一块盘上、共用空间，
    /// 单独列出来像是多了一块硬盘，连好了就不列；没连上时列出来，用户才知道哪里不对
    func volumes(of disk: ExternalDisk) -> [DiskVolume] { Self.volumes(of: disk, pinned: pinned) }

    static func volumes(of disk: ExternalDisk, pinned: Set<String>) -> [DiskVolume] {
        let own = disk.volumes.filter { v in v.mountPoint == nil || !(v.uuid.map(pinned.contains) ?? false) }
        return own.isEmpty ? disk.volumes : own
    }
    /// 上次没做完的事的处理结果
    private(set) var notices: [String] = []

    // 搬到硬盘
    var targetID: String?
    private(set) var candidates: [MoveCandidate]?
    private(set) var picked: [MoveCandidate] = []
    private(set) var selection = Set<String>()
    private(set) var refining = false
    private(set) var confirming = false
    /// 确认时告诉用户会退出谁；nil 是还在查
    private(set) var quitting: [AppQuit.Target]?
    /// 用户自己动过勾选的，模型改了建议也不替他改回去
    @ObservationIgnored private var touched = Set<String>()
    @ObservationIgnored private var round = 0
    @ObservationIgnored private var loadedAt = Date.distantPast

    /// 勾上准备搬回的
    private(set) var returning = Set<String>()

    // 格式化
    private(set) var plan: FormatPlan?
    private(set) var planMissing = false
    var formatKind = FormatKind.apfs
    var formatName = ""
    var typedName = ""

    @ObservationIgnored weak var store: Store?
    /// 选完文件夹后把面板重新打开
    @ObservationIgnored var presentPanel: () -> Void = {}
    @ObservationIgnored private let services: DiskServices
    @ObservationIgnored private var control: MoveControl?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var reloading = false
    @ObservationIgnored private var reloadQueued = false
    /// 已经为哪些卷找过链接。要翻一遍家目录，每次接上只找一回
    @ObservationIgnored private var searched = Set<DiskVolume.ID>()
    /// 这个实例管的家目录，和 Store 里的作用一样
    @ObservationIgnored private let home = Paths.home

    init(services: DiskServices = DiskServices()) {
        self.services = services
        if !Demo.isOn { wasShown = UserDefaults.standard.bool(forKey: Self.shownKey); autoMove = UserDefaults.standard.bool(forKey: Self.autoKey) }
    }

    private static let shownKey = "sweepShowsDisks"
    static let autoKey = "sweepAutoMove", autoDateKey = "sweepAutoMoveDate"

    // MARK: 派生

    /// 没有外置硬盘、也没有搬走过东西时，不出现这一页
    var isRelevant: Bool { work != nil || !moved.isEmpty || (disks.map { !$0.isEmpty } ?? wasShown) }
    var isLoading: Bool { disks == nil }
    var isBusy: Bool { work != nil }

    var targets: [DiskVolume] { MovedItems.usable((disks ?? []).flatMap(\.volumes)) }
    var target: DiskVolume? { targets.first { $0.id == targetID } ?? MovedItems.defaultVolume(targets, moved: moved.map(\.item)) }
    /// 现在不能搬的原因
    var targetProblem: String? {
        guard target == nil else { return nil }
        guard let disks, !disks.isEmpty else { return "没有接外置硬盘" }
        return disks.contains { $0.volumes.contains { $0.mountPoint != nil && !["apfs", "hfs"].contains($0.fileSystem) } } ? "要先格式化成 APFS" : "没有可用的卷"
    }

    var allCandidates: [MoveCandidate] { picked + (candidates ?? []).filter { c in !picked.contains { $0.id == c.id } } }
    var chosen: [MoveCandidate] { allCandidates.filter { selection.contains($0.id) && $0.canSelect } }
    var chosenBytes: Int64 { chosen.reduce(0) { $0 + $1.bytes } }
    var returningRows: [MovedRow] { moved.filter { returning.contains($0.id) && $0.canReturn } }
    var movedBytes: Int64 { moved.reduce(0) { $0 + $1.item.bytes } }

    // MARK: 读取

    /// 启动时调用一次：收拾上次没做完的，之后跟着硬盘插拔更新
    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let mounted = note.name == NSWorkspace.didMountNotification
                MainActor.assumeIsolated { mounted ? self?.recover() : (); self?.reload() }
            }
        }
        recover()
        reload()
    }

    /// 上次没做完的收拾好。可能要完整比对一遍，和读硬盘分开，不耽误页面显示
    private func recover() {
        guard !Demo.isOn, work == nil else { return }   // 正在搬的不是没做完的
        let services = services
        Task {
            let found = await Task.detached(priority: .utility) { services.recover() }.value
            guard home == Paths.home else { return }
            for n in found where !notices.contains(n) { notices.append(n) }
            reload()
        }
    }

    func reload() {
        guard !Demo.isOn else { return }
        guard !reloading else { reloadQueued = true; return }
        reloading = true
        let services = services
        Task {
            let (found, rows, kept) = await Task.detached(priority: .userInitiated) {
                MovedItems.forgetReturned()
                return (services.disks(), MovedItems.load().map { MovedRow(item: $0, state: MovedItems.state(of: $0)) }, KeepList.load())
            }.value
            reloading = false
            guard home == Paths.home else { return }
            disks = found ?? disks ?? []
            moved = rows.sorted { $0.item.bytes > $1.item.bytes }
            self.kept = kept
            pinned = ExternalMounts.wholeVolumes()
            returning.formIntersection(rows.filter(\.canReturn).map(\.id))
            if isRelevant != wasShown { wasShown = isRelevant; UserDefaults.standard.set(wasShown, forKey: Self.shownKey) }
            if !isRelevant, store?.page == .disks { store?.page = .clean; screen = nil }
            if let plan, screen == .format, !(disks ?? []).contains(where: { $0.id == plan.disk.id }) { back() }
            if reloadQueued { reloadQueued = false; reload() }
            searchLinks()
        }
    }

    private func searchLinks() {
        let volumes = targets
        searched.formIntersection(volumes.map(\.id))
        guard volumes.contains(where: { !searched.contains($0.id) }) else { return }
        searched.formUnion(volumes.map(\.id))
        let services = services
        Task {
            let found = await Task.detached(priority: .utility) { services.unclaimed(volumes) }.value
            guard home == Paths.home, !found.isEmpty else { return }
            // 手工搬过的直接记下来。只是登记，不动文件，不用问用户
            await Task.detached(priority: .utility) { services.claim(found, volumes) }.value
            reload()
        }
    }

    func panelWillShow() { confirming = false; typedName = "" }

    func clearOutcome() { outcome = nil; skipped = []; notices = [] }

    /// 从下一层退回来；已经在最外层时返回 false
    @discardableResult
    func back() -> Bool {
        if confirming { confirming = false; return true }
        guard screen != nil else { return false }
        screen = nil
        plan = nil
        typedName = ""
        return true
    }

    // MARK: 选要搬的

    func choose() {
        guard target != nil, !isBusy else { return }
        clearOutcome()
        screen = .choose
        loadCandidates()
    }

    private func loadCandidates() {
        guard !Demo.isOn else { return }
        round += 1
        let round = round, items = store?.items ?? [], services = services
        picked = []
        selection = []
        touched = []
        // 刚看过的直接用；看过一阵的先显示着，后台只更新变过的
        if let old = candidates {
            show(services.current(old))
            if Date().timeIntervalSince(loadedAt) < 60 { return }
        }
        refining = true
        Task {
            if candidates == nil {
                let quick = await Task.detached(priority: .userInitiated) { services.stored() }.value
                guard round == self.round, home == Paths.home else { return }
                if !quick.isEmpty { show(withReplaced(quick)) }
            }
            let raw = await Task.detached(priority: .userInitiated) { services.candidates(items) }.value
            guard round == self.round, home == Paths.home else { return }
            let found = withReplaced(raw)
            loadedAt = .now
            // 正在确认的时候不改列表，免得用户看着的东西变了
            guard !isBusy, !confirming else { refining = false; return }
            show(found)
            guard store?.usesModel == true else { refining = false; return }
            let refined = await MoveAdvisor.refine(found)
            refining = false
            guard round == self.round, !refined.isEmpty, !isBusy, !confirming else { return }
            show(MoveAdvisor.merge(found, refined))
        }
    }

    /// 链接被应用换成了新文件夹的，排在最前面，建议重新搬走
    private func withReplaced(_ all: [MoveCandidate]) -> [MoveCandidate] {
        let again = moved.filter { $0.state == .replaced }.map(\.item)
        let paths = Set(again.map(\.path))
        return again.map { MoveCandidate(path: $0.path, title: $0.name, kind: .folder, bytes: $0.bytes, modified: nil, advice: MoveAdvice(.move, "链接被换成了新文件夹")) }
            + all.filter { !paths.contains($0.path) }
    }

    /// 可能是合同、证件的，确认时单独列出来
    var chosenPrivate: [MoveCandidate] { chosen.filter(\.isPrivate) }

    /// 建议搬的默认勾上；大多是文档又看不准的，留给用户自己勾
    private func show(_ found: [MoveCandidate]) {
        candidates = found
        for c in found where !touched.contains(c.id) {
            if c.isSuggested { selection.insert(c.id) } else { selection.remove(c.id) }
        }
    }

    func toggle(_ c: MoveCandidate) {
        guard c.canSelect else { return }
        touched.insert(c.id)
        selection.formSymmetricDifference([c.id])
        confirming = false
    }

    func pickFolders() {
        ask("选要搬到硬盘的文件夹", files: true) { [self] paths in
            let known = Set(picked.map(\.id))
            Task {
                let found = await Task.detached(priority: .userInitiated) { paths.filter { !known.contains($0) }.map(MoveAdvisor.inspect) }.value
                picked = found + picked
                for c in found where c.canSelect { touched.insert(c.id); selection.insert(c.id) }
            }
        }
    }

    private func ask(_ message: String, files: Bool, _ then: @escaping ([String]) -> Void) {
        guard !Demo.isOn else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = files
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        panel.showsHiddenFiles = true
        panel.message = L(message)
        panel.prompt = L("选择")
        panel.directoryURL = URL(fileURLWithPath: Paths.home)
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [self] answer in
            presentPanel()
            if answer == .OK { then(panel.urls.map(\.path)) }
        }
    }

    // MARK: 搬

    func askMove() {
        guard !chosen.isEmpty, !isBusy else { return }
        confirming = true
        quitting = nil
        let paths = chosenBusy.map(\.path), services = services
        guard !paths.isEmpty, !Demo.isOn else { return }
        Task {
            let found = await Task.detached(priority: .userInitiated) { services.holders(paths) }.value
            if confirming { quitting = found }
        }
    }

    var chosenBusy: [MoveCandidate] { chosen.filter(\.needsQuit) }
    /// 会退出的程序，同一个应用的多个进程只说一次
    var quitNames: [String] { AppQuit.names(quitting ?? []) }

    /// 把要退出应用才能搬的都勾上，直接到确认
    func askQuitAndMove() {
        for c in allCandidates where c.needsQuit { touched.insert(c.id); selection.insert(c.id) }
        askMove()
    }

    func cancelAsk() { confirming = false }

    func confirmMove() {
        guard confirming, !isBusy, let volume = target else { return }
        let list = chosen, services = services
        confirming = false
        screen = nil
        let busy = list.filter(\.needsQuit).map(\.path)
        guard !busy.isEmpty, !Demo.isOn else { moveOut(list, to: volume, services); return }
        let names = quitNames.joined(separator: "、"), bundles = (quitting ?? []).compactMap(\.bundle)
        clearOutcome()
        work = .quitting(names)
        Task {
            // 没退掉的不用管：搬的时候会再查一遍，还占着的那项会跳过并说明是谁
            _ = await Task.detached(priority: .userInitiated) { services.quit(busy) }.value
            moveOut(list, to: volume, services)
            await task?.value
            services.reopen(bundles)
        }
    }

    private func moveOut(_ list: [MoveCandidate], to volume: DiskVolume, _ services: DiskServices, auto: Bool = false) {
        // 以前搬过的要回到原来那块盘
        let places = Dictionary(moved.map { ($0.item.path, $0.item.volume) }, uniquingKeysWith: { a, _ in a }), targets = targets
        let volumes = list.map { c in targets.first { $0.uuid != nil && $0.uuid == places[c.path] } ?? volume }
        run(list.map { ($0.title, $0.path, $0.bytes) }, back: false, auto: auto) { i, control, report in
            services.moveOut(list[i].path, volumes[i], control, report).map { $0.bytes }
        }
    }

    // MARK: 自动

    func setAutoMove(_ on: Bool) {
        autoMove = on
        guard !Demo.isOn else { return }
        UserDefaults.standard.set(on, forKey: Self.autoKey)
        UserDefaults.standard.removeObject(forKey: Self.autoDateKey)
        if on { syncIfDue() }
    }

    /// 后台扫描完之后调用。一天最多两次；用户正在这一页选东西、或硬盘没接时不动。
    /// 可能是合同证件的、拿不准的，永远不自动搬。
    func syncIfDue() {
        let last = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: Self.autoDateKey))
        guard autoMove, !Demo.isOn, !isBusy, screen == nil, target != nil, Date().timeIntervalSince(last) > 11 * 3600 else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Self.autoDateKey)
        let items = store?.items ?? [], services = services
        Task {
            var found = withReplaced(await Task.detached(priority: .utility) { services.remeasured(items) }.value)
            if store?.usesModel == true { found = MoveAdvisor.merge(found, await MoveAdvisor.refine(found)) }
            let list = found.filter { $0.isSuggested && !$0.isPrivate }
            guard home == Paths.home, autoMove, !isBusy, screen == nil, let volume = target, !list.isEmpty else { return }
            moveOut(list, to: volume, services, auto: true)
        }
    }

    func toggleReturn(_ row: MovedRow) {
        guard row.canReturn, !isBusy else { return }
        returning.formSymmetricDifference([row.id])
        clearOutcome()
    }

    func moveBack() {
        let list = returningRows.map(\.item), services = services
        guard !list.isEmpty, !isBusy else { return }
        returning = []
        run(list.map { ($0.name, $0.path, $0.bytes) }, back: true) { i, control, report in
            services.moveBack(list[i], control, report).map { list[i].bytes }
        }
    }

    /// 一项一项来，不成的跳过并记下原因，不影响后面的
    private func run(_ list: [(name: String, path: String, bytes: Int64)], back: Bool, auto: Bool = false,
                     _ step: @escaping @Sendable (Int, MoveControl, @escaping DiskServices.Report) -> Result<Int64, Error>) {
        clearOutcome()
        if Demo.isOn { Demo.move(self, list, back: back); return }
        let control = MoveControl()
        self.control = control
        work = .moving(name: list[0].name, index: 1, count: list.count, back: back, progress: MoveProgress(.checking))
        task = Task {
            // 搬到一半电脑睡着，外置盘会断开
            let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "正在搬文件")
            var bytes: Int64 = 0, done: [String] = [], failed: [Skipped] = []
            for (i, one) in list.enumerated() {
                if control.isCancelled { break }
                show(MoveProgress(.checking), one.name, i + 1, list.count, back)
                let gate = ProgressGate { p in Task { @MainActor in self.show(p, one.name, i + 1, list.count, back) } }
                let result = await Task.detached(priority: .utility) { step(i, control, gate.report) }.value
                gate.close()
                switch result {
                case .success(let size): bytes += size; done.append(one.path)
                case .failure(let error) where Mover.isCancelled(error): break
                case .failure(let error): failed.append(Skipped(id: one.path, name: one.name, reason: Mover.reason(error), bytes: one.bytes))
                }
            }
            ProcessInfo.processInfo.endActivity(awake)
            finish(back: back, bytes: bytes, done: done, failed: failed, cancelled: control.isCancelled, auto: auto)
        }
    }

    private func show(_ p: MoveProgress, _ name: String, _ index: Int, _ count: Int, _ back: Bool) {
        // 晚到的进度不能盖掉后面的状态
        guard case .moving(_, let now, _, _, let old) = work, index >= now else { return }
        if index == now, old.phase == p.phase, p.done < old.done { return }
        work = .moving(name: name, index: index, count: count, back: back, progress: p)
    }

    func finish(back: Bool, bytes: Int64, done: [String], failed: [Skipped], cancelled: Bool, auto: Bool = false) {
        work = nil
        control = nil
        task = nil
        // 自动搬的时候没搬成，多半是应用开着，下次再试，不拿来打扰用户
        skipped = auto ? [] : failed
        let failed = skipped, verb = back ? "搬回" : auto ? "自动搬走" : "搬走"
        let rest = failed.isEmpty ? "" : "，跳过 \(failed.count) 项"
        outcome = Outcome(title: done.isEmpty ? (cancelled ? "已取消" : "没有\(verb)") : "已\(verb) \(Fmt.bytes(bytes))",
                          detail: done.isEmpty && failed.isEmpty ? "内容没有变" : "\(done.count) 项\(rest)", good: failed.isEmpty)
        if auto, done.isEmpty { outcome = nil }
        guard home == Paths.home else { return }
        candidates?.removeAll { c in done.contains { c.path == $0 || c.path.hasPrefix($0 + "/") } }
        loadedAt = .distantPast
        if !done.isEmpty { store?.contentMoved(done) }
        reload()
    }

    /// 停下正在搬的，等它收拾好。已经在换链接的会先做完
    func cancelMove() {
        guard case .moving = work else { return }
        control?.cancel()
        work = .cancelling
    }

    func stop() async {
        cancelMove()
        await task?.value
    }

    // MARK: 推出

    func eject(_ disk: ExternalDisk) {
        switch work {
        case .ejecting, .formatting, .cancelling: return
        default: break
        }
        if Demo.isOn { outcome = Outcome(title: "已推出", detail: "可以拔掉硬盘了", good: true); return }
        let services = services
        Task {
            await stop()
            clearOutcome()
            work = .ejecting(disk.name)
            let problem = await Task.detached(priority: .userInitiated) { services.eject(disk) }.value
            work = nil
            outcome = problem.map { Outcome(title: "没有推出", detail: $0, good: false) } ?? Outcome(title: "已推出", detail: "可以拔掉硬盘了", good: true)
            reload()
        }
    }

    // MARK: 格式化

    func openFormat(_ disk: ExternalDisk) {
        guard !isBusy else { return }
        clearOutcome()
        plan = nil
        planMissing = false
        formatKind = .apfs
        formatName = ""
        typedName = ""
        screen = .format
        if Demo.isOn { show(Demo.plan(disk)); return }
        let services = services
        Task {
            let plan = await Task.detached(priority: .userInitiated) { services.plan(disk.id, true) }.value
            guard screen == .format else { return }
            show(plan)
        }
    }

    func show(_ new: FormatPlan?) {
        plan = new
        planMissing = new == nil
        formatName = new?.confirmName ?? ""
    }

    var nameProblem: String? { formatKind.problem(name: formatName) }
    var canFormat: Bool {
        guard let plan, plan.refusal == nil, !isBusy else { return false }
        return typedName == plan.confirmName && nameProblem == nil
    }

    func format() {
        guard canFormat, let plan else { return }
        let typed = typedName, kind = formatKind, name = formatName, services = services
        screen = nil
        self.plan = nil
        typedName = ""
        if Demo.isOn { outcome = Outcome(title: "已格式化", detail: "\(name)，\(kind.title)", good: true); return }
        work = .formatting(plan.disk.name)
        task = Task {
            let problem = await Task.detached(priority: .userInitiated) { services.format(plan, typed, kind, name) }.value
            work = nil
            task = nil
            outcome = problem.map { Outcome(title: "未能格式化", detail: $0, good: false) }
                ?? Outcome(title: "已格式化", detail: "\(name)，\(kind.title)", good: true)
            reload()
        }
    }

    // MARK: 留在 Mac

    /// 从设置里点进来，列出文件夹给用户勾
    func openKeep() {
        guard !isBusy else { return }
        store?.showSettings = false
        store?.browser = nil
        store?.page = .disks
        screen = .keep
        if !Demo.isOn { loadChoices() }
    }

    private func loadChoices() {
        Task {
            let found = await Task.detached(priority: .userInitiated) { KeepList.choices() }.value
            if home == Paths.home { keepChoices = found }
        }
    }

    enum Kept { case on, off, part, inside }
    /// 自己勾了、没勾、里面有勾的、跟着上层一起留下
    func keptState(_ rel: String) -> Kept {
        if kept.contains(rel) { return .on }
        if kept.contains(where: { rel.hasPrefix($0 + "/") }) { return .inside }
        return kept.contains { $0.hasPrefix(rel + "/") } ? .part : .off
    }

    func toggleKept(_ rel: String) {
        let on = kept.contains(rel)
        if Demo.isOn { kept = on ? kept.filter { $0 != rel } : (kept + [rel]).sorted(); return }
        editKept { on ? KeepList.remove(rel) : KeepList.add(Paths.home + "/" + rel) }
    }

    func addKept() {
        ask("选要留在 Mac 的文件夹", files: false) { [self] paths in
            openKeep()
            editKept { paths.compactMap(KeepList.add).first }
            loadChoices()
        }
    }

    private func editKept(_ change: @escaping @Sendable () -> String?) {
        guard !Demo.isOn else { return }
        Task {
            let (problem, kept) = await Task.detached(priority: .userInitiated) { (change(), KeepList.load()) }.value
            loadedAt = .distantPast   // 留在 Mac 的变了，下次点开要更新
            keepProblem = problem ?? ""
            self.kept = kept
        }
    }

    // MARK: 演示数据入口

    func loadDemo(disks: [ExternalDisk], moved: [MovedRow], candidates: [MoveCandidate], kept: [String]) {
        self.disks = disks
        self.moved = moved
        self.kept = kept
        keepChoices = ["Papers", "Documents", "Documents/证件", "Documents/课程", "Developer", "Developer/tiny-shell", "Developer/pixel-forge", "Pictures"]
            .map { KeepList.Choice(rel: $0, depth: $0.contains("/") ? 1 : 0) }
        show(candidates)
    }
    func demoWork(_ work: Work?) { self.work = work; screen = nil }
    func demoMoved(_ rows: [MovedRow], gone: Set<String>) {
        moved = rows
        candidates?.removeAll { gone.contains($0.id) }
        selection.subtract(gone)
    }
}

/// 进度来得很密，隔一会儿才交给界面一次
private final class ProgressGate: @unchecked Sendable {
    private let lock = NSLock(), send: @Sendable (MoveProgress) -> Void
    private var last = Date.distantPast, phase: MoveProgress.Phase?, closed = false

    init(_ send: @escaping @Sendable (MoveProgress) -> Void) { self.send = send }

    @Sendable func report(_ p: MoveProgress) {
        let pass = lock.withLock { () -> Bool in
            guard !closed, p.phase != phase || Date().timeIntervalSince(last) > 0.1 else { return false }
            last = Date(); phase = p.phase
            return true
        }
        if pass { send(p) }
    }

    func close() { lock.withLock { closed = true } }
}
