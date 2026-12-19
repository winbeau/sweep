import Foundation

public struct Insight: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case lowDisk, resident, treadmill, rust }

    public let id: String
    public let kind: Kind
    /// 发生了什么
    public let title: String
    /// 该怎么办
    public let detail: String
    public var text: String { title + "。" + detail }

    public init(id: String, kind: Kind, title: String, detail: String) {
        self.id = id; self.kind = kind; self.title = title; self.detail = detail
    }
}

public enum Insights {
    private static let big: Int64 = 20_000_000_000

    public static func build(items: [ScanItem]) -> [Insight] {
        build(items: items, free: Sizing.freeBytes(), total: Sizing.totalBytes())
    }

    public static func build(items: [ScanItem], free: Int64, total: Int64) -> [Insight] {
        var out: [Insight] = []
        if total > 0 && Double(free) / Double(total) < 0.10 {
            out.append(Insight(
                id: "lowdisk", kind: .lowDisk,
                title: "可用空间仅剩 \(Fmt.bytes(free))",
                detail: "清理缓存的作用有限，建议移走大文件"))
        }
        if let top = items.filter({ $0.target.tier == .resident && $0.target.id != "applications" })
            .max(by: { $0.bytes < $1.bytes }), top.bytes > big {
            out.append(Insight(
                id: "resident:" + top.target.id, kind: .resident,
                title: "\(top.target.title)占用 \(Fmt.bytes(top.bytes))",
                detail: "个人数据中占用最多的一项"))
        }
        for t in items.filter(\.isTreadmill).sorted(by: { $0.bytes > $1.bytes }).prefix(3) {
            guard let m = t.treadmill else { continue }
            let back = m.intervalDays >= 1 ? "约 \(String(format: "%.0f", m.intervalDays)) 天" : "不到 1 天"
            out.append(Insight(
                id: "tm:" + t.id, kind: .treadmill,
                title: "\(t.target.fullTitle)清理后\(back)恢复原大小",
                detail: "已清理 \(m.count) 次，共 \(Fmt.bytes(m.totalBytes))"))
        }
        for t in items where t.target.id.hasPrefix("rust-debug:") && t.bytes > big {
            out.append(Insight(
                id: "rust:" + t.target.id, kind: .rust,
                title: "\(t.target.fullTitle) 占用 \(Fmt.bytes(t.bytes))",
                detail: t.target.hint ?? ""))
        }
        return out
    }
}
