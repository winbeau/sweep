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

    func testGroups() {
        XCTAssertEqual(WeChat.groupOf("thumb_m"), "thumb")
        XCTAssertEqual(WeChat.groupOf("img_orig"), "img_orig")
        XCTAssertNil(WeChat.groupOf("rec_file"))   // rec_file 永不可清
        XCTAssertNil(WeChat.groupOf("file"))
        XCTAssertNil(WeChat.groupOf("db_message"))
        XCTAssertEqual(WeChat.suggestedGroups, ["thumb", "img_hd", "cache", "temp"])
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
}
