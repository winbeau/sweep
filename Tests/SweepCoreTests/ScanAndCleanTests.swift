import XCTest
@testable import SweepCore

/// 在临时家目录里真扫、真删
final class ScanAndCleanTests: XCTestCase {
    var home = ""
    let fm = FileManager.default

    override func setUpWithError() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("sweep-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        home = String(cString: realpath(dir.path, nil))
        Paths.homeOverride = home
    }

    override func tearDown() {
        Paths.homeOverride = NSTemporaryDirectory() + "sweep-idle"
        try? fm.removeItem(atPath: home)
    }

    @discardableResult
    func write(_ rel: String, _ size: Int = 200_000) throws -> String {
        let path = home + "/" + rel
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 7, count: size).write(to: URL(fileURLWithPath: path))
        return path
    }

    func exists(_ rel: String) -> Bool { fm.fileExists(atPath: home + "/" + rel) }

    private func du(_ path: String) throws -> Int64 {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/du")
        p.arguments = ["-sk", path]
        p.standardOutput = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Int64(text.split(separator: "\t")[0])! * 1024
    }

    func testSizesMatchDu() throws {
        for i in 0..<300 { try write("tree/d\(i % 17)/e\(i % 5)/f\(i)", i * 137) }
        try fm.linkItem(atPath: home + "/tree/d1/e1/f1", toPath: home + "/tree/hard")      // 硬链接只算一次
        try fm.linkItem(atPath: home + "/tree/d16/e1/f16", toPath: home + "/tree/d1/hard")
        try write("outside/big", 5_000_000)
        try fm.createSymbolicLink(atPath: home + "/tree/link", withDestinationPath: home + "/outside")   // 不跟随
        let sparse = open(home + "/tree/sparse", O_CREAT | O_RDWR, 0o600)
        ftruncate(sparse, 1 << 30); close(sparse)                                          // 稀疏文件不按长度算
        XCTAssertEqual(Sizing.bytesSync(home + "/tree"), try du(home + "/tree"))
        XCTAssertEqual(Sizing.bytes(of: [home + "/nope", home + "/tree/link"]), [0, 0])
    }

    func testInstallersAreListedOneByOneAndNothingElseIsTouched() async throws {
        try write("Downloads/App.dmg"); try write("Downloads/Keep.dmg")
        try write("Downloads/论文.pdf"); try write("Downloads/folder/inner.dmg")
        let items = await Scanner.scan().filter { $0.target.id == "installers" }
        XCTAssertEqual(items.map(\.target.title).sorted(), ["App.dmg", "Keep.dmg"])

        let result = Cleaner.clean(items: items.filter { $0.target.title == "App.dmg" })
        XCTAssertEqual(result.deleted.count, 1)
        XCTAssertFalse(exists("Downloads/App.dmg"))
        XCTAssertTrue(exists("Downloads/Keep.dmg"))
        XCTAssertTrue(exists("Downloads/论文.pdf"))
        XCTAssertTrue(exists("Downloads/folder/inner.dmg"))
    }

    func testTrashIsEmptiedButKept() async throws {
        try write(".Trash/a"); try write(".Trash/b/c")
        let items = await Scanner.scan().filter { $0.target.id == "trash" }
        XCTAssertEqual(Cleaner.clean(items: items).deleted.count, 1)
        XCTAssertTrue(exists(".Trash"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: home + "/.Trash"), [])
    }

    func testProtectedAndSymlinkedTargetsCannotBeSelected() async throws {
        try write("Library/Application Support/Claude/vm_bundles/x.bundle/rootfs.img")
        try write("nas/uv/pkg")
        try fm.createDirectory(atPath: home + "/.cache", withIntermediateDirectories: true)
        try write("Library/Caches/pip/wheel")
        let items = await Scanner.scan()
        let vm = try XCTUnwrap(items.first { $0.target.id == "claude-vm" })
        XCTAssertNil(vm.blocked, "保护目录里只单独放行这一个")
        XCTAssertNotNil(Safety.validate(path: vm.path, target: vm.target), "整个文件夹不放行")
        let beside = CleanupTarget(id: "x", title: "", tier: .reclaimable, category: "",
                                   template: "~/Library/Application Support/Claude", note: "")
        XCTAssertNotNil(Safety.validate(path: beside.template, target: beside))
        XCTAssertTrue(try XCTUnwrap(items.first { $0.target.id == "pip" }).canSelect)

        // 扫描后目录被换成符号链接：动手前的复查要拦住
        let uv = CleanupTarget(id: "uv", title: "uv", tier: .reclaimable, category: "", template: "~/.cache/uv", note: "")
        try fm.createSymbolicLink(atPath: home + "/.cache/uv", withDestinationPath: home + "/nas/uv")
        let result = Cleaner.clean(items: [ScanItem(target: uv, path: home + "/.cache/uv", bytes: 1)])
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertTrue(exists("nas/uv/pkg"))
    }

    /// 虚拟机文件夹里混着会话数据：只删镜像，大小也只算镜像
    func testVMCleaningKeepsSessionData() async throws {
        let bundle = "Library/Application Support/Claude/vm_bundles/claudevm.bundle/"
        let images = ["rootfs.img", "rootfs.img.zst", ".rootfs.img.origin", ".rootfs.img.zst.origin", "initrd", "initrd.zst", ".initrd.origin", "vmlinuz", "vmlinuz.zst", ".vmlinuz.origin"]
        let kept = ["sessiondata.img", "sessiondata.img.bak", ".cowork-adopted", "machineIdentifier", "vmIP", "sub/rootfs.img"]
        for name in images { try write(bundle + name, 100_000) }
        for name in kept { try write(bundle + name, 5_000_000) }
        try write("Library/Application Support/Claude/vm_bundles/rootfs.img"); try write("Library/Application Support/Claude/rootfs.img")
        let items = await Scanner.scan()
        let vm = try XCTUnwrap(items.first { $0.target.id == "claude-vm" })
        XCTAssertEqual(vm.bytes, Sizing.bytes(of: images.map { home + "/" + bundle + $0 }).reduce(0, +))
        XCTAssertLessThan(vm.bytes, 5_000_000)
        XCTAssertEqual(vm.target.note, "保留会话数据，使用时重新下载其余部分")

        // 旧版本存下来的扫描结果指的是整个文件夹，照样不能多删
        let old = CleanupTarget(id: "claude-vm", title: "", tier: .reclaimable, category: "", template: vm.target.template, note: "")
        XCTAssertEqual(Cleaner.clean(items: [ScanItem(target: old, path: vm.path, bytes: 1)]).deleted.count, 1)
        for name in images { XCTAssertFalse(exists(bundle + name), name) }
        for name in kept { XCTAssertTrue(exists(bundle + name), name) }
        XCTAssertTrue(exists("Library/Application Support/Claude/vm_bundles/rootfs.img")); XCTAssertTrue(exists("Library/Application Support/Claude/rootfs.img"))
        XCTAssertEqual(Cleaner.clean(items: [ScanItem(target: old, path: vm.path, bytes: 1)]).failed.first?.1, "没有可以删的镜像")
    }

    func testAllowlistRespectsPathBoundary() {
        let npm = CleanupTarget(id: "npm", title: "", tier: .reclaimable, category: "", template: "~/.npm", note: "")
        XCTAssertNil(Safety.validate(path: "~/.npm", target: npm))
        XCTAssertNotNil(Safety.validate(path: "~/.npmrc", target: npm))
        XCTAssertNotNil(Safety.validate(path: "~/.npm/../.ssh", target: npm))
    }

    func testIncrementalScanSeesChanges() async throws {
        try write("Library/Caches/pip/a", 1_000_000); try write(".npm/x", 1_000_000)
        func size(_ id: String, _ items: [ScanItem]) -> Int64 { items.first { $0.target.id == id }!.bytes }
        let first = await Scanner.scan()
        try await Task.sleep(for: .seconds(1))
        try write("Library/Caches/pip/b", 3_000_000)
        try await Task.sleep(for: .seconds(1))   // 等事件落进日志
        let second = await Scanner.scan(incremental: true)
        XCTAssertGreaterThan(size("pip", second), size("pip", first) + 2_900_000)
        XCTAssertEqual(size("npm", second), size("npm", first))
    }

    func testOneCleanCountsOnce() {
        func record(_ ts: TimeInterval) -> HistoryRecord {
            HistoryRecord(ts: ts, target: "t", title: "t", path: "", bytes: 10, freed: 10, action: "clean")
        }
        let day = 86400.0
        let t = History.treadmill((0..<50).map { record(Double($0)) } + [record(4 * day), record(8 * day)])["t"]!
        XCTAssertEqual(t.count, 3)
        XCTAssertEqual(t.intervalDays, 4, accuracy: 0.01)
        XCTAssertEqual(t.totalBytes, 520)
    }

    func testHistoryRoundTrip() {
        let r = HistoryRecord(ts: 1, target: "uv", title: "uv 缓存", path: "/p", bytes: 5, freed: 5, action: "clean")
        History.append([r, r])
        XCTAssertEqual(History.load().map(\.title), ["uv 缓存", "uv 缓存"])
    }

    func testGroupsSumAndSort() {
        func item(_ title: String, _ bytes: Int64, _ group: String?) -> ScanItem {
            ScanItem(target: CleanupTarget(id: title, title: title, tier: .reclaimable, category: "",
                                           template: "/" + title, note: "", group: group),
                     path: "/" + title, bytes: bytes)
        }
        let groups = ScanGroup.build([item("a", 5, "R"), item("b", 6, nil), item("c", 7, "R"), item("z", 0, nil)])
        XCTAssertEqual(groups.map(\.title), ["R", "b"])
        XCTAssertEqual(groups[0].bytes, 12)
    }
}

extension ScanAndCleanTests {
    /// 移到隔离区 → 还原 → 彻底删除，全程在临时家目录里
    func testWeChatQuarantineRoundTrip() throws {
        defer { WeChat.runningOverride = nil }
        WeChat.runningOverride = true
        XCTAssertFalse(WeChat.clean(WeChatChoice()).ok)
        WeChat.runningOverride = false
        let account = "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_t"
        let img = account + "/msg/attach/c/2024-01/Img/"
        let old = Date(timeIntervalSinceNow: -5 * 86400)
        for name in ["a.dat", "a_t.dat", "orphan_h.dat", "lonely_t.dat"] {
            let path = try write(img + name, 2_000_000)
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: path)
        }
        try write(img + "a_h.dat", 2_000_000)   // 刚改过的不动

        let r = WeChat.clean(WeChatChoice())
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.moved.map(\.rel), ["msg/attach/c/2024-01/Img/a_t.dat"])
        XCTAssertFalse(exists(img + "a_t.dat"))
        for name in ["a.dat", "a_h.dat", "orphan_h.dat", "lonely_t.dat"] { XCTAssertTrue(exists(img + name), name) }
        XCTAssertEqual(WeChat.quarantined().map(\.id), [r.batch])

        XCTAssertEqual(WeChat.restore(batch: r.batch).count, 1)
        XCTAssertTrue(exists(img + "a_t.dat"))
        XCTAssertFalse(WeChat.purge(batch: "../.."))
        let again = WeChat.clean(WeChatChoice())
        XCTAssertTrue(WeChat.purge(batch: again.batch))
        XCTAssertEqual(WeChat.quarantined(), [])
    }

    func testLoginItemMigratesKeepAlive() throws {
        LoginItem.migrate()
        XCTAssertFalse(LoginItem.isInstalled)   // 没设过自启的不会凭空多出来
        func write(_ plist: [String: Any]) throws {
            try fm.createDirectory(atPath: home + "/Library/LaunchAgents", withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: URL(fileURLWithPath: LoginItem.plistPath))
        }
        try write(["Label": LoginItem.label, "ProgramArguments": ["/Applications/Sweep.app/x"], "RunAtLoad": true, "KeepAlive": true])
        LoginItem.migrate()
        let plist = try XCTUnwrap(NSDictionary(contentsOfFile: LoginItem.plistPath))
        XCTAssertEqual(plist["KeepAlive"] as? [String: Bool], ["SuccessfulExit": false])
        XCTAssertEqual(plist["ProgramArguments"] as? [String], ["/Applications/Sweep.app/x"])
    }

    /// 测试机的「应用程序」可能有上百 GB，扫进去会拖垮所有测试
    func testScanStaysInsideTemporaryHome() {
        for target in Targets.registry { XCTAssertTrue(Paths.expand(target.template).hasPrefix(Paths.home + "/"), target.id) }
    }
}
