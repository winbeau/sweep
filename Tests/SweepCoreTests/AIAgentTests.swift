import XCTest
@testable import SweepCore

final class AIAgentTests: XCTestCase {
    func testToolsRegistered() {
        let tools = AIAgent.makeTools(items: [], wechat: .notInstalled)
        let names = tools.map(\.name)
        XCTAssertTrue(names.contains("list_cleanup_targets"))
        XCTAssertTrue(names.contains("get_wechat_plan"))
        XCTAssertTrue(names.contains("get_disk_status"))
        XCTAssertEqual(tools.count, 5)
    }

    func testToolsAreReadOnly() {
        let tools = AIAgent.makeTools(items: [], wechat: .notInstalled)
        // 没有任何删除/清理类工具
        XCTAssertFalse(tools.contains { n in ["delete", "remove", "execute", "purge", "wipe"].contains { n.name.contains($0) } })
    }

    func testDiskStatusHandler() {
        let tools = AIAgent.makeTools(items: [], wechat: .notInstalled)
        let t = tools.first { $0.name == "get_disk_status" }!
        let out = t.handler([:])
        let data = Data(out.utf8)
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertNotNil(obj?["freeBytes"])
    }

    /// 项目名、文件名、路径都不能出现在发给模型的内容里
    func testNothingPersonalReachesTheModel() {
        let rust = CleanupTarget(id: "rust-debug:/Users/me/secret-app/target/debug", title: "secret-app",
                                 tier: .reclaimable, category: "Rust", template: "/Users/me/secret-app/target/debug",
                                 note: "", group: "Rust 编译产物")
        let dmg = CleanupTarget(id: "installers", title: "secret-contract.zip", tier: .oneTime, category: "下载",
                                template: "/Users/me/Downloads/secret-contract.zip", note: "", group: "下载的安装包")
        let items = [rust, dmg].map { ScanItem(target: $0, path: $0.template, bytes: 1_000_000_000) }
        let tools = AIAgent.makeTools(items: items, wechat: .notInstalled)
        let listed = tools.first { $0.name == "list_cleanup_targets" }!.handler([:])
        let history = AIAgent.json(AIAgent.historyRows(items.map {
            HistoryRecord(ts: 1, target: $0.target.id, title: $0.target.fullTitle, path: $0.path,
                          bytes: 1, freed: 1, action: "clean")
        }))
        let context = AIContext.build(items: items, wechat: nil, free: 1, total: 2)
        for text in [listed, history, context] {
            XCTAssertFalse(text.contains("secret"), text)
            XCTAssertFalse(text.contains("Users"), text)
        }
        XCTAssertTrue(listed.contains("Rust 编译产物"))
        XCTAssertTrue(history.contains("rust-debug"))
    }
}
