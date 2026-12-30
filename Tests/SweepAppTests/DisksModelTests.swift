import XCTest
@testable import SweepApp
@testable import SweepCore

/// 硬盘页的流程。硬盘、搬动、格式化全是替身
@MainActor
final class DisksModelTests: XCTestCase {
    private var home = ""
    private let fm = FileManager.default

    override func setUp() async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("sweep-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        home = String(cString: realpath(dir.path, nil))
        Paths.homeOverride = home
        WeChat.runningOverride = false
        UserDefaults.standard.removeObject(forKey: "sweepShowsDisks")
    }

    override func tearDown() async throws {
        Paths.homeOverride = NSTemporaryDirectory() + "sweep-idle"
        WeChat.runningOverride = nil
        UserDefaults.standard.removeObject(forKey: "sweepShowsDisks")
        try? fm.removeItem(atPath: home)
    }

    private func wait(_ what: String, _ seconds: Double = 20, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), "等不到：\(what)")
    }

    private nonisolated static let disk = ExternalDisk(id: "disk7", name: "SSD", bytes: 1000, volumes: [
        DiskVolume(id: "disk8s1", uuid: "U", name: "Work", fileSystem: "apfs", mountPoint: "/Volumes/Work", total: 1_000_000, used: 5, free: 900_000)
    ])

    private nonisolated static func candidate(_ name: String, _ verdict: MoveAdvice.Verdict, isPrivate: Bool = false, uncertain: Bool = false) -> MoveCandidate {
        MoveCandidate(path: "/x/" + name, title: name, kind: .folder, bytes: 100, modified: nil, advice: MoveAdvice(verdict, "理由"),
                      isPrivate: isPrivate, isUncertain: uncertain)
    }

    private func services(_ log: Log) -> DiskServices {
        var s = DiskServices()
        s.disks = { log.disks }
        s.recover = { [] }
        s.unclaimed = { _ in log.links }
        s.claim = { paths, volumes in log.claimed = paths.map { $0 + " " + volumes[0].name } }
        s.candidates = { _ in
            log.scans += 1
            return [Self.candidate("a", .move), Self.candidate("b", .move), Self.candidate("c", .move), Self.candidate("docs", .move, uncertain: true),
             Self.candidate("papers", .stay, isPrivate: true), Self.candidate("kept", .kept), Self.candidate("cache", .clean), Self.candidate("no", .locked)]
        }
        s.remeasured = s.candidates
        s.stored = { log.stored }
        s.current = { $0 }
        s.moveOut = { path, volume, control, report in
            log.add("搬 \(path) → \(volume.name)")
            report(MoveProgress(.copying, done: 50, total: 100))
            if path == "/x/b" { return .failure(MoveError("某应用正在运行，退出后再试")) }
            return .success(MovedItem(home: (path as NSString).lastPathComponent, volume: "U", volumeName: "Work", inside: "Mac/x", bytes: 100, date: .now))
        }
        s.eject = { log.add("推出 \($0.id)"); return nil }
        s.plan = { _, _ in FormatPlan(demo: Self.disk, confirmName: "Work", files: 3, refusal: log.refusal) }
        s.format = { plan, typed, kind, name in log.add("格式化 \(plan.disk.id) \(typed) \(kind.rawValue) \(name)"); return nil }
        return s
    }

    private func opened(_ log: Log, _ change: (inout DiskServices) -> Void = { _ in }) async -> Store {
        var s = services(log)
        change(&s)
        let store = Store(disks: DisksModel(services: s))
        store.disks.reload()
        await wait("读完硬盘") { !store.disks.isLoading }
        store.page = .disks
        return store
    }

    /// 替应用单独划的卷不单独列，免得一块盘看着像两块；没连上时才列出来
    func testAppVolumeIsNotListed() {
        func v(_ id: String, _ mount: String?) -> DiskVolume { DiskVolume(id: id, uuid: id, name: id, fileSystem: "apfs", mountPoint: mount, total: 9, used: 1, free: 5) }
        func shown(_ all: [DiskVolume]) -> [String] {
            DisksModel.volumes(of: ExternalDisk(id: "disk9", name: "SSD", bytes: 9, volumes: all), pinned: ["old"]).map(\.id)
        }
        XCTAssertEqual(shown([v("main", "/Volumes/M"), v("old", "/x/old")]), ["main"])
        XCTAssertEqual(shown([v("main", "/Volumes/M"), v("old", nil)]), ["main", "old"])
        XCTAssertEqual(shown([v("old", "/x/old")]), ["old"], "盘上只有它时要列")
        XCTAssertEqual(shown([v("a", "/Volumes/A"), v("b", "/Volumes/B")]), ["a", "b"])
    }

    func testTabAppearsOnlyWithDisks() async {
        let log = Log()
        log.disks = []
        let store = await opened(log)
        XCTAssertFalse(store.disks.isRelevant)
        log.disks = [Self.disk]
        store.disks.reload()
        await wait("出现") { store.disks.isRelevant }
        await wait("手工建的链接自动登记，不用问") { log.claimed == ["/x/old Work"] }
        log.disks = []
        store.disks.reload()
        await wait("拔掉后离开这一页") { store.page == .clean && !store.disks.isRelevant }
    }

    /// 建议搬的默认勾上，要先确认；某项不成就跳过，后面的照搬
    func testMovesAllAndSkipsFailures() async {
        let log = Log(), store = await opened(log), m = store.disks
        m.choose()
        XCTAssertNil(m.candidates, "没找完时显示加载动画")
        await wait("找完") { m.candidates != nil }
        XCTAssertEqual(m.selection, ["/x/a", "/x/b", "/x/c"], "看不准的、留在 Mac 的都不勾")
        for name in ["kept", "cache", "no"] { m.toggle(Self.candidate(name, .locked)) }
        for c in m.allCandidates where !c.canSelect { m.toggle(c) }
        XCTAssertEqual(m.chosen.count, 3, "锁住的勾不上")
        m.confirmMove()
        XCTAssertEqual(log.lines, [], "没确认就不动")
        m.askMove()
        XCTAssertEqual(m.chosenPrivate, [])
        m.cancelAsk()
        m.toggle(m.allCandidates.first { $0.isPrivate }!)
        m.askMove()
        XCTAssertEqual(m.chosenPrivate.map(\.title), ["papers"], "确认时单独列出来")
        m.confirmMove()
        XCTAssertTrue(m.isBusy)
        await wait("搬完") { m.outcome != nil }
        XCTAssertEqual(log.lines, ["a", "b", "c", "papers"].map { "搬 /x/\($0) → Work" })
        XCTAssertEqual(m.outcome, .init(title: "已搬走 不到 1 MB", detail: "3 项，跳过 1 项", good: false))
        XCTAssertEqual(m.skipped.map(\.name), ["b"]); XCTAssertEqual(m.skipped.map(\.reason), ["某应用正在运行，退出后再试"])
    }

    /// 关掉面板再打开，进度还在；推出时先停下正在搬的
    func testEjectStopsMovingFirst() async {
        let log = Log()
        let store = await opened(log) { s in
            s.moveOut = { path, _, control, report in
                report(MoveProgress(.copying, done: 7, total: 10))
                while !control.isCancelled { usleep(2000) }
                usleep(50_000)
                log.add("停下 \(path)")
                return .failure(MoveError.cancelled)
            }
        }
        let m = store.disks
        m.choose()
        await wait("找完") { m.candidates != nil }
        m.askMove(); m.confirmMove()
        await wait("有进度") { if case .moving(_, 1, 3, _, let p) = m.work { return p.done == 7 } else { return false } }
        store.panelWillShow()
        guard case .moving = m.work else { return XCTFail("重新打开面板后进度没了") }
        m.openFormat(Self.disk)
        XCTAssertNil(m.screen, "搬的时候不能格式化")
        m.eject(Self.disk)
        await wait("推出") { m.outcome != nil && !m.isBusy && log.lines.contains("推出 disk7") }
        XCTAssertEqual(log.lines, ["停下 /x/a", "推出 disk7"], "停稳了才推出，后面的不再搬")
        XCTAssertEqual(m.outcome?.title, "已推出")
    }

    /// 要输入一字不差的卷名，按钮才能按
    func testFormatNeedsTypedName() async {
        let log = Log(), store = await opened(log), m = store.disks
        m.openFormat(Self.disk)
        XCTAssertNil(m.plan); XCTAssertFalse(m.canFormat)
        await wait("读完") { m.plan != nil }
        for typed in ["", "work", "Work "] { m.typedName = typed; XCTAssertFalse(m.canFormat); m.format() }
        m.typedName = "Work"; m.formatName = "a/b"
        XCTAssertFalse(m.canFormat, "新名称不合适")
        XCTAssertEqual(log.lines, [])
        m.formatName = "New"; m.formatKind = .exfat
        XCTAssertTrue(m.canFormat)
        store.panelWillShow()
        XCTAssertFalse(m.canFormat, "重新打开面板要重新输入")
        m.typedName = "Work"
        m.format()
        await wait("格式化完") { m.outcome != nil }
        XCTAssertEqual(log.lines, ["格式化 disk7 Work exfat New"])

        log.refusal = "不行"
        m.openFormat(Self.disk)
        await wait("读完") { m.plan != nil }
        m.typedName = "Work"
        XCTAssertFalse(m.canFormat); m.format()
        XCTAssertEqual(log.lines.count, 1)
    }

    /// 点开先显示存着的，后台再更新；刚看过的再点开不重新扫
    func testChooseShowsStoredFirst() async {
        let log = Log()
        log.stored = [Self.candidate("old", .move)]
        let store = await opened(log) { s in
            let scan = s.candidates
            s.candidates = { items in usleep(300_000); return scan(items) }
        }
        let m = store.disks
        m.choose()
        await wait("存着的先出来") { m.candidates?.map(\.title) == ["old"] }
        XCTAssertTrue(m.refining, "还在后台更新")
        await wait("更新完") { m.candidates?.count == 8 && !m.refining }
        XCTAssertEqual(log.scans, 1)
        m.toggle(m.allCandidates.first { $0.title == "a" }!)
        m.back()
        m.choose()
        XCTAssertEqual(m.candidates?.count, 8, "立刻就有")
        XCTAssertEqual(m.selection, ["/x/a", "/x/b", "/x/c"], "勾选回到默认")
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(log.scans, 1, "没有重新扫")
    }

    /// 先退出应用再搬，搬完重新打开；没确认就不退
    func testForceQuitThenMoveThenReopen() async {
        let log = Log(), store = await opened(log) { s in
            s.candidates = { _ in [Self.candidate("a", .move), Self.candidate("busy", .busy)] }
            s.holders = { _ in [.init(pid: 9, name: "Fake", bundle: "/Applications/Fake.app"), .init(pid: 8, name: "Fake", bundle: "/Applications/Fake.app")] }
            s.quit = { log.add("退出 \($0.joined())"); return [] }
            s.reopen = { log.add("打开 \(Set($0).joined())") }
        }
        let m = store.disks
        m.choose()
        await wait("找完") { m.candidates != nil }
        XCTAssertEqual(m.selection, ["/x/a"], "要退出应用的不预先勾")
        m.askQuitAndMove()
        XCTAssertTrue(m.confirming)
        await wait("查到是谁") { m.quitting != nil }
        XCTAssertEqual(m.quitNames, ["Fake"]); XCTAssertEqual(log.lines, [], "没确认就不退出")
        m.confirmMove()
        await wait("重新打开") { log.lines.last?.hasPrefix("打开") == true }
        XCTAssertEqual(log.lines, ["退出 /x/busy", "搬 /x/a → Work", "搬 /x/busy → Work", "打开 /Applications/Fake.app"])
    }

    /// 自动搬只动建议搬的；拿不准的、私人的不碰；没搬成的不打扰；一天最多两次
    func testAutoMove() async {
        UserDefaults.standard.removeObject(forKey: DisksModel.autoDateKey)
        let log = Log(), store = await opened(log), m = store.disks
        defer { for k in [DisksModel.autoKey, DisksModel.autoDateKey] { UserDefaults.standard.removeObject(forKey: k) } }
        m.syncIfDue()
        XCTAssertFalse(m.isBusy, "默认是关的")
        m.setAutoMove(true)
        await wait("自动搬完") { m.outcome != nil && !m.isBusy }
        XCTAssertEqual(log.lines, ["a", "b", "c"].map { "搬 /x/\($0) → Work" })
        XCTAssertEqual(m.outcome?.title, "已自动搬走 不到 1 MB"); XCTAssertEqual(m.skipped, []); XCTAssertEqual(m.outcome?.good, true)
        m.syncIfDue()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(log.lines.count, 3, "刚搬过，不再来一遍")
    }

    func testKeepPage() async throws {
        for p in ["Papers/a", "Documents/证件/a"] {
            try fm.createDirectory(atPath: home + "/" + p, withIntermediateDirectories: true)
        }
        let store = await opened(Log()), m = store.disks
        m.openKeep()
        XCTAssertEqual(m.screen, .keep)
        await wait("列出来") { m.keepChoices?.map(\.rel) == ["Documents", "Documents/证件", "Papers"] }
        m.toggleKept("Documents/证件")
        await wait("勾上") { m.keptState("Documents/证件") == .on }
        XCTAssertEqual(m.keptState("Documents"), .part); XCTAssertEqual(m.keptState("Papers"), .off)
        m.toggleKept("Documents")
        await wait("勾上层") { m.keptState("Documents") == .on }
        m.toggleKept("Documents/证件")
        await wait("取消") { m.kept == ["Documents"] }
        XCTAssertEqual(m.keptState("Documents/证件"), .inside)
    }

    func testSections() {
        func one(_ name: String, _ kind: MoveCandidate.Kind, _ v: MoveAdvice.Verdict, _ why: String = "x") -> MoveCandidate {
            MoveCandidate(path: "/x/" + name, title: name, kind: kind, bytes: 1, modified: nil, advice: MoveAdvice(v, why))
        }
        let all = [one("a", .app, .move), one("b", .app, .busy), one("c", .project, .stay), one("uv", .cache, .kept, "和项目共用空间，搬走反而更占"), one("t", .build, .stay),
                   one("Papers", .folder, .kept, "设置为留在 Mac"), one("nvm", .app, .kept, "命令行随时要用"), one("s", .folder, .locked)]
        XCTAssertEqual(MovePage.sections(all).map { "\($0.title)：\($0.items.map(\.title).joined(separator: ","))" },
                       ["建议搬：a", "退出应用后再搬：b", "可以搬，你来决定：c", "缓存和编译产物：uv,t", "留在 Mac：Papers"])
        XCTAssertEqual(MovePage.locked(all).map(\.title), ["nvm", "s"])
    }

    /// 演示用的确认信息没有真实编号，拿去真的格式化也会中止
    func testDemoPlanCannotFormat() {
        let plan = FormatPlan(demo: Self.disk, confirmName: "Work", files: nil)
        let fake = CommandRunner { _, _ in CommandOutput(status: 1) }
        XCTAssertNotNil(DiskFormatter.format(plan, typed: "Work", as: .apfs, name: "X", run: fake))
    }
}

private final class Log: @unchecked Sendable {
        nonisolated(unsafe) var claimed: [String] = []
        nonisolated(unsafe) var scans = 0
        nonisolated(unsafe) var stored: [MoveCandidate] = []
    private let lock = NSLock()
    private var _lines: [String] = [], _disks: [ExternalDisk]? = nil, _refusal: String?
    init() { _disks = [ExternalDisk(id: "disk7", name: "SSD", bytes: 1000, volumes: [
        DiskVolume(id: "disk8s1", uuid: "U", name: "Work", fileSystem: "apfs", mountPoint: "/Volumes/Work", total: 1_000_000, used: 5, free: 900_000)])] }
    var lines: [String] { lock.withLock { _lines } }
    var disks: [ExternalDisk]? { get { lock.withLock { _disks } } set { lock.withLock { _disks = newValue } } }
    let links = ["/x/old"]
    var refusal: String? { get { lock.withLock { _refusal } } set { lock.withLock { _refusal = newValue } } }
    func add(_ s: String) { lock.withLock { _lines.append(s) } }
}
