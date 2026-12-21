import Foundation
import Observation
import SweepCore

/// 一份文件列表的状态：有哪些文件、每个文件的建议、勾了哪些。
@MainActor @Observable
final class FileBrowser {
    enum Filter: CaseIterable, Hashable {
        case all, suggested, duplicates
        var title: String {
            switch self {
            case .all: return "全部文件"
            case .suggested: return "建议删除"
            case .duplicates: return "重复文件"
            }
        }
    }
    enum Order: CaseIterable, Hashable {
        case size, date, name
        var title: String {
            switch self {
            case .size: return "按大小"
            case .date: return "从旧到新"
            case .name: return "按名称"
            }
        }
    }

    let source: FileSource
    let title: String
    var filter = Filter.all { didSet { arrange() } }
    var order = Order.size { didSet { arrange() } }

    private(set) var report: FileReport?
    private(set) var rows: [FileEntry] = []
    private(set) var advice: [String: FileAdvice] = [:]
    private(set) var selection = Set<String>()
    private(set) var loading = false
    private(set) var refining = false
    /// 正在后台按名称排序，先显示原来的顺序
    private(set) var sorting = false
    private(set) var busy = false
    private(set) var moving = 0
    private(set) var message = ""
    private(set) var detail = ""
    private(set) var totalBytes: Int64 = 0
    private(set) var suggested: [FileEntry] = []
    private(set) var suggestedBytes: Int64 = 0

    /// 读到的是第几版磁盘状态，以及什么时候读的
    @ObservationIgnored private var epoch = -1
    @ObservationIgnored private var loadedAt = Date.distantPast
    @ObservationIgnored private var reloadQueued = false
    /// 已经提示过「选中」的文件。点过一次就不再反复提示，除非又有新的
    private var offered = Set<String>()

    /// 内容每换一次加一，后台算完时对不上就作废
    @ObservationIgnored private var revision = 0
    /// 读取期间被移走的路径
    @ObservationIgnored private var dropped = Set<String>()
    @ObservationIgnored private var localAdvice: [String: FileAdvice] = [:]
    /// 模型给的建议，盖在本机规则上面
    @ObservationIgnored private var refined: [String: FileAdvice] = [:]
    /// 重复文件 → 它那组里建议保留的一份
    @ObservationIgnored private(set) var keepers: [String: FileEntry] = [:]
    @ObservationIgnored private var refineTask: Task<Void, Never>?
    @ObservationIgnored private var sortTask: Task<Void, Never>?

    init(_ source: FileSource, title: String) { self.source = source; self.title = title }

    var isWeChat: Bool { if case .wechat = source { return true } else { return false } }
    var hasReadableNames: Bool { report?.entries.contains(where: \.hasReadableName) ?? false }
    var duplicateCount: Int { report?.duplicates.reduce(0) { $0 + $1.count - 1 } ?? 0 }

    // MARK: 读取

    /// 别处清理过文件，或者还没读过，就重新读
    func loadIfNeeded(_ store: Store) {
        if source == .documents, !store.isDemo { UserDefaults.standard.set(true, forKey: Store.readsDocuments) }
        if report == nil || epoch != store.fileEpoch { load(store) }
    }

    /// 面板重新打开：收起上次的提示
    func reset() {
        offered = []
        clearMessage()
    }

    /// 从上一层再点进来：列表还在，勾选从头来
    func reopen(_ store: Store) {
        reset()
        if !busy { selection = [] }
        refreshIfStale(store)
    }

    func refreshIfStale(_ store: Store) {
        if report != nil, Date().timeIntervalSince(loadedAt) > 60 { load(store) }
    }

    func load(_ store: Store, qos: QualityOfService = .userInitiated) {
        if store.isDemo && report != nil { return }   // 演示数据已经在内存里改过了
        guard !loading, !busy else { reloadQueued = true; return }
        loading = true
        epoch = store.fileEpoch
        let source = source, demo = store.isDemo
        Task {
            let first = report == nil
            var loaded = await Task.detached(priority: qos == .utility ? .utility : .userInitiated) {
                let report = demo ? await Demo.files(source) : FileLister.load(source, qos: qos)
                return Content(report)
            }.value
            // 读的时候又清理过：已经移走的、正在移的，都不能再带回来
            let gone = dropped.filter { store.inFlight.contains($0) || !FileManager.default.fileExists(atPath: $0) }
            if !gone.isEmpty { loaded = Content(loaded.report.removing(gone)) }
            dropped = store.inFlight
            loadedAt = .now
            show(loaded)
            // 「文件」页主要用来去重，有重复的就先看重复的
            if first, source == .documents, !loaded.report.duplicates.isEmpty { filter = .duplicates }
            loading = false
            if reloadQueued { reloadQueued = false; load(store); return }
            refine(store)
        }
    }

    /// 同意发送文件名之后，按文件名把建议写得更具体
    func refine(_ store: Store) {
        guard store.usesModel, let report, hasReadableNames else { return }
        refineTask?.cancel()
        refining = true
        refineTask = Task {
            await FileAdvisor.refine(report) { batch in await self.merge(batch) }
            if !Task.isCancelled { refining = false }
        }
    }

    private func merge(_ batch: [String: FileAdvice]) {
        refined.merge(batch) { _, new in new }
        advise()
    }

    private func show(_ new: Content) {
        revision += 1
        report = new.report
        localAdvice = new.advice
        keepers = new.keepers
        suggested = new.suggested
        suggestedBytes = new.suggestedBytes
        totalBytes = new.totalBytes
        if new.report.duplicates.isEmpty, filter == .duplicates { filter = .all }
        if !selection.isEmpty { selection.formIntersection(new.report.entries.map(\.path)) }
        if refined.isEmpty { advice = localAdvice; arrange() } else { advise() }
    }

    /// 把这些文件从列表里去掉，不读磁盘。别处清理了同样的文件时也会被调用。
    /// 点击的同时就要见效，所以这里只做减法；要重算的放到后台。
    func drop(_ gone: Set<String>) {
        if loading || !dropped.isEmpty { dropped.formUnion(gone) }
        guard let old = report, !gone.isEmpty else { return }
        var entries = old.entries, removed: Int64 = 0
        entries.removeAll { e in
            guard gone.contains(e.path) else { return false }
            removed += e.bytes
            return true
        }
        guard entries.count != old.entries.count else { return }
        revision += 1
        let wasAll = filter == .all && order == .size
        report = FileReport(entries: entries, duplicates: old.duplicates, denied: old.denied)
        totalBytes -= removed
        suggested.removeAll { gone.contains($0.path) }
        suggestedBytes = suggested.reduce(0) { $0 + $1.bytes }
        sortTask?.cancel()   // 排的是移走之前的清单，重算后会再排
        if wasAll { rows = entries } else { rows.removeAll { gone.contains($0.path) } }
        selection.subtract(gone)

        // 只剩一份的不再是重复文件，分组和建议都要重算
        let revision = revision
        Task {
            let new = await Task.detached(priority: .userInitiated) { Content(old.removing(gone)) }.value
            if self.revision == revision { show(new) }
        }
    }

    /// 由文件清单推出来的东西，在后台算好再一次换上
    private struct Content: Sendable {
        let report: FileReport
        let advice: [String: FileAdvice]
        var keepers: [String: FileEntry] = [:]
        var suggested: [FileEntry] = []
        var suggestedBytes: Int64 = 0
        var totalBytes: Int64 = 0

        init(_ report: FileReport) {
            self.report = report
            advice = FileAdvisor.local(report)
            let firsts = Set(report.duplicates.map { $0[0] })
            var kept: [String: FileEntry] = [:]
            for e in report.entries {
                totalBytes += e.bytes
                if !firsts.isEmpty, firsts.contains(e.path) { kept[e.path] = e }
                if advice[e.path]?.verdict == .remove { suggested.append(e); suggestedBytes += e.bytes }
            }
            for group in report.duplicates { for path in group.dropFirst() { keepers[path] = kept[group[0]] } }
        }
    }

    private func advise() {
        guard let report else { return }
        let duplicates = Set(report.duplicates.joined())
        advice = refined.isEmpty ? localAdvice
            : localAdvice.merging(refined.filter { !duplicates.contains($0.key) }) { _, new in new }
        suggested = report.entries.filter { advice[$0.path]?.verdict == .remove }
        suggestedBytes = suggested.reduce(0) { $0 + $1.bytes }
        totalBytes = report.entries.reduce(0) { $0 + $1.bytes }
        arrange()
    }

    private func arrange() {
        sortTask?.cancel()
        sorting = false
        guard let report else { return }
        if filter == .duplicates {   // 同一组的挨在一起，保留的在最前
            let byPath = Dictionary(report.entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            rows = report.duplicates.joined().compactMap { byPath[$0] }
            return
        }
        var list = filter == .suggested ? suggested : report.entries
        switch order {
        case .size: break   // 读出来就是从大到小
        case .date: list.sort { $0.modified < $1.modified }
        case .name:   // 几千个文件名按本地规则比较要近百毫秒，放到后台
            sorting = true
            let unsorted = list
            sortTask = Task {
                let sorted = await Task.detached(priority: .userInitiated) {
                    unsorted.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                }.value
                guard !Task.isCancelled else { return }
                rows = sorted
                sorting = false
            }
            let current = Set(unsorted.map(\.path))
            rows.removeAll { !current.contains($0.path) }
            if !rows.isEmpty { return }
        }
        rows = list
    }

    // MARK: 勾选

    var selectedBytes: Int64 { selectedEntries.reduce(0) { $0 + $1.bytes } }
    private var selectedEntries: [FileEntry] {
        selection.isEmpty ? [] : report?.entries.filter { selection.contains($0.path) } ?? []
    }

    func toggle(_ entry: FileEntry) {
        selection.formSymmetricDifference([entry.path])
        clearMessage()
    }
    func selectSuggested() {
        selection = Set(suggested.map(\.path))
        offered.formUnion(selection)
        clearMessage()
    }
    var offersSuggestions: Bool { suggested.contains { !offered.contains($0.path) } }
    func clearMessage() { message = ""; detail = "" }

    // MARK: 清理

    func clean(_ store: Store) {
        guard !busy, !selection.isEmpty else { return }
        if selectedEntries.contains(where: \.isWeChat) { store.afterWeChatQuits { self.move(store) } } else { move(store) }
    }

    private func move(_ store: Store) {
        let chosen = selectedEntries
        guard !busy, !chosen.isEmpty else { return }
        let keepers = keepers
        moving = chosen.count
        busy = true
        refineTask?.cancel()
        refining = false
        // 先更新列表，再去后台移动；没移成的放回来
        let before = report
        store.filesWillMove(Set(chosen.map(\.path)))
        Task {
            let result = store.isDemo ? FileCleanup.Result(moved: chosen)
                : await Task.detached(priority: .userInitiated) { FileCleanup.move(chosen, keepers: keepers) }.value
            busy = false
            let gone = Set((result.moved + result.gone).map(\.path))
            let stayed = chosen.filter { !gone.contains($0.path) }
            if !stayed.isEmpty, let old = before {
                show(Content(old.removing(gone)))
                selection = Set(stayed.map(\.path))   // 留着勾选，方便重试
                offered.formUnion(selection)
            }
            describe(result)
            store.filesMoved(result.moved, failed: !stayed.isEmpty)
        }
    }

    private func describe(_ result: FileCleanup.Result) {
        let moved = result.moved
        message = !moved.isEmpty ? "已移走 \(Fmt.bytes(result.bytes))" : result.failures.isEmpty ? "文件已经不在了" : "未能移走"
        let wechat = moved.filter(\.isWeChat).count
        detail = result.failures.first ?? (moved.isEmpty ? "列表已更新" : wechat == moved.count ? "在微信页的隔离区"
            : wechat == 0 ? "可在废纸篓中找回" : "在废纸篓和微信隔离区")
    }
}
