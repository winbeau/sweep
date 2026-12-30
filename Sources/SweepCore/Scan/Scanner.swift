import Foundation

public enum Scanner {
    public static func targets(includeRust: Bool = true) -> [CleanupTarget] {
        var all = Targets.registry + Targets.installerTargets() + Projects.updateTargets() + Projects.androidImages()
        if includeRust { all += Projects.targets() }
        return all
    }

    /// 只显示的大文件夹。它们又大又一直在变，量一次要好几秒，所以和扫描分开，不拖慢其他结果。
    public static func folders(qos: QualityOfService = .utility) async -> [ScanItem] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: qos == .utility ? .utility : .userInitiated).async {
                let list = Projects.folders(besides: Targets.registry)
                let sizes = Sizing.bytes(of: list.map(\.template), qos: qos)
                done.resume(returning: zip(list, sizes).filter { $1 >= Projects.bigFolder }.map {
                    ScanItem(target: $0, path: $0.template, bytes: $1)
                })
            }
        }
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
        let simulators = Later { Simulators.list(fresh: !incremental || touched.contains { $0.hasPrefix("/System/") }) }
        let sizes = SizeCache.measure(paths, incremental: incremental, touched: touched, qos: background ? .utility : .userInitiated)
        let history = History.treadmillIndex()
        let usage = Usage.now()
        var items = zip(list, zip(paths, sizes)).map { target, measured in
            let path = measured.0
            var bytes = measured.1
            // 只有一部分能删的，大小和校验都只看那一部分
            let parts = ClaudeVM.files(of: target)
            if let parts { bytes = Sizing.bytes(of: parts).reduce(0, +) }
            let checks = bytes > 0 && target.tier.selectable
            return ScanItem(
                target: target, path: path, bytes: bytes,
                inUse: bytes > 0 && usage.isBusy(target, path: path),
                treadmill: history[target.id],
                blocked: checks ? (parts ?? [path]).lazy.compactMap { Safety.validate(path: $0, target: target) }.first?.description : nil)
        }
        items += simulators.value.map { ScanItem(target: Simulators.target($0), path: $0.path, bytes: $0.bytes, inUse: $0.booted) }
        return items.sorted { a, b in
            let ra = rank(a.target.tier), rb = rank(b.target.tier)
            return ra == rb ? a.bytes > b.bytes : ra < rb
        }
    }

    private static func rank(_ t: Tier) -> Int { Tier.allCases.firstIndex(of: t)! }

    // MARK: 上次结果

    /// 写一份到磁盘：下次启动立刻有内容可看，不用等扫描
    public static func saveLast(_ scan: LastScan, home: String = Paths.home) {
        guard let data = try? JSONEncoder().encode(scan) else { return }
        let folder = Paths.support(in: home)
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: folder + "/last-scan.json"), options: .atomic)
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

/// 先在后台算着，用到时再等
final class Later<T: Sendable>: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private var result: T?

    init(_ work: @escaping @Sendable () -> T) {
        DispatchQueue.global(qos: .userInitiated).async { self.result = work(); self.done.signal() }
    }

    /// 只能取一次
    var value: T { done.wait(); return result! }
}
