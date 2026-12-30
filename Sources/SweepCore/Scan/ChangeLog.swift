import CoreServices
import Foundation

/// 问系统的文件事件日志：某个时间点之后，这些目录里有没有动过。
/// 没动过的目录可以直接沿用上次量到的大小。
enum ChangeLog {
    static func currentEventID() -> UInt64 { FSEventsGetCurrentEventId() }

    /// 日志换代（重装系统、清空日志）时会变，变了就不能再对照旧的事件编号
    static func volumeID(of path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0, let uuid = FSEventsCopyUUIDForDevice(st.st_dev) else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// 返回 `since` 之后有变动的目录下标；日志不完整或超时返回 nil，调用方应当全部重量。
    static func changed(_ roots: [String], since: UInt64, timeout: TimeInterval = 1.5) -> Set<Int>? {
        changes(roots, since: since, timeout: timeout).map { $0.inside.union($0.beside) }
    }

    /// 分开说：inside 是里面动过的；beside 是只有上一层动过，多半是旁边的东西变了，自己有没有被整个换掉要另外看
    static func changes(_ roots: [String], since: UInt64, timeout: TimeInterval) -> (inside: Set<Int>, beside: Set<Int>)? {
        guard !roots.isEmpty else { return ([], []) }
        let replay = Replay(roots)
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(replay).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let replay = Unmanaged<Replay>.fromOpaque(info!).takeUnretainedValue()
            let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            for i in 0..<count { replay.handle(String(cString: paths[i]), Int(flags[i])) }
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, roots as CFArray, since, 0,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer)) else { return nil }
        let queue = DispatchQueue(label: "sweep.fsevents", qos: .userInitiated)
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        let finished = replay.done.wait(timeout: .now() + timeout) == .success
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        queue.sync {}   // 等在途回调跑完，replay 才能释放
        FSEventStreamRelease(stream)
        return finished && !replay.incomplete ? (replay.inside, replay.beside) : nil
    }

    private final class Replay {
        let done = DispatchSemaphore(value: 0)
        private let roots: [String]
        private(set) var inside = Set<Int>()
        private(set) var beside = Set<Int>()
        private(set) var incomplete = false

        init(_ roots: [String]) { self.roots = roots.map { $0 + "/" } }

        func handle(_ path: String, _ flags: Int) {
            if flags & kFSEventStreamEventFlagHistoryDone != 0 { done.signal(); return }
            if flags & (kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                        | kFSEventStreamEventFlagEventIdsWrapped) != 0 { incomplete = true }
            let dir = path.hasSuffix("/") ? path : path + "/"
            // 带这个标记时，日志只说「这下面有变动」，没有细分到哪一个
            let deep = flags & kFSEventStreamEventFlagMustScanSubDirs != 0
            for (i, root) in roots.enumerated() {
                if dir.hasPrefix(root) || deep && root.hasPrefix(dir) { inside.insert(i) } else if root.hasPrefix(dir) { beside.insert(i) }
            }
        }
    }
}

/// 各目录上次量到的大小，以及量之前的事件编号
struct SizeCache: Codable {
    var volume: String
    var eventID: UInt64
    var bytes: [String: Int64]

    /// 应用和命令行的磁盘权限不同，量到的数字不能混用
    private static var file: String {
        Paths.support + (ProcessInfo.processInfo.processName == "SweepApp" ? "/sizes.json" : "/sizes-cli.json")
    }

    static func load() -> SizeCache? {
        guard let data = FileManager.default.contents(atPath: file) else { return nil }
        return try? JSONDecoder().decode(SizeCache.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(atPath: Paths.support, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: Self.file), options: .atomic)
    }

    /// 只重量有变动的目录。
    /// 一直开着没关的大文件（虚拟机磁盘）变大时系统不一定记事件，
    /// 所以这条快路径只用于打开面板时的自动刷新；手动和每日扫描都走完整测量。
    /// - Parameter touched: 刚刚自己动过的路径。事件写进日志有延迟，所以包含它们的目录不看日志，直接重量。
    static func measure(_ paths: [String], incremental: Bool, touched: Set<String> = [], qos: QualityOfService) -> [Int64] {
        let volume = ChangeLog.volumeID(of: Paths.home) ?? ""
        let eventID = ChangeLog.currentEventID()
        var known: [String: Int64] = [:]
        if incremental, !volume.isEmpty, let old = load(), old.volume == volume {
            let candidates = paths.filter { path in
                old.bytes[path] != nil && !touched.contains { $0 == path || $0.hasPrefix(path + "/") }
            }
            if let changed = ChangeLog.changed(candidates, since: old.eventID) {
                for (i, path) in candidates.enumerated() where !changed.contains(i) { known[path] = old.bytes[path] }
            }
        }
        let stale = paths.filter { known[$0] == nil }
        for (path, bytes) in zip(stale, Sizing.bytes(of: stale, qos: qos)) { known[path] = bytes }
        SizeCache(volume: volume, eventID: eventID, bytes: known).save()
        return paths.map { known[$0] ?? 0 }
    }
}
