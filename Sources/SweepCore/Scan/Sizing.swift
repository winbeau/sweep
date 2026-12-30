import AppKit
import Foundation

public enum Sizing {
    /// 一次遍历量出多个目录的实际占用，结果与 `paths` 一一对应。
    /// 文件直接返回自身占用；不存在或读不了返回 0。
    public static func bytes(of paths: [String], qos: QualityOfService = .userInitiated) -> [Int64] {
        var totals = paths.map(fileBytes)
        let parts = TreeWalker.walk(roots: paths, qos: qos) { SizeVisitor(count: paths.count) }

        // 硬链接在同一个根目录里只算一次（uv、pnpm 大量使用）
        var seen = Set<LinkedFile>()
        for part in parts {
            for i in totals.indices { totals[i] += part.totals[i] }
            for link in part.links where seen.insert(link).inserted {
                totals[link.root] += link.bytes
            }
        }
        return totals
    }

    public static func bytesSync(_ path: String) -> Int64 { bytes(of: [path])[0] }

    private static func fileBytes(_ path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return 0 }
        return Int64(st.st_blocks) * 512
    }

    /// 是真的文件夹；换成链接的、不在了的都不算
    public static func isRealFolder(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }

    /// 该 App 是否在运行
    public static func isRunning(bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    public static func freeBytes() -> Int64 {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        if let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let a = v.volumeAvailableCapacityForImportantUsage, a > 0 { return a }
        return fileSystem(.systemFreeSize)
    }

    public static func totalBytes() -> Int64 { fileSystem(.systemSize) }

    private static func fileSystem(_ key: FileAttributeKey) -> Int64 {
        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
        return (attrs?[key] as? NSNumber)?.int64Value ?? 0
    }
}

private struct LinkedFile: Hashable {
    let root: Int
    let fileID: UInt64
    let bytes: Int64
}

private struct SizeVisitor: TreeVisitor {
    var totals: [Int64]
    var links: [LinkedFile] = []

    init(count: Int) { totals = Array(repeating: 0, count: count) }

    mutating func file(root: Int, entry: RawEntry) {
        if entry.linkCount > 1 {
            links.append(LinkedFile(root: root, fileID: entry.fileID, bytes: entry.allocated))
        } else {
            totals[root] += entry.allocated
        }
    }
}
