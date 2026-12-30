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
            item("trash", 2.2), item("wechat-data", 43.2), item("papers", 32.4), item("applications", 61.8)
        ] + grouped("Rust 编译产物", "rust-debug", .reclaimable, "",
                    [("atlas-engine", 12.6), ("pixel-forge", 5.2), ("tiny-shell", 1.1)])
          + grouped("下载的安装包", "installers", .oneTime, "",
                    [("Figma-126.dmg", 0.9), ("node-v24.pkg", 0.3), ("design-assets.zip", 1.7)])
        store.loadDemo(quarantine: [QuarantineBatch(id: String(Int(Date.now.timeIntervalSince1970) - 172800),
                                                    bytes: Int64(1.9 * gb))],
                       models: ["deepseek-chat", "deepseek-reasoner"])
        store.apply(items: items, wechat: wechatPlan(without: []), date: .now, free: Int64(71.4 * gb), total: Int64(494.4 * gb))
        store.disks.loadDemo(disks: disks, moved: moved, candidates: candidates, kept: ["Developer/tiny-shell", "Documents/证件"])
    }

    // MARK: 硬盘

    private static func gb(_ n: Double) -> Int64 { Int64(n * 1e9) }

    private static let disks = [
        ExternalDisk(id: "disk7", name: "便携固态硬盘", bytes: gb(1000), volumes: [
            DiskVolume(id: "disk8s1", uuid: "DEMO-1", name: "工作盘", fileSystem: "apfs", mountPoint: "/Volumes/工作盘", total: gb(1000), used: gb(286), free: gb(702)),
            DiskVolume(id: "disk8s2", uuid: "DEMO-2", name: "备份", fileSystem: "apfs", mountPoint: "/Volumes/备份", total: gb(1000), used: gb(12), free: gb(702))
        ]),
        ExternalDisk(id: "disk9", name: "U 盘", bytes: gb(64), volumes: [
            DiskVolume(id: "disk9s1", uuid: "DEMO-3", name: "SHARE", fileSystem: "exfat", mountPoint: "/Volumes/SHARE", total: gb(64), used: gb(21), free: gb(43))
        ])
    ]

    private static let moved: [DisksModel.MovedRow] = [
        ("语音识别模型", "DEMO-1", "工作盘", 48.6, .linked), ("旧实验数据", "DEMO-1", "工作盘", 36.2, .linked), ("课程录像", "DEMO-9", "旧硬盘", 22.4, .offline)
    ].map { name, uuid, volume, size, state in
        DisksModel.MovedRow(item: MovedItem(home: name, volume: uuid, volumeName: volume, inside: "Mac/" + name, bytes: gb(size), date: .now), state: state)
    }

    private static let candidates: [MoveCandidate] = [
        ("pixel-forge", MoveCandidate.Kind.project, 18.4, MoveAdvice(.move, "8 个月没改动"), false),
        ("图像生成模型", .model, 12.9, MoveAdvice(.move, "只在启动时读取，3 个月没改动"), false),
        ("atlas-engine 的虚拟环境", .python, 6.8, MoveAdvice(.move, "只在启动时读取，40 天没改动"), false),
        ("~/.claude/projects", .app, 6.6, MoveAdvice(.busy, "退出 Claude 后再搬"), false),
        ("租房和报税", .folder, 1.2, MoveAdvice(.stay, "可能有合同或证件"), true),
        ("atlas-engine", .project, 9.6, MoveAdvice(.stay, "要编译的项目，编译时频繁读写"), false),
        ("tiny-shell", .project, 0.6, MoveAdvice(.kept, "设置为留在 Mac"), false),
        ("Homebrew 缓存", .cache, 3.1, MoveAdvice(.clean, "在清理页删除更合适"), false),
        ("uv 缓存", .cache, 6.4, MoveAdvice(.kept, "和项目共用空间，搬走反而更占"), false),
        ("~/.rustup", .app, 1.4, MoveAdvice(.kept, "命令行随时要用"), false)
    ].map { MoveCandidate(path: "/demo/" + $0, title: $0, kind: $1, bytes: gb($2), modified: nil, advice: $3, isPrivate: $4) }

    static func plan(_ disk: ExternalDisk) -> FormatPlan {
        let mine = moved.filter { row in disk.volumes.contains { $0.uuid == row.item.volume } }.map(\.item)
        return FormatPlan(demo: disk, confirmName: disk.volumes[0].name, files: disk.id == "disk7" ? 128_406 : nil,
                          refusal: mine.isEmpty ? nil : "\(mine.count) 项搬来的内容只在这块盘上，格式化后会丢失。先搬回电脑。", moved: mine)
    }

    static func moving(_ done: Double) -> DisksModel.Work {
        .moving(name: "pixel-forge", index: 1, count: 3, back: false, progress: MoveProgress(.copying, done: gb(18.4 * done), total: gb(18.4)))
    }

    static func move(_ model: DisksModel, _ list: [(name: String, path: String, bytes: Int64)], back: Bool) {
        Task {
            for (i, one) in list.enumerated() {
                for phase in [MoveProgress.Phase.copying, .comparing] {
                    for step in 1...8 {
                        let p = MoveProgress(phase, done: one.bytes * Int64(step) / 8, total: one.bytes)
                        model.demoWork(.moving(name: one.name, index: i + 1, count: list.count, back: back, progress: p))
                        try? await Task.sleep(for: .milliseconds(90))
                    }
                }
            }
            let gone = Set(list.map(\.path)), names = Set(list.map(\.name))
            let new = list.map {
                DisksModel.MovedRow(item: MovedItem(home: $0.name, volume: "DEMO-1", volumeName: "工作盘", inside: "Mac/" + $0.name, bytes: $0.bytes, date: .now), state: .linked)
            }
            model.demoMoved(back ? model.moved.filter { !names.contains($0.item.name) } : new + model.moved, gone: gone)
            model.finish(back: back, bytes: list.reduce(0) { $0 + $1.bytes }, done: list.map(\.path), failed: [], cancelled: false)
        }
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

    private static let wechatSizes: [(WeChatCategory, [Double])] = [   // 从近到远五个年龄段
        (.cache, [0.4]), (.thumb, [0.8]), (.hd, [1.5]), (.web, [1.8]),
        (.image, [0.5, 0.9, 1.1, 1.5, 1.8]), (.video, [0.8, 1.4, 1.9, 2.2, 3.1]), (.file, [1.2, 2.3, 3.4, 4.6, 7.1]),
        (.forward, [0.1, 0.2, 0.2, 0.3, 0.4]), (.moments, [0.2, 0.2, 0.2, 0.1, 0.1])
    ]
    private static func wechatPlan(without gone: Set<WeChatCategory>) -> WeChatPlan {
        var sizes = WeChatSizes()
        var total = 2.9
        for (category, list) in wechatSizes where !gone.contains(category) {
            for (i, gb) in list.enumerated() { sizes.add(category, bucket: i, Int64(gb * 1e9)); total += gb }
        }
        return WeChatPlan(installed: true, totalBytes: Int64(total * 1e9), suggestedBytes: Int64(2.7e9), suggestedFiles: 30198,
                          windowBytes: 0, neverBytes: Int64(2.9e9), kinds: [],
                          skippedRecentBytes: 0, skippedNoOrigBytes: 0, skippedOrphanBytes: 0, skippedSharedBytes: 0,
                          warning: "", wxid: "wxid_demo", sizes: sizes)
    }

    static func cleanWeChat(_ store: Store, _ choice: WeChatChoice) {
        let bytes = store.wechatSelectedBytes
        let batch = QuarantineBatch(id: String(Int(Date.now.timeIntervalSince1970)), bytes: bytes)
        store.demoWeChat(plan: wechatPlan(without: choice.categories), quarantine: [batch] + store.quarantine)
        store.showWeChat("已移走 \(Fmt.bytes(bytes))", "可在隔离区还原或删除")
        store.wechatChoice = WeChatChoice()
    }

    static func settle(_ store: Store, freed: Bool) {
        let bytes = Fmt.bytes(store.quarantineBytes)
        if freed { store.demoFreed(store.quarantineBytes) }
        store.demoWeChat(plan: freed ? store.wechat! : wechatPlan(without: []), quarantine: [])
        store.showWeChat(freed ? "已删除 \(bytes)" : "已还原", freed ? "空间已释放" : bytes)
    }

    // MARK: 文件

    private static let home = "/demo"

    static func files(_ source: FileSource) -> FileReport {
        func day(_ ago: Int) -> Int64 { Int64(Date.now.timeIntervalSince1970) - Int64(ago) * 86400 }
        func wechat(_ name: String, _ mb: Double, _ ago: Int, _ category: WeChatCategory = .file) -> FileEntry {
            let month = Date(timeIntervalSince1970: TimeInterval(day(ago))).formatted(.iso8601.year().month())
            let rel = "msg/\(category.rawValue)/\(month)/\(name)"
            return FileEntry(path: home + "/" + rel, bytes: Int64(mb * 1e6), modified: day(ago), origin: .wechat(rel: rel, category: category))
        }
        func folder(_ title: String, _ name: String, _ mb: Double, _ ago: Int) -> FileEntry {
            FileEntry(path: "\(home)/\(title)/\(name)", bytes: Int64(mb * 1e6), modified: day(ago),
                      origin: .folder(title: title, root: "\(home)/\(title)"))
        }
        let shared = [wechat("产品发布会.pptx", 148, 210), wechat("产品发布会(1).pptx", 148, 208), wechat("城市更新调研报告.pdf", 64, 420),
                      wechat("房屋租赁合同.pdf", 3.2, 560), wechat("活动照片合集.zip", 820, 480), wechat("设计软件安装包.dmg", 1240, 390)]
        var entries: [FileEntry]
        var groups: [[FileEntry]]
        switch source {
        case .wechat(.file, _):
            let more = [wechat("课程录屏讲义.pdf", 212, 800), wechat("季度预算表.xlsx", 18, 60), wechat("展会报价单 v1.docx", 9, 300),
                        wechat("展会报价单 v2.docx", 9.4, 290)]
            entries = shared + more
            groups = [[shared[0], shared[1]]]
        case .wechat(let category, _):
            entries = (0..<14).map { i in
                wechat(String(repeating: "ab12", count: 6) + String(format: "%02x", i) + (category == .video ? ".mp4" : ".dat"),
                       category == .video ? 980 - Double(i) * 61 : 24 - Double(i), 40 + i * 70, category)
            }
            groups = [[entries[1], entries[4]]]
        default:
            let own = [folder("文稿", "发布会/产品发布会.pptx", 148, 205), folder("Papers", "扩散模型综述.pdf", 38, 900),
                       folder("下载", "扩散模型综述.pdf", 38, 320), folder("下载", "扩散模型综述 (1).pdf", 38, 318),
                       folder("文稿", "城市更新调研报告.pdf", 64, 400), folder("桌面", "年度总结 初稿.docx", 12, 500),
                       folder("文稿", "年度总结.docx", 12.6, 480), folder("下载", "发票 2026-03.pdf", 0.4, 280)]
            let office = shared.filter { FileLister.officeExtensions.contains($0.ext) }
            entries = own + office
            groups = [[own[0], shared[0], shared[1]], [own[1], own[2], own[3]], [own[4], shared[2]]]
        }
        entries.sort { $0.bytes > $1.bytes }
        groups.sort { $0[0].bytes * Int64($0.count - 1) > $1[0].bytes * Int64($1.count - 1) }
        return FileReport(entries: entries, duplicates: groups.map { $0.map(\.path) })
    }
}
