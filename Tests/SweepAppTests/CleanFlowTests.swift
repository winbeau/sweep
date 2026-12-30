import SwiftUI
import XCTest
@testable import SweepApp
@testable import SweepCore

/// 点清理之后界面和索引有没有跟上。全程在临时家目录里，微信的运行状态和废纸篓都是替身。
@MainActor
final class CleanFlowTests: XCTestCase {
    private var home = ""
    private let fm = FileManager.default
    private let account = "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_t"

    override func setUp() async throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("sweep-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        home = String(cString: realpath(dir.path, nil))
        Paths.homeOverride = home
        WeChat.runningOverride = false
        FileCleanup.trash = { try FileManager.default.removeItem(at: $0) }
    }

    override func tearDown() async throws {
        Paths.homeOverride = NSTemporaryDirectory() + "sweep-idle"
        WeChat.runningOverride = nil
        try? fm.removeItem(atPath: home)
    }

    @discardableResult
    private func put(_ rel: String, _ content: String, days: Double = 40) throws -> String {
        let path = home + "/" + rel
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: URL(fileURLWithPath: path))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -days * 86400)], ofItemAtPath: path)
        return path
    }

    private func wait(_ what: String, _ seconds: Double = 20, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), "等不到：\(what)")
    }

    private func settled(_ store: Store) async { await wait("扫描结束") { !store.scanning && store.lastScan != nil && store.wechat != nil } }

    /// 看过的列表再点进去要马上有内容，勾选从头来
    func testReopenedListShowsImmediately() async throws {
        for i in 0..<20 { try put(account + "/msg/file/2026-01/资料\(i).pdf", "内容\(i)") }
        let store = Store()
        await settled(store)
        store.browse(.wechat(.file, .any), title: "文件")
        let list = try XCTUnwrap(store.browser)
        list.load(store)
        await wait("列表读完") { list.report != nil && !list.loading }
        list.toggle(list.rows[0])
        store.browser = nil
        store.browse(.wechat(.file, .any), title: "文件")
        XCTAssertEqual(store.browser?.rows.count, 20)
        XCTAssertEqual(store.browser?.selection, [])
    }

    func testSortingByNameKeepsRowsVisible() async throws {
        for i in 0..<30 { try put("Documents/资料\(i).pdf", "内容\(i)" + String(repeating: "x", count: i * 5000)) }
        let store = Store()
        await settled(store)
        let list = store.documents
        list.load(store)
        await wait("列表读完") { list.report != nil && !list.loading }
        list.order = .name
        XCTAssertEqual(list.rows.count, 30, "排好之前先显示原来的")
        await wait("排好") { !list.sorting }
        XCTAssertEqual(list.rows.prefix(3).map(\.name), ["资料0.pdf", "资料1.pdf", "资料2.pdf"])
    }

    /// 没做完的后台任务不能写到换过的目录里
    func testLateTasksDoNotWriteIntoAnotherHome() async throws {
        let old = Store()
        let other = fm.temporaryDirectory.path + "/sweep-" + UUID().uuidString
        Paths.homeOverride = other
        defer { try? fm.removeItem(atPath: other) }
        await wait("旧的扫描结束") { !old.scanning }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertNil(old.lastScan)
        XCTAssertFalse(fm.fileExists(atPath: Paths.lastScanFile))
    }

    /// 面板出现之前不能有等磁盘的工作
    func testShowingPanelDoesNotWait() async throws {
        let store = Store()
        XCTAssertTrue(store.awaitingFirstScan, "没扫完时显示加载动画")
        let start = Date()
        store.panelWillShow()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.05)
        await settled(store)
        XCTAssertFalse(store.awaitingFirstScan)
    }

    /// 大文件夹很久才重量一次。换成链接或删掉之后，打开面板就要从列表去掉
    func testMovedFoldersLeaveTheListWhenPanelOpens() async throws {
        for name in ["big-a", "big-b", "big-c", "big-d"] { try put(".local/share/\(name)/x", name) }
        func folder(_ name: String, _ gb: Int64) -> ScanItem {
            let path = home + "/.local/share/" + name
            return ScanItem(target: CleanupTarget(id: "folder:" + path, title: name, tier: .resident, category: "常驻", template: path, note: "", group: "大文件夹"),
                            path: path, bytes: gb * 1_000_000_000)
        }
        let all = [folder("big-a", 4), folder("big-b", 3), folder("big-c", 2), folder("big-d", 1)]
        Scanner.saveLast(LastScan(date: .now, items: all, wechat: nil))
        let store = Store()
        XCTAssertEqual(store.groups.first?.bytes, 10_000_000_000, "先显示上次的结果")
        // 真的只有几个字节，等后台重量完、去掉之后再放回来，免得它半路改列表
        await settled(store)
        await wait("大文件夹量完") { !store.items.contains(where: \.isFolder) }
        store.apply(items: all, wechat: nil, date: .now, free: 1, total: 2)

        try fm.removeItem(atPath: all[0].path)
        try fm.createSymbolicLink(atPath: all[0].path, withDestinationPath: "/Volumes/None/Mac/big-a")
        try fm.removeItem(atPath: all[1].path)
        let start = Date()
        store.panelDidShow()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.05, "不能拖慢打开")
        await wait("去掉不在的") { store.items.count == 2 }
        XCTAssertEqual(store.groups.map(\.bytes), [3_000_000_000], "合计同步减少")
        XCTAssertEqual(store.groups.first?.items.map(\.target.title), ["big-c", "big-d"])

        // 在应用里搬完，马上就去掉，不等扫描
        try fm.removeItem(atPath: all[2].path)
        store.contentMoved([all[2].path])
        XCTAssertEqual(store.items.map(\.target.title), ["big-d"])
    }

    /// 外置分区的配置：没有文件就不动；不合规的一律忽略
    func testExternalMountsReadOnlyValidEntries() throws {
        XCTAssertEqual(ExternalMounts.entries(), [])
        let good = "11111111-2222-4333-8444-555555555555"
        try put("Library/Application Support/Sweep/mounts.json", """
        [{"volume": "\(good)", "path": "~/a/b"}, {"volume": "disk1", "path": "~/a"},
         {"volume": "\(good)", "path": "/etc"}, {"volume": "\(good)", "path": "~/../x"},
         {"volume": "\(good)", "image": "../x", "path": "~/c"}, {"volume": "\(good)", "image": "a/x.dmg", "path": "~/c"}]
        """)
        XCTAssertEqual(ExternalMounts.entries(), [.init(volume: good, path: "~/a/b"), .init(volume: good, image: "a/x.dmg", path: "~/c")])
        XCTAssertEqual(ExternalMounts.wholeVolumes(), [good])
        XCTAssertEqual(ExternalMounts.step(current: nil, wanted: "/w"), .nothing, "硬盘不在")
        XCTAssertEqual(ExternalMounts.step(current: "/w", wanted: "/w"), .nothing)
        XCTAssertEqual(ExternalMounts.step(current: "", wanted: "/w"), .mount)
        XCTAssertEqual(ExternalMounts.step(current: "/Volumes/X", wanted: "/w"), .move)
    }

    /// 放在硬盘上的映像：接得上、重复调用没有副作用、推出前放得开。用临时目录所在的卷当硬盘
    func testImageIsAttachedAndReleased() throws {
        func run(_ tool: String, _ args: [String]) throws -> Data {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: tool); p.arguments = args; p.standardOutput = out; p.standardError = FileHandle.nullDevice
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return data
        }
        var fs = statfs()
        let real = String(cString: realpath(Paths.home, nil))
        XCTAssertEqual(statfs(real, &fs), 0)
        let root = withUnsafeBytes(of: fs.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let info = try PropertyListSerialization.propertyList(from: run("/usr/sbin/diskutil", ["info", "-plist", root]), format: nil) as? [String: Any]
        let volume = try XCTUnwrap(info?["VolumeUUID"] as? String)
        let image = real + "/old.sparsebundle", there = Paths.home + "/app/old"
        try fm.createDirectory(atPath: Paths.home + "/app", withIntermediateDirectories: true)
        _ = try run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "20m", "-type", "SPARSEBUNDLE", "-fs", "APFS", "-volname", "SweepTest", image])
        // 数据卷上的路径从卷的根开始算
        let inside = String((root == "/System/Volumes/Data" ? image : String(image.dropFirst(root == "/" ? 0 : root.count))).dropFirst())
        try put("Library/Application Support/Sweep/mounts.json", #"[{"volume": "\#(volume)", "image": "\#(inside)", "path": "~/app/old"}]"#)
        let entry = try XCTUnwrap(ExternalMounts.entries().first)
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", there]) }

        ExternalMounts.attach(entry)
        XCTAssertTrue(ExternalMounts.isMounted(there), "接上了")
        try Data("旧文件".utf8).write(to: URL(fileURLWithPath: there + "/a"))
        ExternalMounts.attach(entry)
        XCTAssertEqual(ExternalMounts.release(["别的盘"]), nil); XCTAssertTrue(ExternalMounts.isMounted(there), "只放开要推出的那块盘上的")
        let busy = FileHandle(forReadingAtPath: there + "/a")
        XCTAssertNotNil(ExternalMounts.release([volume]), "有程序在读就不放开"); XCTAssertTrue(ExternalMounts.isMounted(there))
        try busy?.close()
        XCTAssertNil(ExternalMounts.release([volume])); XCTAssertFalse(ExternalMounts.isMounted(there))
        ExternalMounts.attach(entry)
        XCTAssertEqual(try String(contentsOfFile: there + "/a", encoding: .utf8), "旧文件", "再接上内容还在")

        let problem = ExternalMounts.whileLeaving([volume]) {
            ExternalMounts.attachAll()   // 放开时系统发来的通知
            usleep(400_000)
            return ExternalMounts.isMounted(there) ? "又接回去了" : "没推成"
        }
        XCTAssertEqual(problem, "没推成", "推出期间不接")
        for _ in 0..<50 where !ExternalMounts.isMounted(there) { usleep(100_000) }
        XCTAssertTrue(ExternalMounts.isMounted(there), "没推成就接回来")
        XCTAssertNil(ExternalMounts.release([volume]))
    }

    /// 右键菜单：设置、语言、退出都在；换语言立刻生效并记住
    func testContextMenuAndLanguage() async throws {
        UserDefaults.standard.removeObject(forKey: Language.key); Language.isEnglish = false
        defer { UserDefaults.standard.removeObject(forKey: Language.key); Language.isEnglish = false }
        let delegate = AppDelegate()
        func titles() -> [String] { delegate.contextMenu().items.map(\.title).filter { !$0.isEmpty } }
        XCTAssertEqual(titles(), ["打开 Sweep", "设置…", "语言", "退出 Sweep"])
        let languages = try XCTUnwrap(delegate.contextMenu().items.first { $0.title == "语言" }?.submenu)
        XCTAssertEqual(languages.items.map(\.title), ["中文", "English", "跟随系统"]); XCTAssertEqual(languages.items.map(\.state), [.on, .off, .off])
        let english = languages.items[1]
        _ = english.target?.perform(english.action, with: english)
        XCTAssertEqual(titles(), ["Open Sweep", "Settings…", "Language", "Quit Sweep"])
        XCTAssertEqual(Language.chosen, .english)
        for item in delegate.contextMenu().items where item.action != nil && item.submenu == nil { XCTAssertTrue(delegate.responds(to: item.action!), item.title) }
    }

    func testCleaningOneListUpdatesEverything() async throws {
        let body = String(repeating: "x", count: 2000)
        for i in 0..<3300 { try put(account + "/msg/file/2026-0\(i % 9 + 1)/资料\(i).pdf", body + "\(i)") }
        for i in 0..<700 { try put(account + "/msg/file/2026-0\(i % 9 + 1)/资料\(i)(1).pdf", body + "\(i)", days: 35) }
        let store = Store()
        await settled(store)
        let before = try XCTUnwrap(store.wechat)
        store.documents.load(store)
        store.browse(.wechat(.file, .any), title: "文件")
        let list = try XCTUnwrap(store.browser)
        list.load(store)
        await wait("列表读完") { list.report != nil && store.documents.report != nil && !list.loading && !store.documents.loading }
        XCTAssertEqual(list.suggested.count, 700)
        let snapshots = SweepIndex.recentSnapshots(100).count

        list.selectSuggested()
        XCTAssertFalse(list.offersSuggestions, "选中过就不再提示")
        let chosen = list.selectedBytes
        let start = Date()
        list.clean(store)
        let shown = Date().timeIntervalSince(start)
        // 点下去的同时，两个列表就都更新了
        XCTAssertEqual(list.report?.entries.count, 3300)
        XCTAssertEqual(store.documents.report?.entries.count, 3300, "另一份列表也要更新")
        XCTAssertEqual(list.suggested.count, 0)
        await wait("重新分组") { store.documents.duplicateCount == 0 && list.duplicateCount == 0 }

        await wait("移动完成") { !list.busy }
        let moved = Date().timeIntervalSince(start)
        XCTAssertEqual(store.wechat?.totalBytes, before.totalBytes - chosen, "数字立刻就对，不等重扫")
        await wait("索引写入") { SweepIndex.recentSnapshots(100).count > snapshots }
        let indexed = Date().timeIntervalSince(start)
        print("延迟：列表 \(Int(shown * 1000)) ms，移走 700 个 \(Int(moved * 1000)) ms，索引 \(Int(indexed * 1000)) ms")

        // 重扫之后结果不能变回去，重新读磁盘也一样
        await settled(store)
        XCTAssertEqual(store.wechat?.totalBytes, before.totalBytes - chosen)
        XCTAssertEqual(store.wechat?.sizes.bytes(.file, WeChatChoice()), before.sizes.bytes(.file, WeChatChoice()) - chosen)
        list.load(store)
        await wait("重新读完") { !list.loading }
        XCTAssertEqual(list.report?.entries.count, 3300)
        XCTAssertEqual(list.suggested.count, 0)
    }

    /// 清理前开始、清理后才结束的扫描，不能把删掉的带回来
    func testScanAlreadyRunningDoesNotBringFilesBack() async throws {
        for i in 0..<400 { try put(account + "/msg/file/2026-01/\(i).pdf", "same") }
        let store = Store()
        await settled(store)
        let list = FileBrowser(.wechat(.file, .any), title: "文件")
        store.browser = list
        list.load(store)
        await wait("列表读完") { list.report != nil && !list.loading }
        list.selectSuggested()
        store.rescan()
        XCTAssertTrue(store.scanning)
        list.clean(store)
        await wait("移动完成") { !list.busy }
        await settled(store)
        await wait("列表读完") { !list.loading }
        XCTAssertEqual(store.wechat?.sizes.bytes(.file, WeChatChoice()), 4)
        XCTAssertEqual(list.report?.entries.count, 1)
    }

    /// 另一份列表正在读取时点了清理，读完的旧结果也不能把文件带回来
    func testListStillLoadingDoesNotBringFilesBack() async throws {
        for i in 0..<400 { try put(account + "/msg/file/2026-01/\(i).pdf", "same") }
        let store = Store()
        await settled(store)
        let list = FileBrowser(.wechat(.file, .any), title: "文件")
        store.browser = list
        list.load(store)
        await wait("列表读完") { list.report != nil && !list.loading }
        list.selectSuggested()
        store.documents.load(store)
        XCTAssertTrue(store.documents.loading)
        list.clean(store)
        await wait("都结束") { !list.busy && !store.documents.loading }
        XCTAssertEqual(store.documents.report?.entries.count, 1)
        XCTAssertFalse(store.documents.offersSuggestions)
    }

    /// 文件在别处已经没了：从列表去掉，不再反复提示
    func testVanishedFilesLeaveTheList() async throws {
        try put("Papers/a.pdf", "same")
        let copy = try put("Downloads/a.pdf", "same")
        let store = Store()
        await settled(store)
        store.documents.load(store)
        await wait("列表读完") { store.documents.report != nil && !store.documents.loading }
        try fm.removeItem(atPath: copy)
        store.documents.selectSuggested()
        store.documents.clean(store)
        await wait("处理完") { !store.documents.busy }
        XCTAssertEqual(store.documents.message, "文件已经不在了")
        XCTAssertEqual(store.documents.report?.entries.count, 1)
        XCTAssertFalse(store.documents.offersSuggestions)
    }

    /// 没移成的放回列表，保留勾选和原因
    func testFailedFilesComeBack() async throws {
        try put("Papers/a.pdf", "same"); try put("Downloads/a.pdf", "same")
        FileCleanup.trash = { _ in throw CocoaError(.fileWriteNoPermission) }
        let store = Store()
        await settled(store)
        store.documents.load(store)
        await wait("列表读完") { store.documents.report != nil && !store.documents.loading }
        store.documents.selectSuggested()
        store.documents.clean(store)
        await wait("处理完") { !store.documents.busy }
        XCTAssertEqual(store.documents.report?.entries.count, 2)
        XCTAssertEqual(store.documents.selection.count, 1)
        XCTAssertEqual(store.documents.message, "未能移走")
        XCTAssertFalse(store.documents.offersSuggestions)
    }

    func testCleanAsksToQuitWeChatThenContinues() async throws {
        let copy = try put(account + "/msg/file/2026-01/a(1).pdf", "same")
        try put(account + "/msg/file/2026-01/a.pdf", "same")
        let store = Store()
        await settled(store)
        store.documents.load(store)
        await wait("列表读完") { store.documents.report != nil && !store.documents.loading }
        WeChat.runningOverride = true
        store.documents.selectSuggested()
        store.documents.clean(store)
        XCTAssertEqual(store.quitStep, .asking)
        store.cancelQuit()
        XCTAssertTrue(fm.fileExists(atPath: copy), "没允许就什么都不做")
        XCTAssertEqual(store.documents.selection.count, 1)

        store.documents.clean(store)
        store.allowQuit()
        await wait("退出后自动清理") { !fm.fileExists(atPath: copy) && !store.documents.busy }
        XCTAssertNil(store.quitStep)
        XCTAssertEqual(store.documents.message, "已移走 不到 1 MB")

        // 还原之后，列表要把它读回来
        await settled(store)
        store.restoreWeChat()
        let epoch = store.fileEpoch
        await wait("还原") { fm.fileExists(atPath: copy) && store.fileEpoch > epoch }
        store.documents.loadIfNeeded(store)
        await wait("列表读完") { !store.documents.loading }
        XCTAssertEqual(store.documents.report?.entries.count, 2)
    }

    /// 没填密钥时，设置页里的控件也都能点、能输入
    func testSettingsControlsReceiveClicks() async throws {
        let store = Store()
        await settled(store)
        store.showSettings = true
        let view = NSHostingView(rootView: PanelView {}.environment(store))
        view.frame = NSRect(origin: .zero, size: PanelMetrics.windowSize)
        let panel = SweepPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        panel.orderFrontRegardless()
        defer { panel.orderOut(nil) }
        func all<T: NSView>(_ type: T.Type, in v: NSView) -> [T] { v.subviews.flatMap { ([$0 as? T].compactMap { $0 }) + all(type, in: $0) } }
        await wait("控件出现") { all(NSSwitch.self, in: view).count == 3 }
        view.layoutSubtreeIfNeeded()

        let combo = try XCTUnwrap(all(NSComboBox.self, in: view).first)
        let fields = all(NSTextField.self, in: view).filter(\.isEditable)
        XCTAssertEqual(fields.count, 3, "接口地址、密钥、模型")
        for control in fields as [NSControl] + all(NSSwitch.self, in: view) {
            XCTAssertTrue(control.isEnabled)
            let center = control.convert(NSPoint(x: control.bounds.midX, y: control.bounds.midY), to: view.superview)
            let hit = try XCTUnwrap(view.hitTest(center))
            XCTAssertTrue(hit === control || hit.isDescendant(of: control), "\(type(of: control)) 点不到")
        }
        combo.stringValue = "my-model"
        combo.delegate?.controlTextDidChange?(Notification(name: NSControl.textDidChangeNotification, object: combo))
        combo.sendAction(combo.action, to: combo.target)
        await wait("手动输入的模型存下来") { store.config.model == "my-model" }
        XCTAssertGreaterThan(combo.numberOfItems, 0)
        combo.selectItem(withObjectValue: AIConfig.defaultModel)
        await wait("下拉选的模型存下来") { store.config.model == AIConfig.defaultModel }
        let share = try XCTUnwrap(all(NSSwitch.self, in: view).last)
        share.performClick(nil)
        await wait("开关生效") { store.sharesNames == true }
        store.setSharesNames(false)
        UserDefaults.standard.removeObject(forKey: "sweepShareNames")
    }

    /// 粘贴密钥后点「保存」：马上写进文件，并拉取模型；失败也说清楚已经存了
    func testSaveWritesKeyAndFetchesModels() async throws {
        URLProtocol.registerClass(FakeModels.self)
        defer { URLProtocol.unregisterClass(FakeModels.self) }
        let store = Store()
        await settled(store)
        store.saveAndFetchModels(AIConfig(baseURL: "https://models.test", model: "b", apiKey: " test-key\n"))
        XCTAssertEqual(AIConfig.stored()?.apiKey, "test-key", "点下去就已经写进文件")
        await wait("模型拉取完") { !store.connecting }
        XCTAssertEqual(store.models, ["a", "b"])
        XCTAssertEqual(store.modelStatus, "已保存，2 个模型可用")
        XCTAssertEqual(Store().config.apiKey, "test-key", "重新打开应用还在")

        store.saveAndFetchModels(AIConfig(baseURL: "https://models.test", model: "b", apiKey: "wrong"))
        await wait("失败也有结果") { !store.connecting }
        XCTAssertEqual(store.modelStatus, "已保存，但密钥无效")
        // 连点两次，以最后一次为准
        store.saveAndFetchModels(AIConfig(baseURL: "https://models.test", model: "b", apiKey: "wrong"))
        store.saveAndFetchModels(AIConfig(baseURL: "https://models.test", model: "zzz", apiKey: "test-key"))
        await wait("最后一次有结果") { !store.connecting }
        XCTAssertEqual(store.modelStatus, "已保存，请选择模型")
    }

    private func quarantine(daysAgo: Int, _ name: String) throws {
        let id = String(Int(Date().timeIntervalSince1970) - daysAgo * 86400), rel = "msg/file/2026-01/\(name)"
        let root = WeChat.quarantineRoot().dropFirst(home.count + 1) + "/" + id
        try put(root + "/" + rel, name)
        try put(root + "/manifest.tsv", "\(id)\t\(rel)\t4\tfile\n")
    }

    /// 放满期限的自动删掉，没到期的留着；合计还原一次还清
    func testQuarantineExpiresAndRestoresTogether() async throws {
        try put(account + "/msg/file/2026-01/x.pdf", "keep")
        try quarantine(daysAgo: 31, "old.pdf"); try quarantine(daysAgo: 29, "b.pdf"); try quarantine(daysAgo: 1, "c.pdf")
        let store = Store()
        XCTAssertEqual(store.quarantineDays, 30)
        await settled(store)
        await wait("到期的删掉") { WeChat.quarantined().count == 2 && store.quarantine.count == 2 && !store.wechatBusy }
        store.restoreWeChat()
        await wait("还原") { !store.wechatBusy && store.quarantine.isEmpty && !store.scanning }
        for name in ["b.pdf", "c.pdf"] { XCTAssertTrue(fm.fileExists(atPath: home + "/" + account + "/msg/file/2026-01/" + name)) }
        XCTAssertFalse(fm.fileExists(atPath: home + "/" + account + "/msg/file/2026-01/old.pdf"))
        XCTAssertEqual(store.wechatMessage, "已还原 2 个文件")
    }

    func testPurgeDeletesWholeQuarantine() async throws {
        try put(account + "/msg/file/2026-01/x.pdf", "keep")
        try quarantine(daysAgo: 3, "b.pdf"); try quarantine(daysAgo: 1, "c.pdf")
        let store = Store()
        await settled(store)
        await wait("读到隔离区") { store.quarantine.count == 2 }
        store.purgeWeChat()
        XCTAssertTrue(store.quarantine.isEmpty, "界面立刻更新")
        await wait("删完") { !store.wechatBusy }
        XCTAssertTrue(WeChat.quarantined().isEmpty)
        XCTAssertTrue(fm.fileExists(atPath: home + "/" + account + "/msg/file/2026-01/x.pdf"), "微信里的不能动")
    }
}

/// 假的模型接口，不联网
private final class FakeModels: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "models.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let ok = request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key"
        let response = HTTPURLResponse(url: request.url!, statusCode: ok ? 200 : 401, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"data":[{"id":"b"},{"id":"a"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
