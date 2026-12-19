import XCTest
@testable import SweepCore

/// 分类规则对照 wxkit src/domain/storage.rs 的单元测试
final class WeChatTests: XCTestCase {
    func testAttachVariants() {
        XCTAssertEqual(WeChat.classify("msg/attach/abc123/2024-01/Img/deadbeef.dat"), "img_orig")
        XCTAssertEqual(WeChat.classify("msg/attach/abc123/2024-01/Img/deadbeef_h.dat"), "img_hd")
        XCTAssertEqual(WeChat.classify("msg/attach/abc123/2024-01/Img/deadbeef_t.dat"), "img_thumb")
        XCTAssertEqual(WeChat.classify("msg/attach/abc123/2024-01/Img/deadbeef_t_M.dat"), "thumb_m")
        XCTAssertEqual(WeChat.classify("msg/attach/abc123/2024-01/Img/noext"), "attach_other")
        XCTAssertEqual(WeChat.classify("msg/attach/abc123/2024-13/Img/x.dat"), "attach_other")
        XCTAssertEqual(WeChat.classify("msg/attach/abc123/tmp/Img/x.dat"), "attach_other")
        XCTAssertEqual(WeChat.classify("msg/attach/abc123/.DS_Store"), "attach_other")
    }

    func testRecAndOthers() {
        XCTAssertEqual(WeChat.classify("msg/attach/abc/2023-05/Rec/f44077/V/2.mp4"), "rec_video")
        XCTAssertEqual(WeChat.classify("msg/attach/abc/2023-05/Rec/f44077/F/x.pdf"), "rec_file")
        XCTAssertEqual(WeChat.classify("msg/attach/abc/2023-05/Rec/f44077/A/1"), "rec_audio")
        XCTAssertEqual(WeChat.classify("msg/attach/abc/2023-05/Rec/f44077/Z/1"), "rec_other")
        XCTAssertEqual(WeChat.classify("msg/video/2024-01/abc.mp4"), "video")
        XCTAssertEqual(WeChat.classify("msg/video/2024-01/abc_thumb.jpg"), "video_thumb")
        XCTAssertEqual(WeChat.classify("msg/file/2024-02/a.pdf"), "file")
        XCTAssertEqual(WeChat.classify("cache/2026-11/x"), "cache")
        XCTAssertEqual(WeChat.classify("temp/x"), "temp")
        XCTAssertEqual(WeChat.classify("msg/migrate/x"), "migrate")
        XCTAssertEqual(WeChat.classify("business/sns/x"), "business_sns")
        XCTAssertEqual(WeChat.classify("business/zzz/x"), "business_other")
        XCTAssertEqual(WeChat.classify("db_storage/message/message_0.db"), "db_message")
        XCTAssertEqual(WeChat.classify("config/x"), "misc")
    }

    func testCategories() {
        XCTAssertEqual(WeChatCategory.of("thumb_m"), .thumb)
        XCTAssertEqual(WeChatCategory.of("img_orig"), .image)
        // 数据库、配置和认不出来的不可选
        for kind in ["db_message", "db_contact", "db_favorite", "db_other", "misc", "attach_other", "rec_other", "business_other"] {
            XCTAssertNil(WeChatCategory.of(kind), kind)
        }
        XCTAssertEqual(WeChatChoice().categories, [.cache, .thumb, .hd])
    }

    /// 界面上的数字要和真正移走的一致，不管怎么勾
    func testChoiceSizesMatchWhatMoves() throws {
        let root = NSTemporaryDirectory() + "wx-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: root) }
        let now = Date()
        func put(_ rel: String, _ size: Int, days: Double) throws {
            let path = root + "/" + rel
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                    withIntermediateDirectories: true)
            try Data(count: size).write(to: URL(fileURLWithPath: path))
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-days * 86400)], ofItemAtPath: path)
        }
        let img = "msg/attach/c/2024-01/Img/"
        try put(img + "old.dat", 1000, days: 400); try put(img + "old_t.dat", 1, days: 400); try put(img + "old_h.dat", 3000, days: 400)
        try put(img + "mid.dat", 500, days: 100); try put(img + "mid_t.dat", 2, days: 100)
        try put(img + "new.dat", 70, days: 0.2); try put(img + "new_t.dat", 4, days: 3)
        try put(img + "lone_t.dat", 8, days: 400)            // 没有原图，不动
        try put(img + "only_h.dat", 9000, days: 400)         // 只剩高清图，不动
        try put("msg/video/2024-01/v.mp4", 20000, days: 200); try put("msg/video/2024-01/v_thumb.jpg", 16, days: 200)
        try put("msg/file/2024-01/a.pdf", 600, days: 40); try put("msg/file/2024-01/b.pdf", 60, days: 0.5)
        try put("business/sns/x", 32, days: 50); try put("cache/x", 64, days: 2)
        try put("db_storage/message/message_0.db", 99999, days: 400); try put("config/x", 5, days: 400)

        let plan = WeChat.scan(root: root, choice: nil, now: now).plan
        let all = Set(WeChatCategory.allCases)
        let choices = WeChatAge.allCases.flatMap { age in
            [WeChatChoice(age: age), WeChatChoice(categories: [.image], age: age), WeChatChoice(categories: [.image, .thumb], age: age),
             WeChatChoice(categories: [.video, .thumb], age: age), WeChatChoice(categories: all, age: age), WeChatChoice(categories: [], age: age)]
        }
        for choice in choices {
            let moved = WeChat.scan(root: root, choice: choice, now: now).eligible
            XCTAssertEqual(moved.reduce(0) { $0 + $1.bytes }, plan.sizes.total(choice), "\(choice)")
            XCTAssertFalse(moved.contains { $0.rel.hasPrefix("db_storage") || $0.rel.hasPrefix("config") })
        }
        XCTAssertEqual(plan.sizes.total(WeChatChoice()), plan.suggestedBytes)
        XCTAssertEqual(plan.suggestedBytes, 64 + 3000 + 1 + 2 + 4 + 16)

        func names(_ c: Set<WeChatCategory>, _ age: WeChatAge) -> Set<String> {
            Set(WeChat.scan(root: root, choice: WeChatChoice(categories: c, age: age), now: now).eligible.map { ($0.rel as NSString).lastPathComponent })
        }
        XCTAssertEqual(names([.image], .any), ["old.dat", "mid.dat"])
        XCTAssertEqual(names([.image], .year), ["old.dat"])
        // 移走原图时留下它的缩略图当预览
        XCTAssertEqual(names([.image, .thumb], .year), ["old.dat", "mid_t.dat", "new_t.dat", "v_thumb.jpg"])
        XCTAssertEqual(names([.file], .any), ["a.pdf"])
    }

    func testDateValidation() {
        XCTAssertTrue(WeChat.dateOK("2024-01"))
        XCTAssertFalse(WeChat.dateOK("2024-13"))
        XCTAssertFalse(WeChat.dateOK("202401"))
    }

    func testReplacements() {
        XCTAssertEqual(WeChat.replacements(rel: "a/b/x_h.dat", kind: "img_hd").first?.0, "a/b/x.dat")
        let t = WeChat.replacements(rel: "a/b/x_t.dat", kind: "img_thumb")
        XCTAssertEqual(t.first?.0, "a/b/x.dat")
        XCTAssertEqual(t.last?.0, "a/b/x_h.dat")
        XCTAssertEqual(WeChat.replacements(rel: "a/b/v_thumb.jpg", kind: "video_thumb").first?.0, "a/b/v.mp4")
    }

    func testQuarantineExpiry() {
        let now = Date(timeIntervalSince1970: 10_000_000)
        let month = 30 * 86400
        let ages: [Int] = [month, month - 1, 0]
        let batches: [QuarantineBatch] = ages.map { age in
            let id = String(10_000_000 - age)
            return QuarantineBatch(id: id, bytes: 1)
        }
        XCTAssertEqual(WeChat.expired(batches, days: 30, now: now), [batches[0]])
        XCTAssertEqual(WeChat.expired(batches, days: 0, now: now), [], "从不")
    }
}
