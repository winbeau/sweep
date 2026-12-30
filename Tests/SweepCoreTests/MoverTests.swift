import XCTest
@testable import SweepCore

/// 在临时磁盘镜像上真的搬一遍。不管哪一步出错，原件都要完好
final class MoverTests: DiskTestCase {
    /// 建镜像要一秒多，全部测试共用一个，每次用完清空
    private static var shared: TestImage?
    private var disk: TestImage!
    private var tools = MoveTools()

    override func setUpWithError() throws {
        try super.setUpWithError()
        if Self.shared == nil {
            let dir = fm.temporaryDirectory.path + "/sweep-disk-" + UUID().uuidString
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            Self.shared = try TestImage(in: String(cString: realpath(dir, nil)))
        }
        disk = Self.shared
        tools.openFiles = { OpenFiles(entries: []) }
        tools.usage = { Usage(running: []) }
    }

    override func tearDown() {
        disk?.clear()
        super.tearDown()
    }

    override class func tearDown() {
        shared?.destroy()
        shared = nil
        super.tearDown()
    }

    @discardableResult
    private func out(_ rel: String, _ control: MoveControl = MoveControl()) -> Result<MovedItem, Error> {
        Mover.moveOut(home + "/" + rel, to: disk.volume, control: control, tools: tools)
    }
    private func reason<T>(_ r: Result<T, Error>) -> String? { if case .failure(let e) = r { return Mover.reason(e) } else { return nil } }

    /// 原件没动、硬盘上没有留下东西、没有记录
    private func assertUntouched(_ rel: String, _ before: TreeSnapshot, file: StaticString = #filePath, line: UInt = #line) throws {
        let now = try TreeSnapshot.take(home + "/" + rel)
        XCTAssertTrue(before.looksLike(now) && now.nodes[""]?.inode == before.nodes[""]?.inode, "原件变了", file: file, line: line)
        XCTAssertEqual(MovedItems.load(), [], file: file, line: line)
        XCTAssertEqual(leftovers(), [], file: file, line: line)
    }

    private func leftovers() -> [String] {
        let onDisk = (fm.enumerator(atPath: disk.mount + "/Mac")?.allObjects as? [String] ?? []).map { "盘 " + $0 }
        let hidden = (fm.enumerator(atPath: home)?.allObjects as? [String] ?? []).filter { $0.contains(".sweep-") }
        return onDisk + hidden + MoveJournal.all().map { "记录 " + $0.step.rawValue }
    }

    private func sample() throws {
        try write("data/a/一.txt", "一", days: 50); try write("data/b.txt", "二")
    }

    // MARK: 正常流程

    func testMoveOutKeepsEverythingAndComesBack() throws {
        try sample()
        let data = home + "/data"
        try write("data/locked/secret", "只读"); chmod(data + "/locked/secret", 0o400); chmod(data + "/locked", 0o500)
        try write("data/run.sh", "#!/bin/sh"); chmod(data + "/run.sh", 0o751)
        try fm.createSymbolicLink(atPath: data + "/rel", withDestinationPath: "b.txt")
        try fm.createSymbolicLink(atPath: data + "/dead", withDestinationPath: "/no/where")
        XCTAssertEqual("红色".withCString { setxattr(data + "/b.txt", "com.test.tag", $0, strlen($0), 0, 0) }, 0)
        let sparse = open(data + "/sparse", O_CREAT | O_RDWR, 0o644)
        XCTAssertEqual(ftruncate(sparse, 200_000_000), 0); XCTAssertEqual(pwrite(sparse, "x", 1, 150_000_000), 1); close(sparse)
        try write("data/flag"); XCTAssertEqual(chflags(data + "/flag", UInt32(UF_IMMUTABLE)), 0)
        // 套接字的路径有长度限制，用相对路径建
        let fd = socket(AF_UNIX, SOCK_STREAM, 0); defer { close(fd) }
        var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: "s.sock".utf8) }
        let old = fm.currentDirectoryPath; XCTAssertTrue(fm.changeCurrentDirectoryPath(data))
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        XCTAssertTrue(fm.changeCurrentDirectoryPath(old)); XCTAssertEqual(bound, 0)

        let before = try TreeSnapshot.take(data), attributes = ContentCheck.attributes(data + "/b.txt")
        let phases = Phases()
        let item = try Mover.moveOut(data, to: disk.volume, control: MoveControl(), tools: tools, progress: { phases.add($0) }).get()
        XCTAssertEqual(phases.seen, [.checking, .copying, .comparing, .finishing])

        let there = disk.mount + "/Mac/data"
        XCTAssertEqual(Links.target(data), there, "绝对路径的链接")
        XCTAssertEqual(read("data/a/一.txt"), "一", "照原路径能用")
        XCTAssertTrue(before.looksLike(try TreeSnapshot.take(there)), "权限、大小、时间、链接都一样")
        XCTAssertEqual(ContentCheck.attributes(there + "/b.txt"), attributes)
        XCTAssertEqual(attributes?["com.test.tag"], Data("红色".utf8))
        XCTAssertFalse(fm.fileExists(atPath: there + "/s.sock"))
        XCTAssertLessThan(Sizing.bytesSync(there + "/sparse"), 20_000_000, "空洞还在")
        XCTAssertEqual(MovedItems.load(), [item]); XCTAssertEqual(MovedItems.state(of: item), .linked)
        XCTAssertEqual(leftovers().filter { !$0.hasPrefix("盘 data") }, [], "只读文件夹里的原件也删干净了")

        XCTAssertNil(reason(Mover.moveBack(item, control: MoveControl(), tools: tools)))
        XCTAssertTrue(before.looksLike(try TreeSnapshot.take(data)))
        XCTAssertEqual(MovedItems.load(), []); XCTAssertEqual(leftovers(), [])
    }

    func testSingleFile() throws {
        try write("big.bin", "内容", days: 9)
        let item = try out("big.bin").get()
        XCTAssertEqual(read("big.bin"), "内容"); XCTAssertEqual(FileKind.of(home + "/big.bin"), .link)
        XCTAssertNil(reason(Mover.moveBack(item, control: MoveControl(), tools: tools)))
        XCTAssertEqual(FileKind.of(home + "/big.bin"), .file); XCTAssertEqual(leftovers(), [])
    }

    // MARK: 原件不能删的情况

    func testBadCopyKeepsOriginal() throws {
        try sample()
        let before = try TreeSnapshot.take(home + "/data")
        let good = MoveTools().copy
        /// 每种坏法都要认出来
        let damage: [(String, @Sendable (String) -> Void)] = [
            ("同样大小、同样时间，内容不同", { p in
                let f = p + "/b.txt"; var st = stat(); stat(f, &st)
                try? Data("三".utf8).write(to: URL(fileURLWithPath: f)); utimensat(AT_FDCWD, f, [st.st_atimespec, st.st_mtimespec], 0)
            }),
            ("少一个文件", { p in unlink(p + "/a/一.txt") }),
            ("多一个文件", { p in try? Data("x".utf8).write(to: URL(fileURLWithPath: p + "/more")) }),
            ("权限变了", { p in chmod(p + "/b.txt", 0o600) }),
            ("扩展属性丢了", { p in setxattr(p + "/b.txt", "com.test.x", "y", 1, 0, 0) })
        ]
        for (what, break_) in damage {
            tools.copy = { from, to, control, copied in let r = good(from, to, control, copied); break_(to); return r }
            XCTAssertEqual(reason(out("data")), "复制的内容和原件不一致", what)
            try assertUntouched("data", before)
        }
        tools.copy = { _, to, _, _ in mkdir(to, 0o755); return "硬盘读写出错" }
        XCTAssertEqual(reason(out("data")), "硬盘读写出错")
        try assertUntouched("data", before)
    }

    func testChangedOriginalIsKept() throws {
        try sample()
        let file = home + "/data/b.txt", good = MoveTools().copy, calls = Counter()
        // 比对完、动手之前改的
        tools.usage = { if calls.next() == 2 { try? Data("四".utf8).write(to: URL(fileURLWithPath: file)) }; return Usage(running: []) }
        XCTAssertEqual(reason(out("data")), "复制之后原件又变过")
        XCTAssertEqual(read(file), "四"); XCTAssertEqual(FileKind.of(home + "/data"), .directory); XCTAssertEqual(leftovers(), [])

        // 改名之后还有程序往原件里写
        let again = Counter(), home = home
        tools.usage = {
            if again.next() == 3, let aside = Links.children(home).first(where: { $0.name.hasSuffix("-old") })?.name {
                try? Data("五".utf8).write(to: URL(fileURLWithPath: home + "/\(aside)/b.txt"))
            }
            return Usage(running: [])
        }
        XCTAssertEqual(reason(out("data")), "复制之后原件又变过")
        XCTAssertEqual(read(file), "五"); XCTAssertEqual(FileKind.of(home + "/data"), .directory); XCTAssertEqual(leftovers(), [])
        _ = good
    }

    func testBusyIsRefused() throws {
        try sample()
        let before = try TreeSnapshot.take(home + "/data"), path = home + "/data"
        tools.openFiles = { OpenFiles(entries: [.init(pid: 999991, command: "vim", path: path + "/b.txt")]) }
        XCTAssertEqual(reason(out("data")), "vim正在使用，退出后再试")
        tools.openFiles = { nil }
        XCTAssertEqual(reason(out("data")), "查不到有没有程序在用")
        tools.openFiles = { OpenFiles(entries: []) }
        tools.usage = { Usage(running: [.init(name: "zsh", cwd: path + "/a", files: ["/bin/zsh"])]) }
        XCTAssertEqual(reason(out("data")), "zsh正在使用，退出后再试")
        // 复制完才打开的
        let calls = Counter()
        tools.usage = { Usage(running: calls.next() < 2 ? [] : [.init(name: "node", cwd: "/", files: ["/x/node", path + "/b.txt"])]) }
        XCTAssertEqual(reason(out("data")), "node正在使用，退出后再试")
        try assertUntouched("data", before)

        try write("app.db"); try write("app.db-wal")
        tools.usage = { Usage(running: []) }
        XCTAssertEqual(reason(out("app.db")), "数据库正在使用")

        // 应用开着，即使没打开目录里的文件；搬回也一样
        try write(".fake/data"); let item = try out(".fake").get()
        tools.usage = { Usage(running: [.init(name: "Fake", cwd: "/", files: ["/Applications/Fake.app/Contents/MacOS/Fake"])]) }
        XCTAssertEqual(reason(Mover.moveBack(item, control: MoveControl(), tools: tools)), "Fake正在运行，退出后再试")
        tools.usage = { Usage(running: []) }
        XCTAssertNil(reason(Mover.moveBack(item, control: MoveControl(), tools: tools)))
    }

    /// 真的开着一个文件，用真的 lsof 查，路径里有中文
    func testRealOpenFileIsNoticed() throws {
        try write("资料/文件.txt")
        tools = MoveTools()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tail"); p.arguments = ["-f", "/dev/null"]
        p.standardInput = FileHandle(forReadingAtPath: home + "/资料/文件.txt")
        try p.run(); defer { p.terminate() }
        XCTAssertEqual(reason(out("资料")), "tail正在使用，退出后再试")
        p.terminate(); p.waitUntilExit()
        XCTAssertNil(reason(out("资料")))
    }

    func testExistingTargetIsRefused() throws {
        try sample()
        try write(disk.mount + "/Mac/data/别的", "旧的")
        XCTAssertEqual(reason(out("data")), "硬盘上已有同名的内容")
        XCTAssertEqual(read(disk.mount + "/Mac/data/别的"), "旧的"); XCTAssertEqual(read("data/b.txt"), "二")
        // 硬盘上的文件夹被换成链接，不能顺着写到别处
        try write("sub/data/x")
        try fm.createSymbolicLink(atPath: disk.mount + "/Mac/sub", withDestinationPath: home + "/data")
        XCTAssertEqual(reason(out("sub/data")), "要放的位置被占用")
        XCTAssertEqual(read("sub/data/x"), "x")
    }

    func testMissingDiskAndNoSpace() throws {
        try sample()
        let before = try TreeSnapshot.take(home + "/data"), volume = disk.volume
        tools.free = { _ in 10_000_000 }
        XCTAssertEqual(reason(out("data")), "硬盘空间不够")
        tools.free = { _ in .max / 4 }
        disk.detach()
        // 挂载点还在，只是变成了电脑上的普通文件夹
        XCTAssertTrue(fm.fileExists(atPath: disk.mount))
        XCTAssertEqual(reason(Mover.moveOut(home + "/data", to: volume, control: MoveControl(), tools: tools)), "硬盘未连接")
        try assertUntouched("data", before)
    }

    /// 复制到一半拔掉：原件不动；接回来之后清掉半成品
    func testUnplugDuringCopy() throws {
        try sample()
        let before = try TreeSnapshot.take(home + "/data"), good = MoveTools().copy, disk = disk!
        tools.copy = { from, to, control, copied in _ = good(from, to, control, copied); disk.detach(); return "硬盘断开了" }
        XCTAssertEqual(reason(out("data")), "硬盘断开了")
        XCTAssertTrue(before.looksLike(try TreeSnapshot.take(home + "/data")))
        XCTAssertEqual(MoveJournal.all().map(\.step), [.copying], "记录留着")
        Mover.recover()
        XCTAssertEqual(MoveJournal.all().count, 1)
        try disk.attach()
        Mover.recover()
        try assertUntouched("data", before)
    }

    func testCancel() throws {
        try sample()
        let before = try TreeSnapshot.take(home + "/data"), control = MoveControl(), good = MoveTools().copy
        tools.copy = { from, to, c, copied in _ = good(from, to, c, copied); c.cancel(); return nil }
        let result = out("data", control)
        XCTAssertEqual(reason(result), "已取消")
        try assertUntouched("data", before)
        // 真的 cp 被中断
        let another = MoveControl(); another.cancel()
        XCTAssertEqual(good(home + "/data", disk.mount + "/x", another, { _ in }), "已取消")
    }

    func testExFATIsRefused() throws {
        try sample()
        let exfat = try TestImage(in: root, fs: "ExFAT", name: "EX"); defer { exfat.detach() }
        XCTAssertEqual(reason(Mover.moveOut(home + "/data", to: exfat.volume, control: MoveControl(), tools: tools)), "ExFAT 不能保存链接和权限，先格式化成 APFS")
        // 就算传进来的格式是错的，动手前也会再看一眼真实的
        let v = exfat.volume
        let fake = DiskVolume(id: v.id, uuid: v.uuid, name: "EX", fileSystem: "apfs", mountPoint: v.mountPoint, total: 1)
        XCTAssertEqual(reason(Mover.moveOut(home + "/data", to: fake, control: MoveControl(), tools: tools)), "这种格式不能保存链接和权限，先格式化成 APFS")
        XCTAssertEqual(read("data/b.txt"), "二")
    }

    func testKeptAndUpdaterFoldersAreCheckedAgain() throws {
        try sample()
        XCTAssertNil(KeepList.add(home + "/data"))
        XCTAssertEqual(reason(out("data")), "设置为留在 Mac")
        XCTAssertNil(KeepList.remove("data"))
        // 已经搬走的，设置成保留后仍能搬回
        let item = try out("data").get()
        XCTAssertNil(KeepList.add(home + "/data"))
        XCTAssertNil(reason(Mover.moveBack(item, control: MoveControl(), tools: tools)))
        try write(".fake/data")
        let good = MoveTools().copy, app = home + "/.fake"
        // 复制期间下载好了更新
        tools.copy = { from, to, c, copied in
            let r = good(from, to, c, copied)
            try? FileManager.default.createDirectory(atPath: app + "/pending/Fake.app", withIntermediateDirectories: true)
            return r
        }
        XCTAssertNotNil(reason(out(".fake")))
        XCTAssertEqual(read(".fake/data"), "x"); XCTAssertEqual(leftovers(), [])
    }

    // MARK: 换链接

    func testFailedLinkPutsOriginalBack() throws {
        try sample()
        let before = try TreeSnapshot.take(home + "/data"), seen = Counter()
        tools.link = { target, path in
            // 这时原件已经改名，记录也已经写好
            if FileKind.of(path) == nil, MoveJournal.all().first?.step == .swapping { _ = seen.next() }
            return false
        }
        XCTAssertEqual(reason(out("data")), "不能建立链接")
        XCTAssertEqual(seen.value, 1)
        try assertUntouched("data", before)
        // 链接建到了别处，也算没建成
        tools.link = { _, path in symlink("/tmp", path) == 0 }
        XCTAssertNotNil(reason(out("data")))
    }

    /// 以前搬过其中一部分：跳过那些链接，其余的并进去
    func testMergesPartlyMovedFolder() throws {
        try sample(); try write("data/c/1", "c1"); try write("data/c/2", "c2")
        let first = try out("data/a").get(), second = try out("data/c/1").get()
        XCTAssertEqual(MovedItems.load(), [first, second])
        let item = try out("data").get()
        XCTAssertEqual(MovedItems.load(), [item], "并进来的不再单独记")
        XCTAssertEqual(FileKind.of(home + "/data"), .link)
        for (path, text) in ["data/a/一.txt": "一", "data/b.txt": "二", "data/c/1": "c1", "data/c/2": "c2"] { XCTAssertEqual(read(path), text) }
        XCTAssertEqual(FileKind.of(disk.mount + "/Mac/data/a"), .directory, "没有被链接盖掉")
        XCTAssertEqual(leftovers().filter { $0.contains("sweep-") || $0.hasPrefix("记录") }, [])
        XCTAssertNil(reason(Mover.moveBack(item, control: MoveControl(), tools: tools)))
        XCTAssertEqual(read("data/c/1"), "c1"); XCTAssertEqual(FileKind.of(home + "/data/a"), .directory)
    }

    func testMergeConflictMovesNothing() throws {
        try sample()
        let part = try out("data/a").get()
        try write(disk.mount + "/Mac/data/b.txt", "硬盘上的")
        XCTAssertEqual(reason(out("data")), "硬盘上已有同名但不同的内容")
        XCTAssertEqual(read("data/b.txt"), "二"); XCTAssertEqual(read(disk.mount + "/Mac/data/b.txt"), "硬盘上的")
        XCTAssertEqual(MovedItems.load(), [part]); XCTAssertEqual(MoveJournal.all(), [])
        // 合并时换链接失败，只撤回自己放进去的
        try fm.removeItem(atPath: disk.mount + "/Mac/data/b.txt")
        tools.link = { _, _ in false }
        XCTAssertEqual(reason(out("data")), "不能建立链接")
        XCTAssertEqual(read("data/a/一.txt"), "一"); XCTAssertEqual(read("data/b.txt"), "二")
        XCTAssertEqual(leftovers(), ["盘 data", "盘 data/a", "盘 data/a/一.txt"]); XCTAssertEqual(MovedItems.load(), [part])
        // 指向目的地、但那边已经没有的链接，不能搬
        XCTAssertTrue(TreeRemover.remove(disk.mount + "/Mac/data/a"))
        XCTAssertEqual(reason(out("data")), "里面有失效的链接")
    }

    // MARK: 搬回

    func testMoveBackChecks() throws {
        try sample()
        let item = try out("data").get()
        tools.free = { _ in Mover.reserve }
        XCTAssertEqual(reason(Mover.moveBack(item, control: MoveControl(), tools: tools)), "电脑空间不够")
        tools.free = { _ in .max / 4 }
        let good = tools.copy
        tools.copy = { from, to, c, copied in let r = good(from, to, c, copied); unlink(to + "/b.txt"); return r }
        XCTAssertEqual(reason(Mover.moveBack(item, control: MoveControl(), tools: tools)), "复制的内容和原件不一致")
        tools.copy = good
        XCTAssertEqual(MovedItems.state(of: item), .linked); XCTAssertEqual(MoveJournal.all(), [])
        unlink(home + "/data"); try write("data/new", "新的")
        XCTAssertEqual(reason(Mover.moveBack(item, control: MoveControl(), tools: tools)), "原位置已有别的内容")
        XCTAssertEqual(MovedItems.state(of: item), .replaced); XCTAssertEqual(read("data/new"), "新的")
        XCTAssertEqual(read(disk.mount + "/Mac/data/b.txt"), "二")
        disk.detach()
        XCTAssertEqual(MovedItems.state(of: item), .offline)
        XCTAssertEqual(reason(Mover.moveBack(item, control: MoveControl(), tools: tools)), "硬盘未连接")
    }

    // MARK: 恢复

    /// 在换链接的那一刻停住，得到真实的中间状态
    private func crashWhileSwapping(linked: Bool) throws -> MoveJournal {
        try sample()
        let home = home, disk = disk!, saved = Box<MoveJournal>()
        tools.link = { target, path in
            saved.value = MoveJournal.all().first
            // 把此刻的样子另存一份，之后还原出来，就像程序在这里没了
            _ = MoveTools().copy(home, home + "-crash", MoveControl(), { _ in })
            _ = MoveTools().copy(disk.mount + "/Mac", disk.mount + "/crash", MoveControl(), { _ in })
            return false
        }
        XCTAssertNotNil(reason(out("data")))
        tools.link = MoveTools().link
        XCTAssertTrue(TreeRemover.remove(home) && TreeRemover.remove(disk.mount + "/Mac"))
        XCTAssertEqual(rename(home + "-crash", home), 0); XCTAssertEqual(rename(disk.mount + "/crash", disk.mount + "/Mac"), 0)
        let journal = try XCTUnwrap(saved.value)
        XCTAssertEqual(MoveJournal.all(), [journal]); XCTAssertEqual(journal.step, .swapping)
        XCTAssertNil(FileKind.of(journal.path)); XCTAssertEqual(FileKind.of(journal.aside), .directory)
        if linked { XCTAssertEqual(symlink(disk.mount + "/Mac/data", journal.path), 0) }
        return journal
    }

    private func assertRestored() {
        XCTAssertEqual(FileKind.of(home + "/data"), .directory); XCTAssertEqual(read("data/b.txt"), "二"); XCTAssertEqual(read("data/a/一.txt"), "一")
        XCTAssertEqual(MovedItems.load(), [])
    }

    func testCrashBeforeLink() throws {
        _ = try crashWhileSwapping(linked: false)
        XCTAssertEqual(Mover.recover(), ["「data」没搬完，已放回原位置"])
        assertRestored(); XCTAssertEqual(leftovers(), [])
    }

    func testCrashAfterLinkFinishes() throws {
        _ = try crashWhileSwapping(linked: true)
        XCTAssertEqual(Mover.recover(), [])
        XCTAssertEqual(FileKind.of(home + "/data"), .link); XCTAssertEqual(read("data/b.txt"), "二")
        XCTAssertEqual(MovedItems.load().map(\.home), ["data"]); XCTAssertEqual(MoveJournal.all(), [])
        XCTAssertEqual(leftovers().filter { $0.contains("sweep-") }, [])
    }

    /// 崩溃后用户照着链接改过文件：两份都留
    func testCrashThenEditedKeepsBoth() throws {
        let journal = try crashWhileSwapping(linked: true)
        try write("data/b.txt", "新改的")
        XCTAssertEqual(Mover.recover().count, 1)
        XCTAssertEqual(read("data/b.txt"), "新改的"); XCTAssertEqual(read(journal.aside + "/b.txt"), "二")
        XCTAssertEqual(MoveJournal.all().count, 1)
    }

    /// 换好链接后崩溃又拔了盘：先把原件放回来，接上之后再清硬盘上那份
    func testCrashAndUnplugged() throws {
        _ = try crashWhileSwapping(linked: true)
        disk.detach()
        XCTAssertEqual(Mover.recover(), ["「data」没搬完，已放回原位置"])
        assertRestored(); XCTAssertEqual(MoveJournal.all().map(\.step), [.undone])
        XCTAssertEqual(Mover.recover(), [])
        try disk.attach()
        XCTAssertEqual(Mover.recover(), [])
        assertRestored(); XCTAssertEqual(leftovers(), [])
    }

    /// 原位置又出现了同名的东西：哪一份都不覆盖
    func testCrashThenRecreated() throws {
        let journal = try crashWhileSwapping(linked: false)
        try write("data/x", "应用重建的")
        XCTAssertEqual(Mover.recover().count, 1)
        XCTAssertEqual(read("data/x"), "应用重建的"); XCTAssertEqual(read(journal.aside + "/b.txt"), "二")
    }

    func testCrashWhileRemoving() throws {
        var journal = try crashWhileSwapping(linked: true)
        try MovedItems.add(journal.item)
        journal.step = .removing; try journal.save()
        unlink(journal.aside + "/b.txt")   // 删到一半
        let volume = disk!
        volume.detach()
        XCTAssertEqual(Mover.recover(), [])
        XCTAssertEqual(FileKind.of(journal.aside), .directory, "看不见硬盘上那份时不接着删")
        try volume.attach()
        XCTAssertEqual(Mover.recover(), [])
        XCTAssertNil(FileKind.of(journal.aside)); XCTAssertEqual(read("data/b.txt"), "二"); XCTAssertEqual(MoveJournal.all(), [])
    }

    func testCrashWhileMovingBack() throws {
        try sample()
        let item = try out("data").get(), content = disk.mount + "/Mac/data"
        func journal(_ step: MoveJournal.Step) -> MoveJournal { MoveJournal(id: "T", direction: .back, item: item, mount: disk.mount, inode: 1, step: step) }
        // 复制到一半
        try journal(.copying).save(); try write(journal(.copying).staging("") + "/half")
        XCTAssertEqual(Mover.recover(), [])
        XCTAssertEqual(MovedItems.state(of: item), .linked); XCTAssertEqual(leftovers().filter { $0.contains("sweep-") || $0.hasPrefix("记录") }, [])
        // 链接已经改名，新的还没换上
        var j = journal(.swapping); try j.save()
        XCTAssertNil(MoveTools().copy(content, j.staging(""), MoveControl(), { _ in })); XCTAssertEqual(rename(j.path, j.aside), 0)
        XCTAssertEqual(Mover.recover().count, 1)
        XCTAssertEqual(MovedItems.state(of: item), .linked); XCTAssertEqual(read("data/b.txt"), "二"); XCTAssertEqual(MoveJournal.all(), [])
        // 已经换上，硬盘上的还没删
        XCTAssertNil(MoveTools().copy(content, j.staging(""), MoveControl(), { _ in }))
        var st = stat(); lstat(j.staging(""), &st); j.copyInode = st.st_ino; try j.save()
        XCTAssertEqual(rename(j.path, j.aside), 0); XCTAssertEqual(rename(j.staging(""), j.path), 0)
        XCTAssertEqual(Mover.recover(), [])
        assertRestored(); XCTAssertEqual(leftovers(), [])
    }

    // MARK: 认领

    func testClaimExistingLinks() throws {
        let volume = disk.volume, m = disk.mount
        try write(m + "/Archive/Projects/old/f", "旧项目"); try write(m + "/Media/x.bin"); try write("local/f")
        func link(_ name: String, _ target: String) throws { try fm.createSymbolicLink(atPath: home + "/" + name, withDestinationPath: target) }
        try link("old", m + "/Archive/Projects/old"); try link("x.bin", m + "/Media/x.bin"); try link("slash", m + "/Archive/Projects/")
        try link("inner", home + "/local"); try link("dead", m + "/Mac/none"); try link("whole", m); try link("up", m + "/../home/local")
        XCTAssertEqual(Set(MovedItems.unclaimed(on: [volume], includingDocuments: false).map { ($0 as NSString).lastPathComponent }), ["old", "x.bin", "slash"])
        let result = try MovedItems.claim(["~/old", home + "/x.bin", "~/slash", "~/local", "~/inner", "~/dead", "~/whole", "~/up", "~/none", "/etc", "~/old/f"], volumes: [volume])
        XCTAssertEqual(result.added.map(\.home), ["old", "x.bin", "slash"])
        XCTAssertEqual(result.added.map(\.inside), ["Archive/Projects/old", "Media/x.bin", "Archive/Projects"])
        XCTAssertEqual(result.refused.map(\.reason), ["不是链接", "没有指向外置硬盘", "硬盘上没有对应的内容", "没有指向外置硬盘", "没有指向外置硬盘", "不是链接", "不在个人文件夹内", "上层文件夹是链接"])
        XCTAssertEqual(Set(MovedItems.load().map(\.home)), ["old", "x.bin", "slash"])
        for item in result.added { XCTAssertEqual(item.volume, volume.uuid); XCTAssertEqual(MovedItems.state(of: item), .linked, item.home) }
        XCTAssertEqual(try MovedItems.claim(["~/old"], volumes: [volume]).added.count, 1)
        XCTAssertEqual(MovedItems.load().count, 3, "再认领一次不会重复")
        XCTAssertEqual(MovedItems.unclaimed(on: [volume], includingDocuments: false), [])
        XCTAssertEqual(Set(MovedItems.findLinks(to: [volume], includingDocuments: false).map { ($0 as NSString).lastPathComponent }), ["old", "x.bin", "slash", "dead", "up"])

        // 认领的也能搬回
        XCTAssertNil(reason(Mover.moveBack(result.added[0], control: MoveControl(), tools: tools)))
        XCTAssertEqual(read("old/f"), "旧项目"); XCTAssertEqual(FileKind.of(home + "/old"), .directory)

        // 硬盘拔掉后，原来的位置可能留着同名的普通文件夹
        disk.detach()
        try write(m + "/Media/x.bin", "假的")
        XCTAssertEqual(try MovedItems.claim(["~/x.bin"], volumes: [volume]).refused.map(\.reason), ["没有指向外置硬盘"])
        _ = TreeRemover.remove(m + "/Media")
    }

    // MARK: 链接数据库

    func testLinkStoreImportsOldRecords() throws {
        let one = MovedItem(home: "a'b", volume: "V", volumeName: "盘", inside: "Mac/a'b", bytes: 5, date: Date(timeIntervalSinceReferenceDate: 1.25))
        try write("Library/Application Support/Sweep/moved.json", String(decoding: try JSONEncoder().encode([one]), as: UTF8.self))
        XCTAssertEqual(MovedItems.load(), [one])
        XCTAssertFalse(fm.fileExists(atPath: LinkStore.oldFile))
        try MovedItems.add(MovedItem(home: "c", volume: "V", volumeName: "盘", inside: "Mac/c", bytes: 1, date: .now))
        try MovedItems.remove(home: "a'b")
        XCTAssertEqual(MovedItems.load().map(\.home), ["c"])
        XCTAssertEqual(LinkStore.events().map { $0.action + $0.home }, ["去掉a'b", "搬走c", "导入a'b"])
    }

    func testLinkStoreNeverPretendsToBeEmpty() throws {
        XCTAssertFalse(MovedItems.isUnreadable, "没有记录不算读不出来")
        try write("Library/Application Support/Sweep/moved.json", "坏")
        XCTAssertTrue(MovedItems.isUnreadable)
        XCTAssertThrowsError(try MovedItems.add(MovedItem(home: "c", volume: "V", volumeName: "", inside: "x", bytes: 1, date: .now)))
        XCTAssertEqual(read("Library/Application Support/Sweep/moved.json"), "坏", "旧记录不能丢")
    }

    func testLinkStoreConcurrentWrites() throws {
        DispatchQueue.concurrentPerform(iterations: 20) { i in
            try? MovedItems.add(MovedItem(home: "n\(i)", volume: "V", volumeName: "", inside: "x", bytes: 1, date: .now))
        }
        XCTAssertEqual(MovedItems.load().count, 20)
    }

    /// 下载来的文件带隔离标记，系统复制时会改写它的内容
    func testDownloadedFilesCanMove() throws {
        try sample()
        let mark = Array("0083;6756c2a1;Safari;F643CD5F-6071-46AB-83AB-390BA944DEC5".utf8)
        XCTAssertEqual(setxattr(home + "/data/b.txt", "com.apple.quarantine", mark, mark.count, 0, 0), 0)
        XCTAssertNil(reason(out("data")))
        XCTAssertGreaterThan(getxattr(disk.mount + "/Mac/data/b.txt", "com.apple.quarantine", nil, 0, 0, 0), 0, "标记还在")
    }

    // MARK: 链接被换成了新文件夹

    private func replaced() throws -> MovedItem {
        try sample()
        let item = try out("data").get()
        try fm.removeItem(atPath: home + "/data"); try write("data/b.txt", "新的")
        XCTAssertEqual(MovedItems.state(of: item), .replaced)
        return item
    }

    func testReplacedLinkIsMovedAgain() throws {
        _ = try replaced()
        let item = try out("data").get()
        XCTAssertEqual(MovedItems.state(of: item), .linked); XCTAssertEqual(read("data/b.txt"), "新的"); XCTAssertNil(read("data/a/一.txt"))
        let kept = fm.enumerator(atPath: disk.mount + "/" + Mover.olderFolder)?.allObjects as? [String] ?? []
        XCTAssertTrue(kept.contains { $0.hasSuffix("/data/a/一.txt") }, "旧版本留着")
        XCTAssertEqual(leftovers().filter { $0.contains("sweep-") || $0.hasPrefix("记录") }, []); XCTAssertEqual(MovedItems.load().count, 1)
    }

    func testReplacedLinkFailurePutsEverythingBack() throws {
        let item = try replaced()
        tools.link = { _, _ in false }
        XCTAssertEqual(reason(out("data")), "不能建立链接")
        XCTAssertEqual(read("data/b.txt"), "新的"); XCTAssertEqual(read(disk.mount + "/Mac/data/b.txt"), "二", "硬盘上的旧版本还在原处")
        XCTAssertEqual(MovedItems.load(), [item]); XCTAssertEqual(leftovers().filter { $0.contains("sweep-") || $0.hasPrefix("记录") }, [])
        // 换到一半断掉：旧版本已经改名，新的还没放进去
        var journal: MoveJournal?
        tools.link = { _, _ in journal = MoveJournal.all().first; return false }
        _ = out("data")
        let j = try XCTUnwrap(journal)
        try j.save()
        XCTAssertEqual(rename(disk.mount + "/Mac/data", j.older(disk.mount)), 0)
        XCTAssertEqual(Mover.recover(), [])
        XCTAssertEqual(read("data/b.txt"), "新的"); XCTAssertEqual(read(disk.mount + "/Mac/data/b.txt"), "二"); XCTAssertEqual(MoveJournal.all(), [])
    }

    /// 用脚本搬回去的，记录要跟着去掉；硬盘没接、内容还在硬盘上时都不能动记录
    func testForgetReturned() throws {
        let volume = disk.volume, m = disk.mount
        for n in ["back", "still"] {
            try write(m + "/Mac/\(n)/f", n)
            try fm.createSymbolicLink(atPath: home + "/" + n, withDestinationPath: m + "/Mac/" + n)
        }
        _ = try MovedItems.claim(["~/back", "~/still"], volumes: [volume])
        MovedItems.forgetReturned()
        XCTAssertEqual(MovedItems.load().count, 2)
        for n in ["back", "still"] { try fm.removeItem(atPath: home + "/" + n); try write("\(n)/f", n) }
        try fm.removeItem(atPath: m + "/Mac/back")
        disk.detach()
        MovedItems.forgetReturned()
        XCTAssertEqual(MovedItems.load().count, 2, "硬盘没接时不下结论")
        try disk.attach()
        MovedItems.forgetReturned()
        XCTAssertEqual(MovedItems.load().map(\.home), ["still"], "硬盘上还有一份的留着记录")
    }

    /// 应用和命令行同时开着时，后来的要等前面的做完
    func testMoverWaitsForOtherProcess() throws {
        try write("Library/Application Support/Sweep/x")
        let fd = open(Mover.lockFile, O_CREAT | O_RDWR, 0o600)
        XCTAssertEqual(flock(fd, LOCK_EX), 0)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { Mover.recover(); done.signal() }
        XCTAssertEqual(done.wait(timeout: .now() + 0.3), .timedOut)
        close(fd)
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
    }

    // MARK: 比对

    /// 刚写完的文件在内存里有缓存，比对前要丢掉，读到的才是盘上的
    func testCompareDropsCache() throws {
        let path = try write(disk.mount + "/cache.bin", String(repeating: "x", count: 4_000_000))
        XCTAssertTrue(Durable.flushVolume(at: disk.mount))
        let fd = open(path, O_RDONLY); defer { close(fd) }
        func cached() -> Int {
            let map = mmap(nil, 4_000_000, PROT_READ, MAP_SHARED, fd, 0)!
            defer { munmap(map, 4_000_000) }
            var pages = [CChar](repeating: 0, count: 4_000_000 / Int(getpagesize()) + 1)
            mincore(map, 4_000_000, &pages)
            return pages.count { $0 & CChar(MINCORE_INCORE) != 0 }
        }
        XCTAssertGreaterThan(cached(), 100, "刚写完时在缓存里")
        XCTAssertTrue(ContentCheck.forget(fd))
        XCTAssertEqual(cached(), 0)
    }

    func testRemoverStaysInside() throws {
        try write("keep/f"); try write("tree/a/f")
        chmod(home + "/tree/a", 0o000); chmod(home, 0o750)
        try fm.createSymbolicLink(atPath: home + "/tree/out", withDestinationPath: home + "/keep")
        XCTAssertTrue(TreeRemover.remove(home + "/tree"))
        XCTAssertEqual(read("keep/f"), "x", "不跟着链接走")
        var st = stat(); stat(home, &st)
        XCTAssertEqual(st.st_mode & 0o777, 0o750, "外面的文件夹权限不动")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

private final class Box<T>: @unchecked Sendable { var value: T? }

private final class Phases: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var seen: [MoveProgress.Phase] = []
    func add(_ p: MoveProgress) { lock.withLock { if seen.last != p.phase { seen.append(p.phase) } } }
}
