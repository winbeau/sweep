import Foundation
import SweepCore

let args = Array(CommandLine.arguments.dropFirst())
let cmd = args.first ?? "scan"
func flag(_ n: String) -> Bool { args.contains(n) }
func val(_ n: String) -> String? {
    guard let i = args.firstIndex(of: n), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func header(_ t: String) { print("\n  \(t)\n  " + String(repeating: "-", count: 58)) }

func run() {
    switch cmd {
    case "scan":
        let sem = DispatchSemaphore(value: 0)
        Task {
            var items = await Scanner.scan(incremental: flag("--fast"))
            if !flag("--fast") { items += await Scanner.folders(qos: .userInitiated) }
            if flag("--json") {
                let objs: [[String: Any]] = items.map {
                    ["id": $0.target.id, "title": $0.target.fullTitle, "tier": $0.target.tier.rawValue,
                     "path": $0.path, "bytes": $0.bytes, "inUse": $0.inUse,
                     "count": $0.treadmill?.count ?? 0,
                     "total": $0.treadmill?.totalBytes ?? 0] as [String: Any]
                }
                if let d = try? JSONSerialization.data(withJSONObject: objs, options: [.prettyPrinted, .sortedKeys]),
                   let s = String(data: d, encoding: .utf8) { print(s) }
            } else {
                header("Sweep 扫描")
                print("  可用 \(Fmt.bytes(Sizing.freeBytes())) / \(Fmt.bytes(Sizing.totalBytes()))")
                var last: Tier?
                for i in items where i.bytes > 0 {
                    if i.target.tier != last {
                        last = i.target.tier
                        print("\n  【\(i.target.tier.title)】\(i.target.tier.detail)")
                    }
                    let tm = i.treadmill.map { " · 已清 \($0.count) 次" } ?? ""
                    let use = i.inUse ? "  ⚠ 占用中" : ""
                    let no = i.blocked.map { "  🔒 \($0)" } ?? ""
                    print("    \(i.target.fullTitle)  \(Fmt.bytes(i.bytes))\(tm)\(use)\(no)")
                }
            }
            sem.signal()
        }
        sem.wait()
    case "clean":
        let sem = DispatchSemaphore(value: 0)
        Task {
            var items = await Scanner.scan()
            let tier = val("--tier").flatMap { Tier(rawValue: $0) } ?? .reclaimable
            items = items.filter { $0.target.tier == tier && $0.canSelect && $0.bytes > 0 }
            guard !items.isEmpty else { print("没有可清理项"); sem.signal(); return }
            let total = items.reduce(0) { $0 + $1.bytes }
            print("  将要清理 \(items.count) 项，共 \(Fmt.bytes(total))")
            for i in items { print("    - \(i.target.fullTitle)  \(Fmt.bytes(i.bytes))") }
            if !flag("--yes") {
                print("\n  （预览，加 --yes 执行删除）")
                sem.signal(); return
            }
            let r = Cleaner.clean(items: items, dryRun: false, toTrash: flag("--trash"))
            print("  已删 \(r.deleted.count) 项，实际释放 \(Fmt.bytes(max(0, r.freed)))")
            for f in r.failed { print("    ✗ \(f.0): \(f.1)") }
            print("  可用 \(Fmt.bytes(r.before)) → \(Fmt.bytes(r.after))")
            sem.signal()
        }
        sem.wait()
    case "history":
        header("清理台账")
        for (k, t) in History.treadmillIndex().sorted(by: { $0.value.totalBytes > $1.value.totalBytes }) {
            print("  \(k)  已清 \(t.count) 次 · 累计 \(Fmt.bytes(t.totalBytes)) · 平均 \(String(format: "%.1f", t.intervalDays)) 天")
        }
    case "insights":
        let sem = DispatchSemaphore(value: 0)
        Task {
            let items = await Scanner.scan()
            header("建议")
            for i in Insights.build(items: items) { print("  • \(i.text)") }
            sem.signal()
        }
        sem.wait()
    case "wechat" where val("--restore") != nil:
        let r = WeChat.restore(batch: val("--restore")!)
        print(r.ok ? "  已还原 \(r.count) 个文件" : "  找不到这个批次")
    case "wechat":
        let p = WeChat.scan().plan
        header("微信")
        guard p.installed else { print("  找不到微信数据目录"); break }
        print("  总占用    \(Fmt.bytes(p.totalBytes))")
        print("  缓存      \(Fmt.bytes(p.suggestedBytes))（\(p.suggestedFiles) 个文件）")
        print("  聊天内容  \(Fmt.bytes(p.windowBytes))")
        print("  不可清理  \(Fmt.bytes(p.neverBytes))")
        for k in p.kinds { print("    \(k.title) (\(k.name)): \(Fmt.bytes(k.bytes))") }
        for b in WeChat.quarantined() { print("  隔离区批次 \(b.id)  \(Fmt.bytes(b.bytes))") }
    case "files":
        let start = Date()
        let report = FileLister.load(.documents)
        let advice = FileAdvisor.local(report)
        let sizes = Dictionary(report.entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let waste = report.duplicates.reduce(Int64(0)) { $0 + (sizes[$1[0]]?.bytes ?? 0) * Int64($1.count - 1) }
        header("办公文件")
        print("  \(report.entries.count) 个，共 \(Fmt.bytes(report.entries.reduce(0) { $0 + $1.bytes }))，用时 \(String(format: "%.1f", Date().timeIntervalSince(start))) 秒")
        print("  重复 \(report.duplicates.reduce(0) { $0 + $1.count - 1 }) 个，多占 \(Fmt.bytes(waste))")
        if !report.denied.isEmpty { print("  没有权限读取：\(report.denied.joined(separator: "、"))") }
        if flag("--duplicates") {
            for group in report.duplicates {
                print("\n  \(Fmt.bytes(sizes[group[0]]?.bytes ?? 0))")
                for path in group { print("    \(advice[path]?.label ?? "")  \((path as NSString).abbreviatingWithTildeInPath)") }
            }
        }
    case "loginitem":
        let sub = args.count > 1 ? args[1] : "status"
        switch sub {
        case "install":
            let cliDir = (CommandLine.arguments[0] as NSString).deletingLastPathComponent
            let candidates = ["/Applications/Sweep.app/Contents/MacOS/SweepApp", cliDir + "/SweepApp"]
            guard let app = candidates.first(where: FileManager.default.isExecutableFile(atPath:)) else {
                print("找不到 SweepApp（先运行 scripts/install.sh）")
                break
            }
            guard LoginItem.install(executable: app) else { print("写入失败"); break }
            print("已写 \(LoginItem.plistPath)")
            print(LoginItem.launchctl("load", "-w", LoginItem.plistPath) ? "已加载，开机自启生效" : "launchctl load 失败")
        case "uninstall":
            LoginItem.launchctl("unload", "-w", LoginItem.plistPath)
            LoginItem.uninstall()
            print("已卸载开机自启")
        default:
            print(LoginItem.isInstalled ? "已安装: \(LoginItem.plistPath)" : "未安装")
        }
    case "index":
        if flag("--record") {
            let sem = DispatchSemaphore(value: 0)
            Task {
                let items = await Scanner.scan()
                let w = WeChat.scan().plan
                let sid = SweepIndex.record(items: items, wechat: w,
                                            free: Sizing.freeBytes(), total: Sizing.totalBytes(),
                                            minInterval: 0)
                print("  已记录快照 id=\(sid)")
                sem.signal()
            }
            sem.wait()
        }
        let snaps = SweepIndex.recentSnapshots(5)
        header("本地索引")
        print("  \(SweepIndex.dbPath)")
        print("  快照数: \(snaps.count)")
        for s in snaps { print("  ts=\(s.ts)  free=\(Fmt.bytes(s.free))") }
        let d = SweepIndex.delta()
        for x in d.prefix(5) where x.now != x.prev {
            print("  \(x.item): \(Fmt.bytes(x.prev)) → \(Fmt.bytes(x.now))")
        }
    case "moved":
        // 列出搬到外置硬盘的；moved claim <路径…> 把手工建的链接记进来
        if args.dropFirst().first == "claim" {
            let volumes = (Disks.external() ?? []).flatMap(\.volumes)
            do {
                let result = try MovedItems.claim(Array(args.dropFirst(2)), volumes: volumes)
                for i in result.added { print("  已记录 ~/\(i.home)  \(Fmt.bytes(i.bytes))") }
                for (path, reason) in result.refused { print("  没有记录 \(path)：\(reason)") }
            } catch { print("  记录文件读不出来，没有改动") }
        } else {
            let all = MovedItems.load()
            if all.isEmpty { print("  没有搬到外置硬盘的内容") }
            for i in all {
                let state: String
                switch MovedItems.state(of: i) {
                case .linked: state = "链接正常"
                case .offline: state = "硬盘未连接"
                case .replaced: state = "链接被换成了新文件夹，可以重新搬走"
                case .broken(let reason): state = reason
                }
                print("  ~/\(i.home)  \(Fmt.bytes(i.bytes))  \(i.volumeName)，\(state)")
            }
        }
    case "move":
        // 把建议搬的搬到外置硬盘，原位置留链接。可以反复运行：搬过的不会再出现，上次中断的先收拾好
        Mover.recover().forEach { print("  \($0)") }
        let volumes = MovedItems.usable((Disks.external() ?? []).flatMap(\.volumes))
        guard let volume = val("--to").map({ name in volumes.first { $0.name == name } }) ?? MovedItems.defaultVolume(volumes, moved: MovedItems.load()) else {
            print("  没有可以搬过去的外置硬盘"); break
        }
        let sem = DispatchSemaphore(value: 0)
        Task {
            // 有上次扫描的结果就用它，文件夹变没变由索引去查
            var items = Scanner.loadLast()?.items ?? []
            if items.isEmpty { items = await Scanner.scan() + Scanner.folders(qos: .userInitiated) }
            let all = flag("--stored") ? MoveAdvisor.stored() : MoveAdvisor.candidates(items: items)
            for c in all where c.advice.verdict == .busy { print("  \(c.advice.reason)  \(c.title)  \(Fmt.bytes(c.bytes))") }
            for c in all where flag("--all") && !c.isSuggested && c.advice.verdict != .busy { print("  留下  \(c.title)  \(Fmt.bytes(c.bytes))  \(c.advice.reason)") }
            let list = all.filter(\.isSuggested)
            if list.isEmpty { print("  没有要搬的了") }
            for c in list where !flag("--yes") { print("  建议搬  \(c.title)  \(Fmt.bytes(c.bytes))  \(c.advice.reason)") }
            if !flag("--yes") && !list.isEmpty { print("\n  （预览，共 \(Fmt.bytes(list.reduce(0) { $0 + $1.bytes }))。加 --yes 搬到 \(volume.name)）") }
            for c in list where flag("--yes") {
                switch Mover.moveOut(c.path, to: volume) {
                case .success(let m): print("  已搬  \(c.title)  \(Fmt.bytes(m.bytes))")
                case .failure(let e): print("  跳过  \(c.title)：\(Mover.reason(e))")
                }
            }
            sem.signal()
        }
        sem.wait()
    case "whitelist":
        let wl = Safety.whitelist()
        if wl.isEmpty { print("  白名单为空（编辑 \(Paths.whitelistFile)）") }
        else { wl.sorted().forEach { print("  " + $0) } }
    case "advise", "ai":
        header("建议")
        if flag("--models") {
            let sem = DispatchSemaphore(value: 0)
            Task {
                let list = await AIModels.list()
                if list.isEmpty { print("  未配置或查询失败") }
                for m in list { print("  " + m) }
                sem.signal()
            }
            sem.wait()
        } else if let m = val("--model") {
            if AIConfig.saveModel(m) { print("  已将模型设为 \(m)") } else { print("  写入失败") }
        } else if flag("--ask") {
            let sem = DispatchSemaphore(value: 0)
            Task {
                let items = await Scanner.scan()
                let w = WeChat.scan().plan
                if let t = await AIAgent.run(
                    prompt: "现在可以清理哪些项目？",
                    items: items, wechat: w) {
                    print(t)
                } else {
                    print("  模型未配置或调用失败")
                    print("  配置：\(AI.configPath)")
                    print("  {\"base_url\":\"https://api.deepseek.com\",\"model\":\"deepseek-chat\",\"api_key\":\"...\"}")
                }
                sem.signal()
            }
            sem.wait()
        } else if AI.configured {
            print("  ✔ 已配置 → \(AI.configPath)")
            print("  加 --ask 生成建议")
        } else {
            print("  ✗ 未配置")
            print("  写 \(AI.configPath)：")
            print("  {\"base_url\":\"https://api.deepseek.com\",\"model\":\"deepseek-chat\",\"api_key\":\"...\"}")
            print("  或设环境变量 SWEEP_AI_KEY / SWEEP_AI_BASE / SWEEP_AI_MODEL")
        }
    default:
        print("用法: sweep scan|clean|files|history|insights|wechat|advise|index|move|moved|loginitem|whitelist")
    }
}
run()
