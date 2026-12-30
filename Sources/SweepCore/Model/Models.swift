import Foundation

public enum Tier: String, CaseIterable, Identifiable, Sendable, Codable {
    case reclaimable
    /// 删了能再下载或安装，但不会自己回来，所以不预先勾选
    case refetch
    case oneTime
    case resident

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .reclaimable: return "缓存"
        case .refetch: return "删除后要重新下载"
        case .oneTime: return "删除后无法恢复"
        case .resident: return "其他占用"
        }
    }

    public var detail: String {
        switch self {
        case .reclaimable: return "需要时会重新生成"
        case .refetch: return "再用到时要手动安装"
        case .oneTime: return "删除前请确认"
        case .resident: return "仅显示大小"
        }
    }

    /// 常驻大件是只读提示，不允许勾选删除
    public var selectable: Bool { self != .resident }
}

public struct CleanupTarget: Identifiable, Hashable, Sendable, Codable {
    public let id: String
    public let title: String
    /// 同一类的多个目标（各个 Rust 项目、各个安装包）在界面上收成一行，这里是那一行的名字
    public let group: String?
    public let tier: Tier
    public let category: String
    public let template: String
    public let note: String
    /// true = 删除目录内容、保留目录本身
    public let deletesContents: Bool
    /// 需要先退出的 App（bundle id），退出前不可勾选
    public let requiresQuit: String?
    /// 维护建议
    public let hint: String?
    /// 工具生成的目录是哪一种
    public let kind: ProjectKind?
    /// 模拟器镜像的编号，由 simctl 删除
    public let simulator: String?

    public init(id: String, title: String, tier: Tier, category: String, template: String,
                note: String, deletesContents: Bool = false, requiresQuit: String? = nil,
                hint: String? = nil, group: String? = nil, kind: ProjectKind? = nil, simulator: String? = nil) {
        self.id = id; self.title = title; self.group = group; self.tier = tier; self.category = category
        self.template = template; self.note = note; self.deletesContents = deletesContents
        self.requiresQuit = requiresQuit; self.hint = hint; self.kind = kind; self.simulator = simulator
    }

    /// 脱离分组单独出现时用的名字
    public var fullTitle: String { group.map { "\($0) · \(title)" } ?? title }
}

public struct ScanItem: Identifiable, Hashable, Sendable, Codable {
    public let target: CleanupTarget
    public let path: String
    public let bytes: Int64
    /// 对应的 App 正在运行，或者里面的东西正在被用
    public var inUse: Bool
    public let treadmill: Treadmill?
    /// 安全校验不放行的原因。扫描时就查好，界面不会让人勾选一个注定失败的项。
    public let blocked: String?

    public init(target: CleanupTarget, path: String, bytes: Int64, inUse: Bool = false,
                treadmill: Treadmill? = nil, blocked: String? = nil) {
        self.target = target; self.path = path; self.bytes = bytes
        self.inUse = inUse; self.treadmill = treadmill; self.blocked = blocked
    }

    public var id: String { target.id + "|" + path }
    public var canSelect: Bool { target.tier.selectable && !inUse && blocked == nil }
    /// 只显示的大文件夹，单独量
    public var isFolder: Bool { target.id.hasPrefix("folder:") }
    /// 清过多次、每次都长回来
    public var isTreadmill: Bool { (treadmill?.count ?? 0) >= Treadmill.threshold }

    /// 缓存的扫描结果重新拿出来用时，是否在用要按现在的算
    public func refreshed(_ usage: Usage) -> ScanItem {
        var copy = self
        if target.simulator == nil { copy.inUse = usage.isBusy(target, path: path) }
        return copy
    }
}

/// 界面、AI、索引共用的聚合单位：一个目标，或同类的多个目标。
public struct ScanGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let tier: Tier
    public let items: [ScanItem]
    public let bytes: Int64

    public var isSingle: Bool { items.count == 1 && items[0].target.group == nil }
    public var note: String { items[0].target.note }

    /// 按大小降序
    public static func build(_ items: [ScanItem]) -> [ScanGroup] {
        var order: [String] = []
        var map: [String: [ScanItem]] = [:]
        for item in items where item.bytes > 0 {
            let key = item.target.group ?? item.id
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(item)
        }
        return order.map { key in
            let members = map[key]!.sorted { $0.bytes > $1.bytes }
            return ScanGroup(id: key, title: members[0].target.group ?? members[0].target.title,
                             tier: members[0].target.tier, items: members,
                             bytes: members.reduce(0) { $0 + $1.bytes })
        }.sorted { $0.bytes > $1.bytes }
    }
}

public struct Treadmill: Sendable, Hashable, Codable {
    /// 清过几次以上算「反复增长的缓存」
    public static let threshold = 3

    public let count: Int
    public let totalBytes: Int64
    public let lastClean: Date
    /// 平均间隔（天）
    public let intervalDays: Double

    public init(count: Int, totalBytes: Int64, lastClean: Date, intervalDays: Double) {
        self.count = count; self.totalBytes = totalBytes
        self.lastClean = lastClean; self.intervalDays = intervalDays
    }

    public var score: Double {
        guard intervalDays > 0 else { return 0 }
        return Double(totalBytes) / 1073741824 / intervalDays
    }
}

public struct HistoryRecord: Codable, Sendable {
    public let ts: TimeInterval
    public let target: String
    public let title: String
    public let path: String
    public let bytes: Int64
    public let freed: Int64
    public let action: String
}

public enum Fmt {
    /// 十进制单位，和访达、系统设置里看到的数字一致
    public static func bytes(_ n: Int64) -> String {
        let v = Double(max(0, n))
        if v >= 99.95e9 { return String(format: "%.0f GB", v / 1e9) }
        if v >= 0.9995e9 { return String(format: "%.1f GB", v / 1e9) }
        if v >= 1e6 { return String(format: "%.0f MB", v / 1e6) }
        return v > 0 ? "不到 1 MB" : "0 MB"
    }
}

public enum Paths {
    /// 测试时换成临时目录，免得碰到真的家目录
    static var homeOverride: String?
    public static var home: String { homeOverride ?? NSHomeDirectory() }
    public static func expand(_ p: String) -> String {
        if p == "~" { return home }
        if p.hasPrefix("~/") { return home + "/" + p.dropFirst(2) }
        if let fake = homeOverride, p == "/Applications" { return fake + p }   // 测试也不读真实的应用程序文件夹
        return p
    }
    public static var support: String { support(in: home) }
    /// 后台任务用它写回自己那个家目录，不在写的时候现查
    public static func support(in home: String) -> String { home + "/Library/Application Support/Sweep" }
    public static var historyFile: String {
        support + "/history.jsonl"
    }
    /// 上次扫描结果，打开面板时先显示它
    public static var lastScanFile: String {
        support + "/last-scan.json"
    }
    public static var whitelistFile: String {
        support + "/whitelist.txt"
    }
}
