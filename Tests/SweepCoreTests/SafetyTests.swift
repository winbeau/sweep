import XCTest
@testable import SweepCore

final class SafetyTests: XCTestCase {
    func testAllowlistedPathPasses() {
        let t = CleanupTarget(id: "uv", title: "uv", tier: .reclaimable, category: "dev",
                              template: "~/.cache/uv", note: "")
        XCTAssertNil(Safety.validate(path: "~/.cache/uv", target: t))
    }

    func testOutsideAllowlistRejected() {
        let t = CleanupTarget(id: "uv", title: "uv", tier: .reclaimable, category: "dev",
                              template: "~/.cache/uv", note: "")
        let err = Safety.validate(path: "~/Documents", target: t)
        XCTAssertNotNil(err)
    }

    func testProtectedPrefixRejected() {
        let t = CleanupTarget(id: "docs", title: "docs", tier: .reclaimable, category: "dev",
                              template: "~/Documents", note: "")
        let err = Safety.validate(path: "~/Documents", target: t)
        XCTAssertEqual(err?.description.contains("受保护的文件夹"), true)
    }

    func testHomeItselfRejected() {
        let t = CleanupTarget(id: "h", title: "h", tier: .reclaimable, category: "dev",
                              template: "~", note: "")
        XCTAssertNotNil(Safety.validate(path: "~", target: t))
    }

    func testTreadmillScore() {
        let tm = Treadmill(count: 4, totalBytes: 40 * 1073741824, lastClean: Date(),
                           intervalDays: 10)
        XCTAssertEqual(tm.score, 4.0, accuracy: 0.01)
    }
}
