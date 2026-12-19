import Foundation

public enum Scanner {
    public static func targets(includeRust: Bool = true) -> [CleanupTarget] {
        var all = Targets.registry + Targets.installerTargets()
        if includeRust { all += Targets.rustDebugTargets() }
        return all
    }

    /// - Parameter incremental: 只重量上次扫描之后有变动的目录
    public static func scan(includeRust: Bool = true, incremental: Bool = false, touched: Set<String> = [],
                            qos: DispatchQoS.QoSClass = .userInitiated) async -> [ScanItem] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: qos).async {
                done.resume(returning: scanSync(includeRust: includeRust, incremental: incremental, touched: touched,
                                                background: qos == .utility))
            }
        }
    }

    static func scanSync(includeRust: Bool, incremental: Bool, touched: Set<String> = [],
                         background: Bool) -> [ScanItem] {
        let list = targets(includeRust: includeRust)
        let paths = list.map { Paths.expand($0.template) }
        let sizes = SizeCache.measure(paths, incremental: incremental, touched: touched, qos: background ? .utility : .userInitiated)
        let history = History.treadmillIndex()
        let items = zip(list, zip(paths, sizes)).map { target, measured in
            let (path, bytes) = measured
            let checks = bytes > 0 && target.tier.selectable
            return ScanItem(
                target: target, path: path, bytes: bytes,
                inUse: target.requiresQuit.map(Sizing.isRunning(bundleID:)) ?? false,
                treadmill: history[target.id],
                blocked: checks ? Safety.validate(path: path, target: target)?.description : nil)
        }
        return items.sorted { a, b in
            let ra = rank(a.target.tier), rb = rank(b.target.tier)
            return ra == rb ? a.bytes > b.bytes : ra < rb
        }
    }

    private static func rank(_ t: Tier) -> Int { Tier.allCases.firstIndex(of: t)! }

    // MARK: 上次结果

    /// 写一份到磁盘：下次启动立刻有内容可看，不用等扫描
    public static func saveLast(_ scan: LastScan) {
        guard let data = try? JSONEncoder().encode(scan) else { return }
        try? FileManager.default.createDirectory(atPath: Paths.support, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: Paths.lastScanFile), options: .atomic)
    }

    public static func loadLast() -> LastScan? {
        guard let data = FileManager.default.contents(atPath: Paths.lastScanFile) else { return nil }
        return try? JSONDecoder().decode(LastScan.self, from: data)
    }
}

public struct LastScan: Codable, Sendable {
    public let date: Date
    public let items: [ScanItem]
    public let wechat: WeChatPlan?

    public init(date: Date, items: [ScanItem], wechat: WeChatPlan?) {
        self.date = date; self.items = items; self.wechat = wechat
    }
}
