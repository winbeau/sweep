import Foundation
import SweepCore

/// SWEEP_DEMO=1：用编造的数据跑界面，不读也不删本机任何东西。截图和调界面用。
@MainActor
enum Demo {
    nonisolated static let isOn = ProcessInfo.processInfo.environment["SWEEP_DEMO"] == "1"

    static func fill(_ store: Store) {
        let gb = 1_000_000_000.0
        let known = Dictionary(uniqueKeysWithValues: Targets.registry.map { ($0.id, $0) })
        func item(_ id: String, _ size: Double, blocked: Bool = false, cleaned: (Int, Double, Double)? = nil) -> ScanItem {
            ScanItem(target: known[id]!, path: Paths.expand(known[id]!.template), bytes: Int64(size * gb),
                     treadmill: cleaned.map { Treadmill(count: $0.0, totalBytes: Int64($0.1 * gb),
                                                        lastClean: .now, intervalDays: $0.2) },
                     blocked: blocked ? "受保护" : nil)
        }
        func grouped(_ group: String, _ id: String, _ tier: Tier, _ note: String, _ list: [(String, Double)]) -> [ScanItem] {
            list.map { name, size in
                ScanItem(target: CleanupTarget(id: id, title: name, tier: tier, category: "", template: "/demo/" + name,
                                               note: note, group: group),
                         path: "/demo/" + name, bytes: Int64(size * gb))
            }
        }
        let items = [
            item("uv", 6.4), item("homebrew", 3.1), item("xcode-derived", 8.7), item("npm", 2.8),
            item("chrome-cache", 1.6), item("pip", 0.4), item("claude-vm", 11.2, blocked: true),
            item("android-avd", 9.3), item("gradle", 5.6, cleaned: (4, 22, 6)), item("go-build", 4.9, cleaned: (3, 28, 4)),
            item("trash", 2.2), item("wechat-data", 43.1), item("papers", 32.4), item("applications", 61.8)
        ] + grouped("Rust 编译产物", "rust-debug", .reclaimable, "调试编译产物，下次编译重建",
                    [("atlas-engine", 12.6), ("pixel-forge", 5.2), ("tiny-shell", 1.1)])
          + grouped("下载的安装包", "installers", .oneTime, "装完通常就没用了",
                    [("Figma-126.dmg", 0.9), ("node-v24.pkg", 0.3), ("design-assets.zip", 1.7)])
        let wechat = WeChatPlan(
            installed: true, totalBytes: Int64(41.2 * gb), suggestedBytes: Int64(2.7 * gb), suggestedFiles: 30198,
            windowBytes: Int64(17 * gb), neverBytes: Int64(21.5 * gb), groups: [],
            kinds: [("file", 18.6), ("video", 9.4), ("img_orig", 5.8), ("db_message", 2.9), ("img_hd", 1.5),
                    ("business_xweb", 1.8), ("img_thumb", 0.8), ("cache", 0.4)]
                .map { WeChatKind(name: $0.0, bytes: Int64($0.1 * gb)) },
            skippedRecentBytes: 0, skippedNoOrigBytes: 0, skippedOrphanBytes: 0, skippedSharedBytes: 0,
            warning: "", wxid: "wxid_demo")
        store.loadDemo(quarantine: [QuarantineBatch(id: String(Int(Date.now.timeIntervalSince1970) - 172800),
                                                    bytes: Int64(1.9 * gb))],
                       models: ["deepseek-chat", "deepseek-reasoner"])
        store.apply(items: items, wechat: wechat, date: .now, free: Int64(71.4 * gb), total: Int64(494.4 * gb))
    }

    static func clean(_ store: Store, _ items: [ScanItem]) {
        Task {
            for i in 1...items.count {
                try? await Task.sleep(for: .milliseconds(220))
                store.demoProgress(i, items.count)
            }
            let bytes = items.reduce(0) { $0 + $1.bytes }
            store.finishClean(bytes: bytes, failures: [])
            store.demoFreed(bytes)
            store.removeFromList(Set(items.map(\.id)))
        }
    }

    static let aiAnswer = """
    **先清 Rust 编译产物，约 18.9 GB**
    下次编译会慢一些，代码不受影响。

    **再清 Xcode 编译产物，约 8.7 GB**
    重新打开项目时会重建索引。

    **Gradle 缓存先别动**
    它清过 4 次，大约 6 天就长回来。
    """
}
