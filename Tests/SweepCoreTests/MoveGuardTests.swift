import XCTest
@testable import SweepCore

/// 哪些能搬、哪些建议搬
final class MoveGuardTests: DiskTestCase {
    private func refusal(_ rel: String, launch: [String] = []) -> String? {
        MoveGuard(launchStrings: launch, kept: KeepList.read()).refusal(rel.isEmpty ? home : home + "/" + rel)
    }

    func testRefusedPlaces() throws {
        for p in ["Library/Application Support/X", "Library/Application Support/Google", "Library/Application Support/AddressBook", "Library/Preferences", "Library/Containers/a", "Library/Group Containers/a", "Library/Keychains/a", ".ssh/a", ".gnupg/a", ".nvm/a", ".rustup/a",
                  ".cargo/registry/a", ".local/bin/a", ".local/share/uv/a", "homebrew/a", "bin/a", "Desktop/a", "Documents/a", "Downloads/a", ".zsh.d/a",
                  "Pictures/P.photoslibrary/a", "Applications/A.app/a", ".Trash/a", "Library/Developer/Xcode/Archives/a"] { try write(p + "/f") }
        let expected = [
            "": "不能搬个人文件夹本身", "Library": "系统文件夹不能整个搬", "Library/Application Support": "系统文件夹不能整个搬",
            "Library/Application Support/Google": "浏览器一直在读写", "Library/Application Support/AddressBook": "系统的数据", "Library/Preferences": "应用的数据要留在电脑上",
            "Library/Containers/a": "沙盒应用读不到外置硬盘", "Library/Group Containers/a": "沙盒应用读不到外置硬盘", "Library/Keychains/a": "钥匙串不能搬",
            ".ssh": "密钥要留在电脑上", ".gnupg/a": "密钥要留在电脑上", ".nvm": "命令行随时要用", ".rustup/a": "命令行随时要用", ".cargo/registry": "命令行随时要用",
            ".local": "命令行随时要用", ".local/bin": "命令行随时要用", ".local/share": "命令行随时要用", "homebrew": "命令行随时要用", "bin/a": "命令行随时要用",
            "Desktop": "系统文件夹不能整个搬", "Documents": "系统文件夹不能整个搬", "Downloads": "系统文件夹不能整个搬", "documents": "系统文件夹不能整个搬",
            "Pictures/P.photoslibrary": "图库要在应用里换位置", "Applications/A.app": "应用要留在电脑上", ".Trash/a": "在废纸篓里", "nothing": "已经不在了",
            "a/../b": "只能搬个人文件夹里的内容"
        ]
        for (path, reason) in expected { XCTAssertEqual(refusal(path), reason, path) }
        for path in ["Desktop/a", "Documents/a", "Downloads/a", "Library/Developer/Xcode/Archives", ".zsh.d", "Library/Application Support/X"] { XCTAssertNil(refusal(path), path) }
        XCTAssertEqual(MoveGuard(launchStrings: [], kept: []).refusal("/etc"), "只能搬个人文件夹里的内容")
        XCTAssertEqual(MoveGuard(launchStrings: [], kept: []).refusal(home + "2/a"), "只能搬个人文件夹里的内容")
    }

    func testLinksAreRefused() throws {
        try write("real/sub/f")
        try fm.createSymbolicLink(atPath: home + "/link", withDestinationPath: home + "/real")
        XCTAssertEqual(refusal("link"), "已经是链接")
        XCTAssertEqual(refusal("link/sub"), "上层文件夹是链接")
        XCTAssertNil(refusal("real/sub"))
    }

    func testLaunchItemsAreRefused() throws {
        try write("tools/sync/run.sh"); try write("tools/sync2/run.sh")
        let plist: [String: Any] = ["Label": "x", "ProgramArguments": ["/bin/sh", "-c", "cd ~/tools/sync && ./run.sh"]]
        try fm.createDirectory(atPath: home + "/Library/LaunchAgents", withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0).write(to: URL(fileURLWithPath: home + "/Library/LaunchAgents/x.plist"))
        let rules = MoveGuard.load()
        XCTAssertEqual(rules.refusal(home + "/tools/sync"), "自启任务要用")
        XCTAssertEqual(rules.refusal(home + "/tools"), "自启任务要用", "外面的文件夹也不能搬")
        XCTAssertNil(rules.refusal(home + "/tools/sync2"), "名字只是开头相同的不算")
    }

    // MARK: 留在 Mac

    func testKeepList() throws {
        try write("Work/a/b/f"); try write("Work2/f")
        XCTAssertEqual(KeepList.load(), [], "默认是空的")
        XCTAssertNil(refusal("Work/a"))
        XCTAssertNil(KeepList.add(home + "/Work/a"))
        XCTAssertNil(KeepList.add(home + "/Work/a"))
        XCTAssertEqual(KeepList.load(), ["Work/a"])
        XCTAssertNotNil(KeepList.add("/etc")); XCTAssertNotNil(KeepList.add(home))
        for p in ["Work/a", "Work/a/b", "work/A", "Work"] { XCTAssertEqual(refusal(p), "设置为留在 Mac", p) }
        XCTAssertNil(refusal("Work2"))
        XCTAssertNil(KeepList.remove("Work/a"))
        XCTAssertNil(refusal("Work/a"))
        try Data("坏".utf8).write(to: URL(fileURLWithPath: KeepList.file))
        XCTAssertEqual(refusal("Work2"), "读不出留在 Mac 的设置", "读不出来时什么都不搬")
        XCTAssertNotNil(KeepList.add(home + "/Work2"), "坏文件不能被盖掉")
    }

    // MARK: 应用更新

    /// 真出过的事：更新程序从数据目录把新版改名到「应用程序」，数据搬到别的盘后变成跨卷复制，应用坏了
    func testAppDataWithUpdaterStays() throws {
        try write("Library/Application Support/Fake/data.db")
        try write("Library/Application Support/Fake/updates/pending/Fake.app/Contents/Info.plist")
        try write(".fake/update/Fake-2.0.zip"); try write(".fake2/Updater/run"); try write(".fake4/a/staging/x.dmg")
        for p in ["Library/Application Support/Fake", ".fake", ".fake2", ".fake4"] {
            XCTAssertEqual(MoveGuard.load().check(home + "/" + p), .stay("应用更新要用"), p)
        }
        try fm.createDirectory(atPath: home + "/.fake3/pending", withIntermediateDirectories: true)
        XCTAssertEqual(refusal(".fake3"), "应用更新要用", "空的暂存区下次更新还会用")
        // 只是名字像，里面是普通内容
        try write(".notes/updates/2026.txt")
        XCTAssertNil(refusal(".notes"))
        try write("Projects/x/update/x.zip")
        XCTAssertNil(refusal("Projects/x"), "不是应用数据")
    }

    func testRunningAppKeepsItsData() {
        let usage = Usage(running: [.init(name: "Electron", cwd: "/", files: ["/Applications/Fake Tool.app/Contents/MacOS/Electron"]),
                                    .init(name: "ollama", cwd: "/", files: ["/usr/local/bin/ollama"])])
        XCTAssertEqual(AppData.running(".fake-tool/data", usage), "Fake Tool")
        XCTAssertEqual(AppData.running("Library/Application Support/Fake Tool", usage), "Fake Tool")
        XCTAssertEqual(AppData.running(".ollama", usage), "ollama")
        XCTAssertNil(AppData.running(".other", usage)); XCTAssertNil(AppData.running("Papers", usage))
    }

    // MARK: 建议

    private func suggestions(_ items: [ScanItem], files: OpenFiles? = OpenFiles(entries: [])) -> [String: MoveAdvice] {
        let all = MoveAdvisor.candidates(items: items, guard: .load(), files: files, usage: Usage(running: []), now: Date(), minimum: 1)
        return Dictionary(uniqueKeysWithValues: all.map { (String($0.path.dropFirst(home.count + 1)), $0.advice) })
    }

    func testSuggestions() async throws {
        try write("Developer/old/package.json", days: 200); try write("Developer/new/Package.swift"); try write("Developer/mid/go.mod", days: 15)
        try write("Developer/new/.build/debug/a", days: 90); try write("Developer/new/.venv/pyvenv.cfg", days: 90)
        try write("Developer/old/node_modules/a/x", days: 200); try write("Developer/new/package.json"); try write("Developer/new/node_modules/a/x", days: 200)
        try write("Movies2/a", days: 400); try write("Kept/a", days: 400); try write("Busy/a", days: 400)
        try write(".cache/uv/a", days: 90); try write(".npm/a", days: 90); try write(".fakeapp/a", days: 40); try write(".local/share/uv/a", days: 90)
        XCTAssertNil(KeepList.add(home + "/Kept"))
        var items = await Scanner.scan()
        for rel in [".fakeapp", ".local/share/uv"] {
            items.append(ScanItem(target: CleanupTarget(id: "folder:" + home + "/" + rel, title: rel, tier: .resident, category: "", template: home + "/" + rel, note: ""),
                                  path: home + "/" + rel, bytes: 1))
        }
        let advice = suggestions(items, files: OpenFiles(entries: [.init(pid: 999991, command: "vim", path: home + "/Busy/a")]))
        XCTAssertEqual(advice["Developer/old"], MoveAdvice(.move, "6 个月没改动"))
        XCTAssertNil(advice["Developer/old/node_modules"], "外面整个搬，里面不再单列")
        XCTAssertEqual(advice["Developer/new"], MoveAdvice(.stay, "要编译的项目，编译时频繁读写"))
        XCTAssertEqual(advice["Developer/mid"], MoveAdvice(.move, "15 天没改动"))
        XCTAssertEqual(advice["Developer/new/.build"], MoveAdvice(.stay, "编译时频繁读写"))
        XCTAssertEqual(advice["Developer/new/node_modules"], MoveAdvice(.stay, "前端工具常不认链接"))
        XCTAssertEqual(advice["Developer/new/.venv"], MoveAdvice(.move, "只在启动时读取，3 个月没改动"))
        XCTAssertEqual(advice["Movies2"], MoveAdvice(.move, "1 年没改动"))
        XCTAssertEqual(advice["Kept"], MoveAdvice(.kept, "设置为留在 Mac"))
        XCTAssertEqual(advice["Busy"], MoveAdvice(.stay, "vim 正在使用"), "命令行程序停了就起不来，不替用户关")
        XCTAssertEqual(advice[".cache/uv"], MoveAdvice(.kept, "和项目共用空间，搬走反而更占"))
        XCTAssertEqual(advice[".npm"], MoveAdvice(.clean, "在清理页删除更合适"))
        XCTAssertEqual(advice[".fakeapp"]?.verdict, .move)
        XCTAssertEqual(advice[".local/share/uv"], MoveAdvice(.kept, "和项目共用空间，搬走反而更占"))
    }

    /// 整个不能搬的，拆成里面一个个看
    func testContainersAreSplit() throws {
        try write(".claude/settings.json", days: 90); try write(".claude/projects/a/1.jsonl"); try write(".claude/plugins/x", days: 90)
        try write("Documents/课程/a.mp4", days: 90); try write("Documents/个人/x.mp4", days: 90); try write("Downloads/old/x.bin", days: 90); try write("Downloads/a.dmg", days: 90)
        try write("Library/Application Support/Tool/update/Tool.zip", days: 90); try write("Library/Application Support/Tool/store/db", days: 90)
        try write("Library/Application Support/Plain/db", days: 90); try write("Library/Application Support/Google/Chrome/x", days: 90)
        XCTAssertNil(KeepList.add(home + "/Documents/个人"))
        let items = [".claude", "Library/Application Support/Tool", "Library/Application Support/Plain", "Library/Application Support/Google"].map { (rel: String) -> ScanItem in
            let path: String = home + "/" + rel
            let title: String = rel.hasPrefix(".") ? "~/" + rel : (rel as NSString).lastPathComponent
            let target = CleanupTarget(id: "folder:" + path, title: title, tier: .resident, category: "", template: path, note: "")
            return ScanItem(target: target, path: path, bytes: 1)
        }
        let all = MoveAdvisor.candidates(items: items, guard: .load(), files: OpenFiles(entries: []), usage: Usage(running: []), now: Date(), minimum: 1)
        var advice: [String: MoveCandidate] = [:]
        for c in all { advice[String(c.path.dropFirst(home.count + 1))] = c }
        XCTAssertNil(advice[".claude"], "拆开之后不再列整个")
        XCTAssertEqual(advice[".claude/projects"]?.advice, MoveAdvice(.move, "以前的会话，打开时才读"), "验证过的，最近在写也能搬")
        XCTAssertEqual(advice[".claude/projects"]?.title, "~/.claude/projects"); XCTAssertEqual(advice[".claude/projects"]?.isSuggested, true)
        XCTAssertEqual(advice[".claude/plugins"]?.advice.verdict, .stay, "应用内部别的文件夹由用户决定")
        XCTAssertEqual(advice["Documents/课程"]?.advice.verdict, .move); XCTAssertEqual(advice["Documents/个人"]?.isKeptByUser, true)
        XCTAssertEqual(advice["Downloads/old"]?.advice.verdict, .move); XCTAssertNil(advice["Downloads/a.dmg"], "安装包在清理页")
        XCTAssertEqual(advice["Library/Application Support/Tool/update"]?.advice, MoveAdvice(.kept, "应用更新要用"))
        XCTAssertEqual(advice["Library/Application Support/Tool/store"]?.advice.verdict, .stay)
        XCTAssertEqual(advice["Library/Application Support/Plain"]?.advice.verdict, .move)
        XCTAssertEqual(advice["Library/Application Support/Google"]?.advice, MoveAdvice(.kept, "浏览器一直在读写"))

        // 应用开着时单独放一栏，不能勾
        let usage = Usage(running: [.init(name: "Claude", cwd: "/", files: ["/Applications/Claude.app/Contents/MacOS/Claude"])])
        let busy = MoveAdvisor.candidates(items: items, guard: .load(), files: OpenFiles(entries: []), usage: usage, now: Date(), minimum: 1)
            .first { $0.title == "~/.claude/projects" }
        XCTAssertEqual(busy?.advice, MoveAdvice(.busy, "退出 Claude 后再搬")); XCTAssertEqual(busy?.isSuggested, false, "可以勾，但不预先勾上")
    }

    /// 真的起一个程序再关掉；不相干的、系统的不能碰
    func testQuitClosesOnlyHolders() throws {
        try write(".faketool/data/x"); try write("other/x")
        for name in ["faketool", "bystander"] {
            try fm.copyItem(atPath: "/bin/sleep", toPath: home + "/" + name)
            // 系统程序的副本带着原来的签名，一启动就会被系统结束，要重新签
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign"); sign.arguments = ["-f", "-s", "-", home + "/" + name]; sign.standardError = FileHandle.nullDevice
            try sign.run(); sign.waitUntilExit()
        }
        func start(_ exe: String, cwd: String) throws -> Process {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: home + "/" + exe); p.arguments = ["60"]; p.currentDirectoryURL = URL(fileURLWithPath: home + "/" + cwd)
            try p.run()
            return p
        }
        let owner = try start("faketool", cwd: "other"), holder = try start("bystander", cwd: ".faketool/data"), stranger = try start("bystander", cwd: "other")
        defer { [owner, holder, stranger].forEach { if $0.isRunning { $0.terminate() } } }
        usleep(300_000)
        XCTAssertTrue(owner.isRunning && holder.isRunning && stranger.isRunning)
        let path = home + "/.faketool/data"
        XCTAssertEqual(Set(AppQuit.targets([path]).map(\.pid)), [owner.processIdentifier, holder.processIdentifier], "按名字认出主人，按位置认出占用的")
        XCTAssertEqual(AppQuit.quit([path], patience: 0.2), [])
        owner.waitUntilExit(); holder.waitUntilExit()
        XCTAssertTrue(stranger.isRunning, "不相干的不动")
    }

    func testQuitTargets() {
        let usage = Usage(running: [
            .init(name: "Helper", cwd: "/", files: ["/Applications/Fake.app/Contents/Frameworks/Fake Helper.app/Contents/MacOS/Helper"], pid: 901),
            .init(name: "fake", cwd: "/", files: ["/opt/homebrew/bin/fake"], pid: 902), .init(name: "launchd", cwd: "/", files: ["/sbin/launchd"], pid: 1),
            .init(name: "cfprefsd", cwd: home + "/.fake", files: ["/usr/sbin/cfprefsd"], pid: 903), .init(name: "mds", cwd: home + "/.fake", files: ["/x/mds"], pid: 904),
            .init(name: "me", cwd: home + "/.fake", files: ["/x/me"], pid: getpid()),
            .init(name: "Python", cwd: home + "/.fake", files: ["/opt/homebrew/Python.app/Contents/MacOS/Python"], pid: 905)])
        let found = AppQuit.targets([home + "/.fake"], usage: usage, files: nil)
        XCTAssertEqual(found.map(\.name), ["Fake", "fake", "Python"]); XCTAssertEqual(found.map(\.bundle), ["/Applications/Fake.app", nil, nil], "跑脚本的 Python 不算应用")
    }

    /// 同一块盘上的卷剩余空间一样；挂进应用目录里的专用卷不能当目标
    func testDefaultVolume() {
        func v(_ id: String, _ mount: String, _ free: Int64) -> DiskVolume { DiskVolume(id: id, uuid: id, name: id, fileSystem: "apfs", mountPoint: mount, total: 9, free: free) }
        let all = [v("private", home + "/Library/Containers/x/old", 9), v("small", "/Volumes/S", 3), v("big", "/Volumes/B", 8)]
        XCTAssertEqual(MovedItems.usable(all).map(\.id), ["small", "big"])
        XCTAssertEqual(MovedItems.defaultVolume(all, moved: [])?.id, "big")
        let used = MovedItem(home: "a", volume: "small", volumeName: "", inside: "a", bytes: 1, date: .now)
        XCTAssertEqual(MovedItems.defaultVolume(all, moved: [used])?.id, "small", "接着往以前搬的那个放")
        XCTAssertNil(MovedItems.defaultVolume([all[0]], moved: []))
    }

    func testKeepChoices() throws {
        try write("Papers/a"); try write("Documents/证件/a"); try write("Developer/x/a"); try write("Library/a"); try write(".hidden/a"); try write("Deep/in/a")
        XCTAssertNil(KeepList.add(home + "/Deep/in"))
        XCTAssertEqual(KeepList.choices().map(\.rel), ["Deep/in", "Deep", "Developer", "Developer/x", "Documents", "Documents/证件", "Papers"])
    }

    /// 改名只在同一个卷里有效：把下载的文件收进来的脚本，搬走后会失败
    func testFoldersFedByScriptsStay() throws {
        try write("Developer/inbox/.git/x", days: 90); try write("Developer/inbox/tools/collect.py", "src = '~/Downloads'\nos.rename(src, dst)", days: 90)
        try write("Developer/shell/Makefile", days: 90); try write("Developer/shell/run.sh", "cd ~/Downloads\nmv *.pdf \"$HERE\"", days: 90)
        try write("Developer/reader/go.mod", days: 90); try write("Developer/reader/a.py", "open('~/Downloads/x')", days: 90)
        try write("Developer/other/go.mod", days: 90); try write("Developer/other/a.py", "os.rename(a, b)", days: 90)
        try write("Developer/deps/package.json", days: 90); try write("Developer/deps/node_modules/x/a.js", "Downloads; fs.rename(a)", days: 90)
        try write("Developer/live/go.mod", days: 90)
        // 脚本正开着，工作目录就在项目里
        let usage = Usage(running: [.init(name: "python3", cwd: home + "/Developer/live", files: ["/usr/bin/python3"])])
        let advice = Dictionary(uniqueKeysWithValues: MoveAdvisor.candidates(items: [], guard: .load(), files: OpenFiles(entries: []), usage: usage, now: Date(), minimum: 1)
            .map { ($0.title, $0.advice) })
        for name in ["inbox", "shell"] { XCTAssertEqual(advice[name], MoveAdvice(.stay, "有脚本从下载文件夹移动文件"), name) }
        for name in ["reader", "other", "deps"] { XCTAssertEqual(advice[name]?.verdict, .move, name) }
        XCTAssertEqual(advice["live"], MoveAdvice(.stay, "python3 正在使用"))
        XCTAssertEqual(MoveAdvisor.inspect(home + "/Developer/inbox").advice.verdict, .stay)
    }

    /// uv 和 pnpm 靠同一个卷里克隆、硬链接省空间，搬走反而更占
    func testSharedStoresStay() throws {
        for p in [".cache/uv", ".local/share/uv", ".local/share/pnpm", "Library/pnpm", "Library/Caches/pnpm", ".pnpm-store", "Developer/x/.pnpm-store"] {
            try write(p + "/v/a")
            XCTAssertEqual(MoveGuard.load().check(home + "/" + p), .stay(MoveGuard.sharesSpace), p)
            XCTAssertEqual(MoveGuard.load().check(home + "/" + p + "/v"), .stay(MoveGuard.sharesSpace), p)
        }
    }

    // MARK: 数据库

    /// 没变过的直接用存着的，只重新量变了的
    func testIndexMeasuresOnlyChanges() throws {
        for n in ["A", "B", "C"] { try write("\(n)/f", String(repeating: "x", count: 5000), days: 90) }
        usleep(1_200_000)   // 等文件事件写进日志
        func run(_ mode: FolderIndex.Mode) -> (all: [String: MoveCandidate], measured: Int) {
            let index = FolderIndex(mode)
            let all = MoveAdvisor.candidates(items: [], guard: .load(), files: OpenFiles(entries: []), usage: Usage(running: []), now: Date(), minimum: 1, index: index)
            index.save(list: all)
            return (Dictionary(uniqueKeysWithValues: all.map { ($0.title, $0) }), index.measured)
        }
        func stored() -> [String: MoveCandidate] { Dictionary(uniqueKeysWithValues: MoveAdvisor.stored().map { ($0.title, $0) }) }
        XCTAssertEqual(stored().count, 0, "没存过时是空的")
        let first = run(.changed)
        XCTAssertEqual(first.measured, 3); XCTAssertEqual(first.all.count, 3)
        let second = run(.changed)
        XCTAssertEqual(second.measured, 0, "没变过就一个都不量"); XCTAssertEqual(second.all["A"], first.all["A"])
        XCTAssertEqual(stored(), second.all, "原样读出来")

        try write("B/g", String(repeating: "y", count: 90000)); try fm.removeItem(atPath: home + "/C"); try write("D/f", "新的")
        usleep(1_200_000)
        XCTAssertEqual(stored()["B"]?.bytes, first.all["B"]?.bytes, "先用旧的显示")
        XCTAssertNil(stored()["C"], "已经删掉的不显示")
        XCTAssertNil(KeepList.add(home + "/A")); XCTAssertNil(stored()["A"], "刚设置成留在 Mac 的不显示"); XCTAssertNil(KeepList.remove("A"))
        let third = run(.changed)
        XCTAssertEqual(third.measured, 2, "只量变了的和新的")
        XCTAssertGreaterThan(third.all["B"]!.bytes, first.all["B"]!.bytes + 80000)
        XCTAssertEqual(Set(third.all.keys), ["A", "B", "D"])
        XCTAssertEqual(run(.full).measured, 3)

        // 索引坏了不影响使用，重新量就好
        try Data("坏".utf8).write(to: URL(fileURLWithPath: FolderIndex.file))
        XCTAssertEqual(run(.changed).measured, 3)
    }

    /// 问过模型的一个月内不再问，换语言要重新问
    func testOpinionsAreRemembered() {
        XCTAssertEqual(FolderIndex.opinions(), [:])
        let one = MoveAdvisor.Opinion(kind: .private, reason: "合同")
        FolderIndex.save(["/x": one])
        XCTAssertEqual(FolderIndex.opinions(), ["/x": one])
        Language.isEnglish = true
        defer { Language.isEnglish = false }
        XCTAssertEqual(FolderIndex.opinions(), [:])
    }

    // MARK: 合同和证件

    func testPrivateNames() {
        for name in ["租房合同.pdf", "身份证正反面.jpg", "Passport_scan.png", "2025 invoice-03.pdf", "My-Resume.docx", "体检报告.pdf", "CONTRACT.PDF"] {
            XCTAssertTrue(PrivateFiles.matches(name), name)
        }
        for name in ["taxonomy.pdf", "presume.md", "contractor.txt", "风景.jpg", "contracted.csv"] { XCTAssertFalse(PrivateFiles.matches(name), name) }
    }

    func testPrivateFoldersStay() throws {
        try write("Scans/2020/租房合同.pdf", days: 400); try write("证件/a.bin", days: 400); try write("Taxes/2019/x.pdf", days: 400)
        try write("Code/package.json", days: 400); try write("Code/invoice.js", days: 400); try write("Code/node_modules/p/contract.pdf", days: 400)
        for i in 0..<6 { try write("Reading/book\(i).pdf", days: 400) }
        let all = Dictionary(uniqueKeysWithValues: MoveAdvisor.candidates(items: [], guard: .load(), files: OpenFiles(entries: []), usage: Usage(running: []), now: Date(), minimum: 1)
            .map { ($0.title, $0) })
        for name in ["Scans", "证件", "Taxes"] {
            XCTAssertEqual(all[name]?.advice, MoveAdvice(.stay, "可能有合同或证件"), name)
            XCTAssertEqual(all[name]?.isPrivate, true); XCTAssertEqual(all[name]?.canSelect, true, "用户坚持的话还能勾")
        }
        XCTAssertEqual(all["Code"]?.isSuggested, true, "代码和依赖里的不算")
        let reading = try XCTUnwrap(all["Reading"])
        XCTAssertEqual(reading.advice.verdict, .move)
        XCTAssertFalse(reading.isSuggested, "大多是文档，不预先勾选")
        XCTAssertEqual(reading.samples.count, 6)
        // 模型看过之后才勾上，或者留下
        XCTAssertEqual(MoveAdvisor.merge([reading], [reading.path: .init(kind: .move, reason: "电子书")])[0].isSuggested, true)
        let kept = MoveAdvisor.merge([reading], [reading.path: .init(kind: .private, reason: "随便")])[0]
        XCTAssertEqual(kept.advice, MoveAdvice(.stay, "可能有合同或证件")); XCTAssertTrue(kept.isPrivate)
        XCTAssertEqual(MoveAdvisor.inspect(home + "/Scans").advice.verdict, .stay); XCTAssertTrue(MoveAdvisor.inspect(home + "/Scans").isPrivate)
    }

    /// 模型的回答不可信：字段、取值对不上的都忽略
    func testModelAnswersAreUntrusted() {
        let asked = (0..<8).map { candidate("p\($0)", .move) }
        let out = MoveAdvisor.parse(#"""
        {"items":[{"i":0,"v":"private","r":"证件"},{"i":0,"v":"move","r":"改口"},{"i":1,"v":"delete","r":"x"},{"i":2,"r":"x"},{"i":"3","v":"move","r":"x"},
        {"i":4,"v":"stay"},{"i":5,"v":"stay","r":"一\n二\u202e三"},{"i":-1,"v":"move","r":"x"},{"i":6,"v":"stay","r":"AI 模型"},"x",{"i":7,"v":"stay","r":"\#(String(repeating: "长", count: 90))"}]}
        """#, asked)
        XCTAssertEqual(Set(out.keys), Set([0, 5, 6, 7].map { asked[$0].path }))
        XCTAssertEqual(out[asked[0].path]?.kind, .private)
        XCTAssertEqual(out[asked[5].path]?.reason, "一二三")
        XCTAssertEqual(out[asked[6].path]?.reason, "")
        XCTAssertEqual(out[asked[7].path]?.reason.count, 24)
        XCTAssertEqual(MoveAdvisor.parse("没有 JSON", asked), [:]); XCTAssertEqual(MoveAdvisor.parse(#"{"items":{"i":0}}"#, asked), [:])
    }

    private func candidate(_ rel: String, _ verdict: MoveAdvice.Verdict) -> MoveCandidate {
        MoveCandidate(path: home + "/" + rel, title: "secret-group/" + (rel as NSString).lastPathComponent, kind: .project, bytes: 3_000_000_000,
                      modified: Date(timeIntervalSince1970: 0), advice: MoveAdvice(verdict, "本机"))
    }

    /// 模型只能把「建议搬」改成留下，或者改写理由
    func testModelCannotLoosenRules() {
        let all = [candidate("a", .move), candidate("b", .move), candidate("c", .stay), candidate("d", .kept), candidate("e", .locked), candidate("f", .clean)]
        for kind in [MoveAdvisor.Opinion.Kind.move, .stay, .private] {
            let everything = Dictionary(uniqueKeysWithValues: all.map { ($0.path, MoveAdvisor.Opinion(kind: kind, reason: "都搬")) })
            let merged = MoveAdvisor.merge(all, everything)
            XCTAssertEqual(Array(merged[2...]), Array(all[2...]), "不是建议搬的，一个字都不改")
            XCTAssertEqual(merged[0].advice.verdict, kind == .move ? .move : .stay)
        }
        let asked = Array(all.prefix(2))
        let parsed = MoveAdvisor.parse(#"好的 {"items":[{"i":0,"v":"stay","r":"常用脚本"},{"i":1,"v":"locked","r":"x"},{"i":9,"v":"move","r":"x"}]}"#, asked)
        XCTAssertEqual(MoveAdvisor.merge(all, parsed).prefix(2).map(\.advice), [MoveAdvice(.stay, "常用脚本"), MoveAdvice(.move, "本机")])
    }

    /// 发给模型的只有名称、大小、日期、类别和几个文件名
    func testPathsAreNotSent() throws {
        for i in 0..<20 { try write("Reading/deep-folder/book\(i).pdf") }
        let samples = FolderFacts.read([home + "/Reading"])[0].samples
        XCTAssertEqual(samples.count, FolderFacts.sampleCount)
        let one = candidate("hidden-parent/thing", .move)
        let sent = MoveAdvisor.payload([MoveCandidate(path: one.path, title: one.title, kind: .folder, bytes: 1, modified: nil, advice: one.advice, samples: samples)])
        XCTAssertTrue(sent.contains("thing")); XCTAssertTrue(sent.contains("book0.pdf")); XCTAssertFalse(sent.contains("deep-folder"))
        for secret in ["hidden-parent", "secret-group", home, "Users"] { XCTAssertFalse(sent.contains(secret), secret) }
        // 搬走的记录不会出现在别的查询里
        try MovedItems.add(MovedItem(home: "secret/project", volume: "U", volumeName: "secret-disk", inside: "Mac/secret/project", bytes: 1, date: .now))
        for tool in AIAgent.makeTools(items: [], wechat: .notInstalled) { XCTAssertFalse(tool.handler([:]).contains("secret"), tool.name) }
        XCTAssertFalse(AIContext.build(items: [], wechat: nil, free: 1, total: 2).contains("secret"))
        XCTAssertTrue(History.load().isEmpty)
    }
}
