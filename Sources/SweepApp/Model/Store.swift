import AppKit
import Observation
import SweepCore

/// 面板的全部状态。耗时的事（扫描、删除、读配置）都在后台线程做，这里只收结果。
@MainActor @Observable
final class Store {
    enum Page: Hashable { case clean, wechat, advice }

    enum CleanState: Equatable {
        case idle
        case confirming
        case running(done: Int, total: Int)
        case finished(String, failures: [String])
    }

    enum WeChatAccess { case missing, blocked, ready }

    // 扫描结果
    private(set) var items: [ScanItem] = []
    private(set) var groups: [ScanGroup] = []
    private(set) var insights: [Insight] = []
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
    private(set) var wechatRunning = false
    private(set) var wechatBusy = false
    private(set) var wechatMessage = ""
    private(set) var quarantine: [QuarantineBatch] = []

    // AI
    private(set) var aiConfigured = false
    private(set) var aiText = ""
    private(set) var aiRunning = false
    private(set) var models: [String] = []
    private(set) var selectedModel = ""

    // 设置
    private(set) var scheduleHour = 5
    private(set) var scheduleMinute = 0
    private(set) var launchAtLogin = false

    // 导航
    var page = Page.clean
    var showSettings = false

    @ObservationIgnored private var timer: DispatchSourceTimer?
    @ObservationIgnored private var userTouchedSelection = false
    @ObservationIgnored private var rescanQueued = false
    @ObservationIgnored let isDemo = Demo.isOn

    init() {
        if isDemo { Demo.fill(self); return }
        let defaults = UserDefaults.standard
        scheduleHour = defaults.object(forKey: "sweepScheduleHour") as? Int ?? 5
        scheduleMinute = defaults.object(forKey: "sweepScheduleMinute") as? Int ?? 0
        if let last = Scanner.loadLast() {
            apply(items: last.items.map { $0.refreshed() }, wechat: last.wechat, date: last.date,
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

    /// 现在就能安全清掉的量（缓存档，不含清了还会长回来的）
    var easyBytes: Int64 { easyItems.reduce(0) { $0 + $1.bytes } }
    private var easyItems: [ScanItem] {
        items.filter { $0.target.tier == .reclaimable && $0.canSelect && !$0.isTreadmill && $0.bytes >= Self.noise }
    }

    /// 比这还小的不值得占一行
    static let noise: Int64 = 10_000_000

    var selectedItems: [ScanItem] { items.filter { selection.contains($0.id) } }

    // MARK: 扫描

    /// 面板打开时调用：先看着旧结果，过期了再悄悄刷新
    func panelWillShow() {
        guard !isDemo else { return }
        if case .finished = cleanState { cleanState = .idle }
        if cleanState == .confirming { cleanState = .idle }
        wechatMessage = ""
        showSettings = false
        items = items.map { $0.refreshed() }
        regroup()
        loadSide()
        if lastScan.map({ Date().timeIntervalSince($0) > 60 }) ?? true { refresh(incremental: true) }
    }

    func rescan() { refresh(incremental: false) }

    private func refresh(incremental: Bool, background: Bool = false) {
        guard !isDemo else { return }
        guard !scanning else {
            if !incremental { rescanQueued = true }
            return
        }
        scanning = true
        Task {
            let qos: DispatchQoS.QoSClass = background ? .utility : .userInitiated
            async let scanned = Scanner.scan(incremental: incremental, qos: qos)
            async let plan = Task.detached(priority: background ? .utility : .userInitiated) {
                WeChat.scan(collectFiles: false, qos: background ? .utility : .userInitiated).plan
            }.value
            let (items, wechat) = await (scanned, plan)
            let (free, total) = await Task.detached { (Sizing.freeBytes(), Sizing.totalBytes()) }.value
            let now = Date()
            apply(items: items, wechat: wechat, date: now, free: free, total: total)
            scanning = false
            Task.detached(priority: .utility) {
                Scanner.saveLast(LastScan(date: now, items: items, wechat: wechat))
                SweepIndex.record(items: items, wechat: wechat, free: free, total: total)
            }
            loadSide()
            if rescanQueued { rescanQueued = false; refresh(incremental: false) }
        }
    }

    func apply(items: [ScanItem], wechat: WeChatPlan?, date: Date, free: Int64, total: Int64) {
        self.items = items
        self.wechat = wechat
        freeBytes = free
        totalBytes = total
        lastScan = date
        insights = Insights.build(items: items, free: free, total: total)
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
                (config: AIConfig.load()?.model,
                 access: WeChat.isInstalled ? WeChatAccess.ready
                    : WeChat.permissionBlocked() ? .blocked : .missing,
                 running: WeChat.isWeChatRunning(),
                 free: Sizing.freeBytes(),
                 quarantine: WeChat.quarantined(),
                 login: LoginItem.isInstalled)
            }.value
            freeBytes = side.free
            aiConfigured = side.config != nil
            if let model = side.config { selectedModel = model }
            wechatAccess = side.access
            wechatRunning = side.running
            quarantine = side.quarantine
            launchAtLogin = side.login
            if page == .wechat && side.access == .missing && quarantine.isEmpty { page = .clean }
        }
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
            rescan()
        }
    }

    private func progress(_ done: Int, _ total: Int) {
        if case .running(let old, _) = cleanState, done > old { cleanState = .running(done: done, total: total) }
    }

    func finishClean(bytes: Int64, failures: [String]) {
        cleanState = .finished(bytes > 0 ? "已清掉 \(Fmt.bytes(bytes))" : "没有清掉任何东西", failures: failures)
        userTouchedSelection = false
    }

    func removeFromList(_ ids: Set<String>) {
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        regroup()
    }

    // MARK: 微信

    func cleanWeChat() {
        runWeChat {
            let r = WeChat.cleanSuggested()
            return r.ok ? "已把 \(Fmt.bytes(r.added))（\(r.count) 个文件）移到隔离区" : "没有执行：请先退出微信"
        }
    }

    func restoreWeChat(_ batch: QuarantineBatch) {
        runWeChat {
            if WeChat.isWeChatRunning() { return "没有执行：请先退出微信" }
            let r = WeChat.restore(batch: batch.id)
            return r.ok ? "已还原 \(r.count) 个文件" : "还原失败：找不到清单"
        }
    }

    func purgeWeChat(_ batch: QuarantineBatch) {
        runWeChat { WeChat.purge(batch: batch.id) ? "已腾出 \(Fmt.bytes(batch.bytes))" : "删除失败" }
    }

    private func runWeChat(_ work: @escaping @Sendable () -> String) {
        guard !wechatBusy else { return }
        if isDemo { wechatMessage = "演示模式，不会动任何文件"; return }
        wechatBusy = true
        Task {
            wechatMessage = await Task.detached(priority: .userInitiated, operation: work).value
            wechatBusy = false
            rescan()
            loadSide()
        }
    }

    func quitWeChat() {
        guard !isDemo else { wechatRunning = false; return }
        NSRunningApplication.runningApplications(withBundleIdentifier: WeChat.bundleID).forEach { $0.terminate() }
        Task {
            for _ in 0..<20 where wechatRunning {
                try? await Task.sleep(for: .milliseconds(250))
                wechatRunning = WeChat.isWeChatRunning()
            }
        }
    }

    // MARK: AI

    func askAI() {
        guard !aiRunning else { return }
        if isDemo { aiText = Demo.aiAnswer; return }
        aiRunning = true
        aiText = ""
        Task {
            let answer = await AIAgent.run(
                prompt: "帮我看看现在能清什么，按能省的空间排序，给出建议和风险。",
                items: items, wechat: wechat ?? .notInstalled)
            aiText = answer ?? "没有拿到回答。检查一下网络，或 \(AI.configPath) 里的地址和密钥。"
            aiRunning = false
        }
    }

    func loadModels() {
        guard !isDemo, aiConfigured else { return }
        Task {
            var list = await AIModels.list()
            if selectedModel.isEmpty { selectedModel = list.first ?? "" }
            if !selectedModel.isEmpty && !list.contains(selectedModel) { list.insert(selectedModel, at: 0) }
            models = list
        }
    }

    func setModel(_ model: String) {
        selectedModel = model
        guard !isDemo else { return }
        Task.detached { AIConfig.saveModel(model) }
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

    func reveal(_ path: String) {
        guard !isDemo else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    // MARK: 演示数据入口

    func loadDemo(quarantine: [QuarantineBatch], models: [String]) {
        wechatAccess = .ready
        aiConfigured = true
        self.quarantine = quarantine
        self.models = models
        selectedModel = models.first ?? ""
        launchAtLogin = true
    }
    func demoProgress(_ done: Int, _ total: Int) { progress(done, total) }
    func demoFreed(_ bytes: Int64) { freeBytes += bytes }
}
