import XCTest
@testable import SweepCore

/// 动态发现的目标：认得准、正在用的不给删
final class ProjectsTests: XCTestCase {
    private var home = ""
    private let fm = FileManager.default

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

    private func write(_ rel: String, _ text: String = "x") throws {
        let path = home + "/" + rel
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
    }

    private func rust(_ project: String, _ profiles: String...) throws {
        try write(project + "/target/.rustc_info.json")
        for p in profiles { try write("\(project)/target/\(p)/deps/a") }
    }

    private func titles(_ group: String) -> [String] { Projects.targets().filter { $0.group == group }.map(\.title) }

    func testRustProfilesWorktreesAndCrossBuilds() throws {
        try rust("Developer/a", "debug", "release")
        try rust("Developer/b/src-tauri", "debug")
        try rust("Developer/c", "aarch64-apple-darwin/release")
        try rust("Developer/tools/d/.claude/worktrees/agent-0123456789", "debug")
        try rust("Developer/a/node_modules/x", "debug")
        try rust("Developer/.hidden", "debug")
        XCTAssertEqual(titles("Rust 编译产物").sorted(), ["a", "a · release", "b/src-tauri", "c · release", "d · agent-012345"])
        // 编号沿用以前的写法，清理记录才接得上
        XCTAssertTrue(Projects.targets().contains { $0.id == "rust-debug:\(home)/Developer/a/target/debug" })
    }

    /// 只是名字一样的文件夹，不能当成产物
    func testLookalikesAreIgnored() throws {
        try write("Developer/photos/target/debug/a.jpg")
        try write("Developer/x/.build/a"); try write("Developer/y/node_modules/a"); try write("Developer/z/venv/a")
        XCTAssertEqual(Projects.targets().map(\.template), [])
    }

    func testSwiftNodeAndPython() async throws {
        try write("Developer/app/Package.swift"); try write("Developer/app/.build/debug/a")
        try write("Developer/web/package.json"); try write("Developer/web/node_modules/p/package.json")
        try write("Developer/web/node_modules/p/node_modules/q")
        try write("Developer/ml/.venv/pyvenv.cfg")
        let items = await Scanner.scan()
        let app = try XCTUnwrap(items.first { $0.target.kind == .swift })
        XCTAssertEqual(app.target.tier, .reclaimable)
        XCTAssertEqual(items.filter { $0.target.kind == .node }.map(\.target.title), ["web"], "里面套着的不重复列")
        XCTAssertEqual(items.first { $0.target.kind == .python }?.target.tier, .refetch, "要重装的不能预先勾选")

        XCTAssertEqual(Cleaner.clean(items: [app]).deleted.count, 1)
        XCTAssertFalse(fm.fileExists(atPath: home + "/Developer/app/.build"))
        XCTAssertTrue(fm.fileExists(atPath: home + "/Developer/app/Package.swift"))
    }

    /// 扫描之后证据没了（比如换成了别的文件夹），删除前要拦住
    func testCleanerChecksEvidenceAgain() async throws {
        try rust("Developer/a", "debug")
        let item = try await XCTUnwrapAsync(await Scanner.scan().first { $0.target.kind == .rust })
        try fm.removeItem(atPath: home + "/Developer/a/target/.rustc_info.json")
        XCTAssertEqual(Cleaner.clean(items: [item]).failed.first?.1, "不是工具生成的文件夹")
        XCTAssertTrue(fm.fileExists(atPath: item.path))
    }

    /// cargo 编译时锁着文件：扫描时不能勾，已经勾上的也删不掉
    func testBuildingProjectIsLocked() async throws {
        try rust("Developer/a", "debug")
        try write("Developer/a/target/debug/.cargo-lock")
        let before = try await XCTUnwrapAsync(await Scanner.scan().first { $0.target.kind == .rust })
        XCTAssertTrue(before.canSelect)

        let fd = open(before.path + "/.cargo-lock", O_RDWR)
        XCTAssertEqual(flock(fd, LOCK_EX), 0)
        let during = try await XCTUnwrapAsync(await Scanner.scan().first { $0.target.kind == .rust })
        XCTAssertTrue(during.inUse)
        XCTAssertFalse(during.canSelect)
        XCTAssertEqual(Cleaner.clean(items: [before]).failed.first?.1, "正在使用")
        XCTAssertTrue(fm.fileExists(atPath: before.path))
        close(fd)
        XCTAssertTrue(before.refreshed(.now()).canSelect)
    }

    /// 真的从产物目录里启动一个程序
    func testRunningProgramKeepsItsFolder() throws {
        try rust("Developer/a", "debug")
        let exe = home + "/Developer/a/target/debug/tool"
        try fm.copyItem(atPath: "/bin/sleep", toPath: exe)
        let target = Projects.targets()[0]
        XCTAssertFalse(Usage.now().isBusy(target, path: target.template))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe); p.arguments = ["20"]
        try p.run()
        defer { p.terminate() }
        XCTAssertTrue(Usage.now().isBusy(target, path: target.template))
    }

    func testBuildInWorktreeDoesNotLockMainProject() throws {
        try rust("Developer/a", "debug"); try rust("Developer/a/.claude/worktrees/agent-1", "debug")
        let usage = Usage(running: [.init(name: "cargo", cwd: home + "/Developer/a/.claude/worktrees/agent-1/crates", files: [])])
        let busy = Projects.targets().filter { usage.isBusy($0, path: $0.template) }.map(\.title)
        XCTAssertEqual(busy, ["a · agent-1"])
        let shell = Usage(running: [.init(name: "zsh", cwd: home + "/Developer/a", files: ["/bin/zsh"])])
        XCTAssertFalse(Projects.targets().contains { shell.isBusy($0, path: $0.template) }, "只是终端停在那里不算")
    }

    func testAndroidImageUsedByDeviceIsLocked() throws {
        for v in ["android-37.0", "android-37.2"] { try write("Library/Android/sdk/system-images/\(v)/google/arm64-v8a/package.xml") }
        try write(".android/avd/Pixel.avd/config.ini", "image.sysdir.1=system-images/android-37.0/google/arm64-v8a/\n")
        let images = Projects.androidImages()
        XCTAssertEqual(images.map(\.title), ["android-37.0 · google", "android-37.2 · google"])
        XCTAssertEqual(images.map { Usage(running: []).isBusy($0, path: $0.template) }, [true, false])
    }

    /// 大文件夹只看不删，也不重复列出已经有自己一行的
    func testBigFoldersAreReadOnly() throws {
        try write(".gemini/a"); try write(".npm/a"); try write(".cache/uv/a"); try write(".cache/other/a"); try write("Projects/a")
        try write("Library/Application Support/AddressBook/a"); try write("Library/Application Support/com.apple.x/a")
        let folders = Projects.folders(besides: Targets.registry)
        XCTAssertEqual(folders.map(\.title), ["~/.gemini", "other"])
        XCTAssertTrue(folders.allSatisfy { !$0.tier.selectable })
    }

    // MARK: 模拟器

    private func runtimes(_ matches: String, booted: String = "Shutdown") -> [Simulators.Runtime] {
        func one(_ n: Int, _ build: String, _ id: String) -> String {
            """
            "\(n)": {"identifier": "0000000\(n)-0000-0000-0000-000000000000", "build": "\(build)", "deletable": true, "state": "Ready",
             "path": "/System/x\(n)", "version": "27.2", "sizeBytes": 8000000000, "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.\(id)"}
            """
        }
        return Simulators.parse(
            runtimes: Data("{\(one(1, "A1", "iOS-27-2")), \(one(2, "A2", "iOS-27-2-iPhone19-4"))}".utf8), matches: Data(matches.utf8),
            devices: Data(#"{"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4": [{"state": "\#(booted)"}]}}"#.utf8))
    }

    func testSimulatorChosenByXcodeIsNotOffered() {
        let list = runtimes(#"{"iphoneos27.2": {"chosenRuntimeBuild": "A1"}}"#)
        XCTAssertEqual(list.map(\.title), ["iOS 27.2 · iPhone19,4 专用"])
        XCTAssertEqual(list.map(\.devices), [1])
        XCTAssertEqual(Simulators.target(list[0]).tier, .refetch)
        XCTAssertFalse(list[0].booted)
        XCTAssertTrue(runtimes(#"{"iphoneos27.2": {"chosenRuntimeBuild": "A1"}}"#, booted: "Booted")[0].booted)
        XCTAssertEqual(runtimes("{}"), [], "不知道 Xcode 用哪份时一份也不给删")
    }
}

private func XCTUnwrapAsync<T>(_ value: @autoclosure () async -> T?) async throws -> T {
    let v = await value()
    return try XCTUnwrap(v)
}
