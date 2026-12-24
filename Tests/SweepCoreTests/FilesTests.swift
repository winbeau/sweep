import XCTest
@testable import SweepCore

final class FilesTests: XCTestCase {
    var home = ""
    let fm = FileManager.default
    static let account = "Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid_t"

    override func setUpWithError() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("sweep-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        home = String(cString: realpath(dir.path, nil))
        Paths.homeOverride = home
        WeChat.runningOverride = false
        FileCleanup.trash = { try FileManager.default.removeItem(at: $0) }
    }

    override func tearDown() {
        Paths.homeOverride = NSTemporaryDirectory() + "sweep-idle"
        WeChat.runningOverride = nil
        FileCleanup.trash = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        StubModel.reply = nil
        URLProtocol.unregisterClass(StubModel.self)
        try? fm.removeItem(atPath: home)
    }

    @discardableResult
    private func put(_ rel: String, _ content: String, days: Double = 30) throws -> String {
        let path = home + "/" + rel
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(content.utf8).write(to: URL(fileURLWithPath: path))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -days * 86400)], ofItemAtPath: path)
        return path
    }
    private func exists(_ path: String) -> Bool { fm.fileExists(atPath: path) }

    func testFindsDuplicatesAcrossFoldersAndWeChat() throws {
        let big = String(repeating: "x", count: 100_000)
        let own = try put("Documents/项目/方案.pptx", big + "A" + big)
        let downloaded = try put("Downloads/方案 (1).pptx", big + "A" + big, days: 90)
        let wechat = try put(Self.account + "/msg/file/2026-01/方案.pptx", big + "A" + big, days: 200)
        try put("Documents/同大小.pptx", big + "B" + big)          // 首尾和大小都一样，只有中间不同
        let linked = home + "/Documents/硬链接.pptx"
        XCTAssertEqual(link(own, linked), 0)                      // 硬链接不占空间，不算重复
        try put("Documents/app/node_modules/x/方案.pptx", big + "A" + big)
        try put("Documents/.git/方案.pptx", big + "A" + big)
        try put("Documents/照片.jpg", big + "A" + big)

        try put("Papers/论文/main.tex", "t")                        // 项目里的重复是有意的
        let figures = [try put("Papers/论文/figs/图.pdf", "f"), try put("Papers/论文/out/图.pdf", "f")]
        let papers = FileLister.load(.folder(title: "Papers", path: home + "/Papers"))
        XCTAssertEqual(papers.duplicates, [])
        XCTAssertEqual(figures.map { FileAdvisor.local(papers)[$0]?.verdict }, [.keep, .keep])

        let report = FileLister.load(.documents)
        XCTAssertFalse(report.entries.contains { figures.contains($0.path) })
        XCTAssertEqual(report.duplicates.count, 1)
        let group = try XCTUnwrap(report.duplicates.first)
        XCTAssertEqual(group.count, 3)
        XCTAssertTrue([own, linked].contains(group[0]), "自己整理过的文件夹优先保留")
        XCTAssertEqual(Array(group.dropFirst()), [downloaded, wechat])
        XCTAssertFalse(report.entries.contains { $0.name.hasSuffix("jpg") || $0.path.contains("node_modules") || $0.path.contains(".git") })

        let advice = FileAdvisor.local(report)
        XCTAssertEqual(advice.count, report.entries.count, "每个文件都要有一条建议")
        XCTAssertEqual(advice[group[0]]?.verdict, .keep)
        XCTAssertEqual(advice[downloaded]?.verdict, .remove)
        XCTAssertEqual(advice[wechat]?.verdict, .remove)
    }

    func testMoveSendsEachFileToTheRightPlace() throws {
        let kept = try put("Papers/a.pdf", "same"), copy = try put("Downloads/a.pdf", "same")
        let wechat = try put(Self.account + "/msg/file/2026-01/a.pdf", "same"), other = try put(Self.account + "/msg/file/2026-01/b.pdf", "b")
        let report = FileLister.load(.documents)
        let byPath = Dictionary(uniqueKeysWithValues: report.entries.map { ($0.path, $0) })
        let keepers = [copy: byPath[kept]!, wechat: byPath[kept]!]
        let r = FileCleanup.move([byPath[copy]!, byPath[wechat]!], keepers: keepers)
        XCTAssertEqual(Set(r.moved.map(\.path)), [copy, wechat])
        XCTAssertEqual(r.failures, [])
        XCTAssertFalse(exists(copy)); XCTAssertFalse(exists(wechat))
        XCTAssertTrue(exists(kept)); XCTAssertTrue(exists(other), "没勾的不能动")

        // 只有几个字节的批次也要看得见、还得了，还原后不留空批次
        let batch = try XCTUnwrap(WeChat.quarantined().first)
        XCTAssertEqual(WeChat.restore(batch: batch.id).count, 1)
        XCTAssertTrue(exists(wechat))
        XCTAssertEqual(WeChat.quarantined(), [])
    }

    func testMoveRefusesWhatChanged() throws {
        let kept = try put("Papers/a.pdf", "same"), copy = try put("Downloads/a.pdf", "same"), edited = try put("Desktop/b.docx", "old")
        let byPath = Dictionary(uniqueKeysWithValues: FileLister.load(.documents).entries.map { ($0.path, $0) })
        try put("Desktop/b.docx", "new text")
        try fm.removeItem(atPath: kept)
        XCTAssertEqual(FileCleanup.move([byPath[kept]!]).gone.map(\.path), [kept], "已经不在的不算失败")
        let r = FileCleanup.move([byPath[copy]!, byPath[edited]!], keepers: [copy: byPath[kept]!])
        XCTAssertEqual(r.moved, [])
        XCTAssertEqual(r.failures.count, 2)
        XCTAssertTrue(exists(copy), "保留的那份没了，副本就不能再动")
        XCTAssertTrue(exists(edited))
    }

    func testOnlyListedFoldersAreMovable() throws {
        func check(_ rel: String) -> SafetyError? {
            Safety.validate(userFile: FileEntry(path: home + "/" + rel, bytes: 1, modified: 1, origin: .folder(title: "", root: "")))
        }
        XCTAssertNil(check("Documents/a.pdf"))
        for rel in ["Documents", "Library/Mail/a.pdf", ".ssh/id.pdf", "Documents/../.ssh/a.pdf"] { XCTAssertNotNil(check(rel), rel) }
        let outside = try put("secret/a.pdf", "x")
        try fm.createDirectory(atPath: home + "/Documents", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home + "/Documents/link", withDestinationPath: (outside as NSString).deletingLastPathComponent)
        XCTAssertNotNil(check("Documents/link/a.pdf"))
        try fm.createDirectory(atPath: Paths.support, withIntermediateDirectories: true)
        try "~/Documents/保留\n".write(toFile: Paths.whitelistFile, atomically: true, encoding: .utf8)
        XCTAssertNotNil(check("Documents/保留/a.pdf"))
    }

    func testNamesAndLocalRules() {
        XCTAssertEqual(FileNames.family("方案 v1.pptx"), FileNames.family("方案 最终版(1).pptx"))
        XCTAssertNotEqual(FileNames.family("实验1.docx"), FileNames.family("实验2.docx"))
        XCTAssertNotEqual(FileNames.family("第1章.pdf"), FileNames.family("第2章.pdf"))
        XCTAssertTrue(FileNames.isCopy("报告 副本.pdf"))
        XCTAssertFalse(FileNames.isCopy("报告 2024.pdf"))

        let now = Date()
        func entry(_ name: String, _ days: Double) -> FileEntry {
            FileEntry(path: "/d/" + name, bytes: 10, modified: Int64(now.timeIntervalSince1970 - days * 86400), origin: .folder(title: "下载", root: "/d"))
        }
        let list = [entry("合同.pdf", 900), entry("App.dmg", 5), entry("方案 v1.docx", 40), entry("方案 v2.docx", 20), entry("旧.pdf", 800)]
        let advice = FileAdvisor.local(FileReport(entries: list, duplicates: []), now: now)
        XCTAssertEqual(list.map { advice[$0.path]!.verdict }, [.keep, .remove, .review, .keep, .review])
    }

    /// 发给模型的只有文件名、大小、日期和大致位置；证件合同类不听「建议删除」
    func testModelSeesNamesOnlyAndCannotCondemnImportantFiles() async throws {
        try put("Documents/私人目录/会议通知.docx", "a", days: 400)
        try put("Documents/私人目录/购房合同.pdf", "bb", days: 500)
        AIConfig(baseURL: "https://stub.invalid/v1/chat/completions", model: "m", apiKey: "k").save()
        let mode = try fm.attributesOfItem(atPath: AI.configPath)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertTrue(URLProtocol.registerClass(StubModel.self))
        StubModel.reply = { _ in
            #"好的：{"items":[{"i":0,"v":"remove","r":"购房合同"},{"i":1,"v":"remove","r":"过期的\n会议通知"},{"i":9,"v":"keep","r":"x"}]}"#
        }
        let report = FileLister.load(.documents)
        let box = Box()
        await FileAdvisor.refine(report) { box.add($0) }
        let byName = Dictionary(uniqueKeysWithValues: box.all.map { (($0.key as NSString).lastPathComponent, $0.value) })
        XCTAssertEqual(byName["购房合同.pdf"]?.verdict, .keep)
        XCTAssertEqual(byName["会议通知.docx"], FileAdvice(.remove, "过期的 会议通知"))
        XCTAssertEqual(StubModel.requests.count, 1)
        let sent = try XCTUnwrap(StubModel.requests.first)
        XCTAssertEqual(sent.url, "https://stub.invalid/v1/chat/completions")
        XCTAssertTrue(sent.body.contains("会议通知"))
        XCTAssertFalse(sent.body.contains("私人目录"))
        XCTAssertFalse(sent.body.contains(home))

        await FileAdvisor.refine(report) { _ in }
        XCTAssertEqual(StubModel.requests.count, 1, "问过的不再重复问")
    }

    func testConfigAcceptsPastedAddresses() {
        for base in ["api.x.com", "https://api.x.com/", " https://api.x.com/chat/completions "] {
            XCTAssertEqual(AIConfig(baseURL: base, apiKey: "k").request("models", timeout: 1)?.url?.absoluteString, "https://api.x.com/models", base)
        }
        XCTAssertFalse(AIConfig(baseURL: "https://api.x.com").isUsable)
        XCTAssertTrue(AIConfig(baseURL: "http://localhost:11434/v1").isUsable)
    }
}

private final class Box: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: FileAdvice] = [:]
    func add(_ new: [String: FileAdvice]) { lock.withLock { items.merge(new) { _, b in b } } }
    var all: [String: FileAdvice] { lock.withLock { items } }
}

/// 拦住发往模型的请求，测试不联网
private final class StubModel: URLProtocol {
    nonisolated(unsafe) static var reply: ((String) -> String)? { didSet { requests = [] } }
    nonisolated(unsafe) static var requests: [(url: String, body: String)] = []

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "stub.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { body.append(contentsOf: buffer[..<n]) }
            stream.close()
        }
        let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let text = (obj?["messages"] as? [[String: Any]])?.compactMap { $0["content"] as? String }.joined(separator: "\n") ?? ""
        Self.requests.append((request.url!.absoluteString, text))
        let answer = try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": Self.reply?(text) ?? ""]]]])
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer)
        client?.urlProtocolDidFinishLoading(self)
    }
}
