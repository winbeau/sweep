import XCTest
@testable import SweepCore

final class IndexTests: XCTestCase {
    /// 应用、命令行和界面会同时读写索引，撞上了要等一等，不能悄悄丢掉
    func testConcurrentWritesAreNotLost() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-" + UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        Paths.homeOverride = home
        defer { Paths.homeOverride = NSTemporaryDirectory() + "sweep-idle"; try? FileManager.default.removeItem(atPath: home) }
        DispatchQueue.concurrentPerform(iterations: 80) { i in
            if i % 2 == 0 { SweepIndex.record(items: [], wechat: nil, free: Int64(i), total: 100, minInterval: 0) }
            else { _ = SweepIndex.recentSnapshots(5) }
        }
        XCTAssertEqual(SweepIndex.recentSnapshots(100).count, 40)
    }
}
