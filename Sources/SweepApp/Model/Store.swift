import AppKit
import Observation
import SweepCore

/// 面板的全部状态。耗时的事（扫描、删除、读配置）都在后台线程做，这里只收结果。
@MainActor @Observable
final class Store {
    enum Page: Hashable { case clean, wechat, files, disks }

    enum CleanState: Equatable {
        case idle
        case confirming
        case running(done: Int, total: Int)
        case finished(String, failures: [String])
    }

    enum WeChatAccess: String { case missing, blocked, ready }

    // 扫描结果
    private(set) var items: [ScanItem] = []
    private(set) var groups: [ScanGroup] = []
    private(set) var freeBytes: Int64 = 0
    private(set) var totalBytes: Int64 = 0
    private(set) var lastScan: Date?
    private(set) var scanning = false

    // 清理
    private(set) var selection = Set<String>()
    private(set) var selectedBytes: Int64 = 0
    private(set) var cleanState = CleanState.idle

    // 微信
    private(set) var wechat: WeChatPlan?
    private(set) var wechatAccess = WeChatAccess.missing
    /// 要先退出微信才能继续时，问用户的那一步
    enum QuitStep { case asking, quitting, failed }
    private(set) var quitStep: QuitStep?
    @ObservationIgnored private var afterQuit: (() -> Void)?
    @ObservationIgnored var demoWeChatRunning = false
    private(set) var wechatBusy = false
    private(set) var wechatMessage = ""
    private(set) var wechatDetail = ""
    /// 勾了哪些类别。只记在内存里：聊天内容不该因为上次勾过就一直勾着。
    var wechatChoice = WeChatChoice()
    private(set) var quarantine: [QuarantineBatch] = []

    // 模型
    private(set) var config = AIConfig()
    private(set) var models: [String] = []
    private(set) var modelStatus = ""
    private(set) var connecting = false
    @ObservationIgnored private var fetching: Task<Void, Never>?
    /// 用户同不同意把文件名发给模型；nil 是还没问过
    private(set) var sharesNames: Bool?
    private(set) var groupNotes: [String: String] = [:]
    var modelReady: Bool { config.isUsable }

    // 设置
    private(set) var scheduleHour = 5
    private(set) var scheduleMinute = 0
    /// 隔离区里的文件放满几天后自动删除，0 为从不
    private(set) var quarantineDays = 30
    private(set) var launchAtLogin = false
    private(set) var language = Language.chosen

    // 导航
    var page = Page.clean
    var showSettings = false
    /// 正在看的文件列表；nil 时显示标签页
    var browser: FileBrowser?
    let documents = FileBrowser(.documents, title: "文件")
    let disks: DisksModel
    /// 看过的列表留着，再进去时直接显示，不用从头读
    @ObservationIgnored private var browsers: [FileSource: FileBrowser] = [:]
    /// 变了就说明列表要重新读磁盘（手动刷新、还原、没移成）。已知移走了哪些时不用读，直接从列表去掉。
    private(set) var fileEpoch = 0
    /// 正在移动的文件
    @ObservationIgnored private(set) var inFlight = Set<String>()
    /// 每清理一次加一。清理之前开始的扫描，结果是旧的，不能用。
    @ObservationIgnored private var generation = 0
    /// 清理动过、还没重新量的路径
    @ObservationIgnored private var touched = Set<String>()
    @ObservationIgnored private var recordNow = false
    @ObservationIgnored private var measuringFolders = false
    @ObservationIgnored private var measureAgain = false
    @ObservationIgnored private var foldersAt: Date?

    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var userTouchedSelection = false
    @ObservationIgnored private var rescanQueued = false
    @ObservationIgnored let isDemo = Demo.isOn
    /// 这个实例管的家目录。测试会换目录，上一个实例没做完的后台任务不能写到新目录里去。
    @ObservationIgnored private let home = Paths.home
    private var isCurrent: Bool { home == Paths.home }

    init(disks: DisksModel? = nil) {
        self.disks = disks ?? DisksModel()
        self.disks.store = self
        if isDemo { Demo.fill(self); return }
        let defaults = UserDefaults.standard
        scheduleHour = defaults.object(forKey: "sweepScheduleHour") as? Int ?? 5
        scheduleMinute = defaults.object(forKey: "sweepScheduleMinute") as? Int ?? 0
        quarantineDays = defaults.object(forKey: "sweepQuarantineDays") as? Int ?? 30
        sharesNames = defaults.object(forKey: "sweepShareNames") as? Bool
        groupNotes = defaults.dictionary(forKey: "sweepGroupNotes") as? [String: String] ?? [:]
        config = AIConfig.stored() ?? AIConfig()
        // 沿用上次的结果，免得标签页过一会才冒出来
        wechatAccess = defaults.string(forKey: "sweepWeChatAccess").flatMap(WeChatAccess.init) ?? .missing
        if let last = Scanner.loadLast() {
            let usage = Usage.now()
            apply(items: last.items.map { $0.refreshed(usage) }, wechat: last.wechat, date: last.date,
                  free: Sizing.freeBytes(), total: Sizing.totalBytes())
        }
        armTimer()
        refresh(incremental: false, background: lastScan != nil)
    }

    // MARK: 派生

    enum Health { case good, tight, critical }

    var health: Health {
        guard totalBytes > 0 else { return .good }
        let ratio = Double(freeBytes) / Double(totalBytes)
        return ratio < 0.10 ? .critical : ratio < 0.20 ? .tight : .good
    }

    /// 现在就能安全清掉的量（缓存档，不含反复增长的）
    var easyBytes: Int64 { easyItems.reduce(0) { $0 + $1.bytes } }
    private var easyItems: [ScanItem] {
        items.filter { $0.target.tier == .reclaimable && $0.canSelect && !$0.isTreadmill && $0.bytes >= Self.noise }
    }

    /// 比这还小的不值得占一行
    static let noise: Int64 = 10_000_000

    var selectedItems: [ScanItem] { items.filter { selection.contains($0.id) } }

    // MARK: 扫描

    /// 一次都没扫完过，数字还不知道
    var awaitingFirstScan: Bool { lastScan == nil }

    /// 面板出现之前调用，只收拾界面状态，不碰磁盘
    func panelWillShow() {
        guard !isDemo else { return }
        if case .finished = cleanState { cleanState = .idle }
        if cleanState == .confirming { cleanState = .idle }
        clearWeChatMessage()
        if quitStep != .quitting { cancelQuit() }
        (browser ?? (page == .files ? documents : nil))?.reset()
        self.disks.panelWillShow()
        showSettings = false
    }

    /// 面板已经画出来了：先看着旧结果，过期了再悄悄刷新
    func panelDidShow() {
        guard !isDemo else { return }
        (browser ?? (page == .files ? documents : nil))?.refreshIfStale(self)
        dropGoneFolders()
        refreshUsage()
        loadSide()
        if disks.isRelevant { disks.reload() }
        if lastScan.map({ Date().timeIntervalSince($0) > 60 }) ?? true { refresh(incremental: true) }
    }

    /// 大文件夹在其他结果出来之后慢慢量，量完再补上
    private func measureFolders() {
        guard !measuringFolders else { measureAgain = true; return }
        measuringFolders = true
        Task {
            let folders = await Scanner.folders()
            measuringFolders = false
            guard isCurrent else { return }
            // 量的时候又搬动过，这份结果会把搬走的带回来
            if measureAgain { measureAgain = false; measureFolders(); return }
            foldersAt = .now
            items = items.filter { !$0.isFolder } + folders
            regroup()
            disks.syncIfDue()
            if let date = lastScan {
                let last = LastScan(date: date, items: items, wechat: wechat)
                Task.detached(priority: .utility) { [home] in if home == Paths.home { Scanner.saveLast(last, home: home) } }
            }
        }
    }

    /// 大文件夹很久才量一次，期间可能被搬走或删掉。打开面板时看一眼还在不在，不重量大小
    private func dropGoneFolders() {
        let paths = items.filter { $0.target.tier == .resident }.map(\.path)
        Task {
            let gone = await Task.detached(priority: .userInitiated) { Set(paths.filter { !Sizing.isRealFolder($0) }) }.value
            guard !gone.isEmpty, isCurrent else { return }
            items.removeAll { $0.target.tier == .resident && gone.contains($0.path) }
            regroup()
        }
    }

    /// 有没有正在用，过一会就会变，每次打开都重新看
    private func refreshUsage() {
        let old = items
        Task {
            let fresh = await Task.detached(priority: .userInitiated) {
                let usage = Usage.now()
                return old.map { $0.refreshed(usage) }
            }.value
            if items == old, fresh != old { items = fresh; regroup() }
        }
    }

    func rescan() {
        refresh(incremental: false)
        fileEpoch += 1
    }

    private func refresh(incremental: Bool, background: Bool = false) {
        guard !isDemo else { return }
        guard !scanning else {
            if !incremental { rescanQueued = true }
            return
        }
        scanning = true
        let generation = generation, touched = touched
        Task {
            let qos: DispatchQoS.QoSClass = background ? .utility : .userInitiated
            async let scanned = Scanner.scan(incremental: incremental, touched: touched, qos: qos)
            async let plan = Task.detached(priority: background ? .utility : .userInitiated) {
                WeChat.scan(qos: background ? .utility : .userInitiated).plan
            }.value
            let (items, wechat) = await (scanned, plan)
            let (free, total) = await Task.detached { (Sizing.freeBytes(), Sizing.totalBytes()) }.value
            scanning = false
            guard isCurrent else { return }
            guard generation == self.generation else {   // 扫描期间又清理过，这份结果会把删掉的带回来
                refresh(incremental: incremental && !rescanQueued)
                return
            }
            self.touched.subtract(touched)
            let now = Date()
            let everything = items + self.items.filter(\.isFolder)
            apply(items: everything, wechat: wechat, date: now, free: free, total: total)
            // 平时半小时记一次；清理过就立刻记
            let interval: TimeInterval = recordNow ? 0 : 1800
            recordNow = false
            Task.detached(priority: .utility) { [home] in
                guard home == Paths.home else { return }
                Scanner.saveLast(LastScan(date: now, items: everything, wechat: wechat), home: home)
                SweepIndex.record(items: everything, wechat: wechat, free: free, total: total, minInterval: interval, home: home)
            }
            loadSide()
            updateGroupNotes()
            if !incremental || foldersAt == nil { measureFolders() }
            if rescanQueued { rescanQueued = false; refresh(incremental: false) }
            // 看过「文件」页的人多半还会看（也已经给过权限），先在后台读好
            if background, UserDefaults.standard.bool(forKey: Self.readsDocuments), documents.report == nil {
                documents.load(self, qos: .utility)
            }
        }
    }

    /// 清理之后：旧的扫描作废，只重量动过的目录，并更新索引
    private func settle(_ paths: some Sequence<String>) {
        generation += 1
        touched.formUnion(paths)
        recordNow = true
        guard !isDemo else { return }
        refresh(incremental: true)
        loadSide()
    }

    func apply(items: [ScanItem], wechat: WeChatPlan?, date: Date, free: Int64, total: Int64) {
        self.items = items
        self.wechat = wechat
        freeBytes = free
        totalBytes = total
        lastScan = date
        if !userTouchedSelection { selection = Set(easyItems.map(\.id)) }
        regroup()
    }

    private func regroup() {
        groups = ScanGroup.build(items.filter { $0.bytes >= 1_000_000 }).filter { $0.bytes >= Self.noise }
        let selectable = Set(items.lazy.filter(\.canSelect).map(\.id))
        selection.formIntersection(selectable)
        sumSelection()
    }

    /// 面板上的零碎状态，一次性在后台读完
    private func loadSide() {
        Task {
            let side = await Task.detached(priority: .userInitiated) {
                (access: WeChat.isInstalled ? WeChatAccess.ready
                    : WeChat.permissionBlocked() ? .blocked : .missing,
                 free: Sizing.freeBytes(),
                 quarantine: WeChat.quarantined(),
                 login: LoginItem.isInstalled)
            }.value
            guard isCurrent else { return }
            freeBytes = side.free
            wechatAccess = side.access
            UserDefaults.standard.set(side.access.rawValue, forKey: "sweepWeChatAccess")
            if !wechatBusy { quarantine = side.quarantine; purgeExpired() }
            launchAtLogin = side.login
            if page == .wechat && side.access == .missing && quarantine.isEmpty { page = .clean }
        }
    }

    /// 搬到硬盘或搬回来之后：先从列表去掉，再重量动过的地方
    func contentMoved(_ paths: [String]) {
        guard !isDemo else { return }
        items.removeAll { item in paths.contains { item.path == $0 || item.path.hasPrefix($0 + "/") } }
        regroup()
        fileEpoch += 1
        settle(paths)
        measureFolders()
    }

    // MARK: 勾选

    func isSelected(_ group: ScanGroup) -> Bool? {
        let usable = group.items.filter(\.canSelect)
        let n = usable.count { selection.contains($0.id) }
        return n == 0 ? false : n == usable.count ? true : nil
    }

    func toggle(_ item: ScanItem) { toggle([item], on: !selection.contains(item.id)) }

    func toggle(_ group: ScanGroup) { toggle(group.items, on: isSelected(group) != true) }

    func toggle(_ items: [ScanItem], on: Bool) {
        userTouchedSelection = true
        let ids = items.filter(\.canSelect).map(\.id)
        if on { selection.formUnion(ids) } else { selection.subtract(ids) }
        if case .running = cleanState {} else { cleanState = .idle }
        sumSelection()
    }

    private func sumSelection() {
        selectedBytes = selectedItems.reduce(0) { $0 + $1.bytes }
    }

    // MARK: 清理

    func askClean() { if !selection.isEmpty { cleanState = .confirming } }
    func cancelClean() { cleanState = .idle }

    func confirmClean() {
        let chosen = selectedItems.filter(\.canSelect)
        guard cleanState == .confirming, !chosen.isEmpty else { return }
        cleanState = .running(done: 0, total: chosen.count)
        if isDemo { Demo.clean(self, chosen); return }
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Cleaner.clean(items: chosen) { done in
                    Task { @MainActor in self.progress(done, chosen.count) }
                }
            }.value
            finishClean(bytes: result.deletedBytes, failures: result.failed.map { "\($0.0)：\($0.1)" })
            removeFromList(Set(result.deleted.map(\.id)))
            freeBytes += result.deletedBytes   // 先按删掉的量算，重量之后再校正
            settle(chosen.map(\.path))
        }
    }

    private func progress(_ done: Int, _ total: Int) {
        if case .running(let old, _) = cleanState, done > old { cleanState = .running(done: done, total: total) }
    }

    func finishClean(bytes: Int64, failures: [String]) {
        cleanState = .finished(bytes > 0 ? "已删除 \(Fmt.bytes(bytes))" : "未删除任何文件", failures: failures)
        userTouchedSelection = false
    }

    func removeFromList(_ ids: Set<String>) {
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        regroup()
    }

    // MARK: 微信

    var wechatSelectedBytes: Int64 { wechat?.sizes.total(wechatChoice) ?? 0 }

    func toggle(_ category: WeChatCategory) {
        wechatChoice.categories.formSymmetricDifference([category])
        clearWeChatMessage()
    }

    func clearWeChatMessage() { wechatMessage = ""; wechatDetail = "" }

    func cleanWeChat() { afterWeChatQuits { [self] in startCleanWeChat() } }

    private func startCleanWeChat() {
        let choice = wechatChoice
        if isDemo { Demo.cleanWeChat(self, choice); return }
        runWeChat {
            let r = WeChat.clean(choice)
            guard r.ok else { return (("未能清理", "请先退出微信"), []) }
            return (("已移走 \(Fmt.bytes(r.added))", "可在隔离区还原或删除"), r.moved)
        } then: { store, moved in
            if !moved.isEmpty { store.wechatChoice = WeChatChoice(age: choice.age) }
            store.subtract(wechat: moved.map { ($0.category, $0.bytes, $0.modified) })
            store.dropFromLists(Set(moved.map(\.path)))
        }
    }

    var quarantineBytes: Int64 { quarantine.reduce(0) { $0 + $1.bytes } }

    /// 还原和删除都针对整个隔离区；单独还原一批用命令行 `sweep wechat --restore`
    func restoreWeChat() { afterWeChatQuits { [self] in startRestore() } }

    private func startRestore() {
        let batches = quarantine.map(\.id)
        if isDemo { Demo.settle(self, freed: false); return }
        runWeChat {
            if WeChat.isWeChatRunning() { return (("未能还原", "请先退出微信"), []) }
            let results = batches.map { WeChat.restore(batch: $0) }
            let count = results.reduce(0) { $0 + $1.count }
            guard count > 0 else { return (("未能还原", results.allSatisfy(\.ok) ? "原位置已有同名文件" : "找不到文件清单"), []) }
            return (("已还原 \(count) 个文件", WeChat.quarantined().isEmpty ? "隔离区已清空" : "其余文件的原位置已有同名文件"), [])
        } then: { store, _ in store.fileEpoch += 1 }
    }

    func purgeWeChat() {
        let batches = quarantine, bytes = quarantineBytes
        if isDemo { Demo.settle(self, freed: true); return }
        guard !wechatBusy else { return }
        quarantine = []   // 先从界面去掉；没删成的话 loadSide 会把它读回来
        runWeChat {
            let ok = batches.map { WeChat.purge(batch: $0.id) }.allSatisfy { $0 }
            return (ok ? ("已删除 \(Fmt.bytes(bytes))", "空间已释放") : ("未能全部删除", "部分文件无法访问"), [])
        } then: { _, _ in }
    }

    /// 放满设定天数的批次自动删掉。启动、每日扫描和打开面板时检查。
    private func purgeExpired() {
        let old = WeChat.expired(quarantine, days: quarantineDays)
        guard !old.isEmpty, !wechatBusy, quitStep == nil else { return }
        wechatBusy = true
        quarantine.removeAll { old.contains($0) }
        Task {
            let (left, free) = await Task.detached(priority: .utility) {
                old.forEach { _ = WeChat.purge(batch: $0.id) }
                return (WeChat.quarantined(), Sizing.freeBytes())
            }.value
            quarantine = left
            freeBytes = free
            wechatBusy = false
        }
    }

    func showWeChat(_ message: String, _ detail: String) { wechatMessage = message; wechatDetail = detail }

    private func runWeChat(_ work: @escaping @Sendable () -> ((String, String), [WeChatEligible]),
                           then: @escaping (Store, [WeChatEligible]) -> Void) {
        guard !wechatBusy else { return }
        wechatBusy = true
        Task {
            let ((message, detail), moved) = await Task.detached(priority: .userInitiated, operation: work).value
            showWeChat(message, detail)
            wechatBusy = false
            then(self, moved)
            settle([WeChat.dataRoot])
        }
    }

    /// 微信开着时先问一声；允许后退出微信，再接着做刚才的事
    func afterWeChatQuits(_ action: @escaping () -> Void) {
        guard quitStep != .quitting else { return }
        guard isDemo ? demoWeChatRunning : WeChat.isWeChatRunning() else { action(); return }
        afterQuit = action
        quitStep = .asking
    }

    func cancelQuit() { quitStep = nil; afterQuit = nil }

    func allowQuit() {
        guard quitStep == .asking, let action = afterQuit else { return }
        if isDemo { demoWeChatRunning = false; cancelQuit(); action(); return }
        quitStep = .quitting
        WeChat.requestQuit()
        Task {
            for _ in 0..<60 where WeChat.isWeChatRunning() { try? await Task.sleep(for: .milliseconds(250)) }
            guard !WeChat.isWeChatRunning() else { quitStep = .failed; afterQuit = nil; return }
            try? await Task.sleep(for: .milliseconds(500))   // 等它把最后的数据写完
            cancelQuit()
            action()
        }
    }

    // MARK: 文件

    func browse(_ source: FileSource, title: String) {
        let list = browsers[source] ?? FileBrowser(source, title: title)
        browsers[source] = list
        list.reopen(self)
        browser = list
    }

    nonisolated static let readsDocuments = "sweepReadsDocuments"

    /// 点了清理，文件还在路上：先从所有列表里去掉
    func filesWillMove(_ paths: Set<String>) { inFlight = paths; dropFromLists(paths) }

    /// 移完了：数字立刻做减法，再在后台重量动过的目录
    func filesMoved(_ files: [FileEntry], failed: Bool) {
        inFlight = []
        if failed { fileEpoch += 1 }
        guard !files.isEmpty else { return }
        var wechat: [(WeChatCategory, Int64, Int64)] = [], trashed: Int64 = 0
        for f in files {
            if case .wechat(_, let category) = f.origin { wechat.append((category, f.bytes, f.modified)) } else { trashed += f.bytes }
        }
        subtract(wechat: wechat)
        if !isDemo { grow("trash", by: trashed) }
        settle(files.map(\.path) + (trashed > 0 ? [Paths.expand("~/.Trash")] : []))
    }

    private func dropFromLists(_ paths: Set<String>) {
        documents.drop(paths)
        browser?.drop(paths)
        for list in browsers.values where list !== browser { list.drop(paths) }
    }

    private func subtract(wechat files: [(WeChatCategory, Int64, Int64)]) {
        guard !files.isEmpty, let plan = wechat else { return }
        wechat = plan.removing(files.map { (category: $0.0, bytes: $0.1, modified: $0.2) })
        grow("wechat-data", by: -files.reduce(0) { $0 + $1.1 })
    }

    private func grow(_ target: String, by bytes: Int64) {
        guard bytes != 0, let i = items.firstIndex(where: { $0.target.id == target }) else { return }
        let old = items[i]
        items[i] = ScanItem(target: old.target, path: old.path, bytes: max(0, old.bytes + bytes), inUse: old.inUse,
                            treadmill: old.treadmill, blocked: old.blocked)
        regroup()
    }

    func open(_ path: String) {
        guard !isDemo else { return }
        // 微信的图片是加密的 .dat，没有应用能打开，改为在访达中显示
        let url = URL(fileURLWithPath: path)
        if NSWorkspace.shared.urlForApplication(toOpen: url) == nil || url.pathExtension == "dat" { reveal(path) }
        else { NSWorkspace.shared.open(url) }
    }

    // MARK: 模型

    var usesModel: Bool { modelReady && sharesNames == true && !isDemo }

    func setSharesNames(_ on: Bool) {
        sharesNames = on
        guard !isDemo else { return }
        UserDefaults.standard.set(on, forKey: "sweepShareNames")
        if on { updateGroupNotes() }
        else {
            groupNotes = [:]
            UserDefaults.standard.removeObject(forKey: "sweepGroupNotes")
        }
    }

    /// 保存设置里填的内容，不联网
    /// 离开设置页或换模型时存一下，不联网
    func saveModel(_ new: AIConfig) {
        let new = new.cleaned
        guard new != config else { return }
        use(new)
        guard !isDemo else { return }
        Task.detached { new.save() }
    }

    private func use(_ new: AIConfig) {
        if new.baseURL != config.baseURL || new.apiKey != config.apiKey { models = []; modelStatus = "" }
        config = new
    }

    /// 「保存」：写进配置文件，再拉取模型列表，顺便验证地址和密钥
    func saveAndFetchModels(_ new: AIConfig) {
        let new = new.cleaned
        use(new)
        guard !isDemo else { modelStatus = "已保存，\(models.count) 个模型"; return }
        guard new.save() else { modelStatus = "未能保存，配置文件无法写入"; return }
        fetchModels(saved: true)
    }

    func fetchModels(saved: Bool = false) {
        guard !isDemo else { return }
        let config = config, prefix = saved ? "已保存，" : ""
        fetching?.cancel()   // 换了密钥再点一次，以最后一次为准
        connecting = true
        modelStatus = prefix + "正在获取模型…"
        fetching = Task {
            let answer = await AIModels.fetch(config)
            guard !Task.isCancelled else { return }
            connecting = false
            guard config.baseURL == self.config.baseURL, config.apiKey == self.config.apiKey else { modelStatus = ""; return }
            switch answer {
            case .models(let list):
                models = list
                modelStatus = prefix + (list.contains(self.config.model) || list.isEmpty ? "\(list.count) 个模型可用" : "请选择模型")
                updateGroupNotes()
            case .failed(let reason):
                models = []
                modelStatus = prefix + "但" + reason
                if !saved { modelStatus = reason }
            }
        }
    }

    /// 清理页各行的说明。项目没变、一天之内问过，就不再问。
    private func updateGroupNotes() {
        guard usesModel else { return }
        let names = groups.filter { $0.tier.selectable }.map(\.title).sorted()
        let defaults = UserDefaults.standard
        let asked = Date(timeIntervalSince1970: defaults.double(forKey: "sweepGroupNotesDate"))
        guard !names.isEmpty,
              Date().timeIntervalSince(asked) > 86400 || names != defaults.stringArray(forKey: "sweepGroupNotesFor") ?? [] else { return }
        defaults.set(names, forKey: "sweepGroupNotesFor")
        defaults.set(Date().timeIntervalSince1970, forKey: "sweepGroupNotesDate")
        Task {
            let notes = await GroupNotes.fetch(groups)
            guard !notes.isEmpty, usesModel else { return }
            groupNotes.merge(notes) { _, new in new }
            defaults.set(groupNotes, forKey: "sweepGroupNotes")
        }
    }

    // MARK: 设置

    func setSchedule(hour: Int, minute: Int) {
        scheduleHour = hour
        scheduleMinute = minute
        guard !isDemo else { return }
        UserDefaults.standard.set(hour, forKey: "sweepScheduleHour")
        UserDefaults.standard.set(minute, forKey: "sweepScheduleMinute")
        armTimer()
    }

    /// 按墙上时钟定时，睡眠期间错过的会在唤醒后补上；平时不占 CPU
    private func armTimer() {
        timer?.cancel()
        let next = SweepSchedule.nextFire(hour: scheduleHour, minute: scheduleMinute)
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(wallDeadline: .now() + next.timeIntervalSinceNow, leeway: .seconds(60))
        t.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.refresh(incremental: false, background: true)
                self?.armTimer()
            }
        }
        t.resume()
        timer = t
    }

    /// 只记下来，不马上删；下次打开面板或扫描时才按新的时间清
    func setQuarantineDays(_ days: Int) {
        quarantineDays = days
        guard !isDemo else { return }
        UserDefaults.standard.set(days, forKey: "sweepQuarantineDays")
    }

    func setLanguage(_ new: Language) {
        guard new != language else { return }
        Language.chosen = new
        language = new
        // 模型写的说明是原来那种语言，重新要一份
        groupNotes = [:]
        UserDefaults.standard.removeObject(forKey: "sweepGroupNotes")
        UserDefaults.standard.removeObject(forKey: "sweepGroupNotesDate")
        updateGroupNotes()
    }

    func setLaunchAtLogin(_ on: Bool) {
        launchAtLogin = on
        guard !isDemo else { return }
        if on, let exe = Bundle.main.executablePath {
            launchAtLogin = LoginItem.install(executable: exe)
        } else {
            LoginItem.uninstall()
        }
    }

    func quit() {
        // 由 launchd 拉起的话先撤掉任务，否则旧版 plist 会立刻把它重新启动
        if !isDemo, ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == LoginItem.label {
            LoginItem.launchctl("remove", LoginItem.label)
        }
        NSApp.terminate(nil)
    }

    /// 在访达里打开这个文件夹
    func openFolder(_ path: String) {
        if !isDemo { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
    }

    func reveal(_ path: String) {
        guard !isDemo else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: 演示数据入口

    func loadDemo(quarantine: [QuarantineBatch], models: [String]) {
        wechatAccess = .ready
        self.quarantine = quarantine
        self.models = models
        config = AIConfig(model: models.first ?? "", apiKey: "demo")
        modelStatus = "\(models.count) 个模型可用"
        sharesNames = true
        launchAtLogin = true
    }
    func demoProgress(_ done: Int, _ total: Int) { progress(done, total) }
    func demoFreed(_ bytes: Int64) { freeBytes += bytes }
    func demoWeChat(plan: WeChatPlan, quarantine: [QuarantineBatch]) {
        wechat = plan
        self.quarantine = quarantine
    }
}
