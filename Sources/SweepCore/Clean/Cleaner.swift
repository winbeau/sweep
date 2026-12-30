import Foundation

public struct CleanResult: Sendable {
    public let deleted: [ScanItem]
    public let failed: [(String, String)]
    public let freed: Int64
    public let before: Int64
    public let after: Int64

    /// 删掉的内容有多大。`freed` 是磁盘前后之差，会混进别的程序同时在写的量。
    public var deletedBytes: Int64 { deleted.reduce(0) { $0 + $1.bytes } }
}

public enum Cleaner {
    /// 逐项删除，多项并行。会阻塞，界面里请放到后台线程调用。
    /// - Parameter onProgress: 每处理完一项回调一次（已完成数），可能来自任意线程
    public static func clean(items: [ScanItem], dryRun: Bool = false, toTrash: Bool = false,
                             onProgress: (@Sendable (Int) -> Void)? = nil) -> CleanResult {
        let before = Sizing.freeBytes()
        let chosen = items.filter(\.canSelect)
        let outcome = Outcome()

        let work = DispatchQueue(label: "sweep.clean", qos: .userInitiated, attributes: .concurrent)
        let slots = DispatchSemaphore(value: 4)
        let group = DispatchGroup()
        for item in chosen {
            slots.wait()
            work.async(group: group) {
                let error = remove(item, dryRun: dryRun, toTrash: toTrash)
                let done = outcome.record(item, error)
                onProgress?(done)
                slots.signal()
            }
        }
        group.wait()

        let (deleted, failed) = outcome.result
        if !dryRun {
            let now = Date().timeIntervalSince1970
            History.append(deleted.map {
                HistoryRecord(ts: now, target: $0.target.id, title: $0.target.fullTitle, path: $0.path,
                              bytes: $0.bytes, freed: $0.bytes, action: "clean")
            })
        }
        let after = Sizing.freeBytes()
        return CleanResult(deleted: deleted, failed: failed,
                           freed: after - before, before: before, after: after)
    }

    /// 返回失败原因；nil 表示成功
    private static func remove(_ item: ScanItem, dryRun: Bool, toTrash: Bool) -> String? {
        if let uuid = item.target.simulator { return Simulators.delete(uuid, dryRun: dryRun) }
        // 扫描之后情况可能变了，动手前重新校验
        let parts = ClaudeVM.files(of: item.target)
        if let parts, parts.isEmpty { return "没有可以删的镜像" }
        for path in parts ?? [item.path] {
            if let err = Safety.validate(path: path, target: item.target) { return err.description }
        }
        if let kind = item.target.kind, !kind.isGenuine(item.path) { return "不是工具生成的文件夹" }
        if Usage.now().isBusy(item.target, path: item.path) { return item.target.requiresQuit != nil ? "应用正在运行" : "正在使用" }
        if dryRun { return nil }

        let fm = FileManager.default
        do {
            let victims = try parts ?? (item.target.deletesContents
                ? fm.contentsOfDirectory(atPath: item.path).map { item.path + "/" + $0 }
                : [item.path])
            for path in victims {
                if toTrash {
                    try fm.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                } else {
                    try fm.removeItem(atPath: path)
                }
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

private final class Outcome: @unchecked Sendable {
    private let lock = NSLock()
    private var deleted: [ScanItem] = []
    private var failed: [(String, String)] = []

    func record(_ item: ScanItem, _ error: String?) -> Int {
        lock.withLock {
            if let error { failed.append((item.target.fullTitle, error)) } else { deleted.append(item) }
            return deleted.count + failed.count
        }
    }

    var result: ([ScanItem], [(String, String)]) { lock.withLock { (deleted, failed) } }
}
