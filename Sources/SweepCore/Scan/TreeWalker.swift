import Darwin
import Foundation

/// 目录里的一个条目。`name` 指向内核填好的缓冲区，只在回调期间有效。
struct RawEntry {
    let name: UnsafeRawBufferPointer
    let isRegular: Bool
    let fileID: UInt64
    let linkCount: UInt32
    /// 实际占用的磁盘空间（和 du 一致；稀疏文件只算真正写入的部分）
    let allocated: Int64
    /// 文件长度
    let length: Int64
    let modified: Int64

    var nameString: String { String(decoding: name, as: UTF8.self) }
}

/// 每个工作线程各持有一个访问者，互不共享状态，结束后再合并。
protocol TreeVisitor {
    mutating func file(root: Int, entry: RawEntry)
    mutating func endDirectory(root: Int, path: String)
}

extension TreeVisitor {
    mutating func endDirectory(root: Int, path: String) {}
}

/// 并行目录遍历。
///
/// 用 `getattrlistbulk` 一次系统调用取回一批条目的大小、链接数、修改时间，
/// 省掉逐个文件 `lstat`；所有根目录共用一组线程，大目录不会拖住整体。
/// 不跟随符号链接，也不进入其它卷（挂载点、NAS）。
enum TreeWalker {
    /// 实测 4–6 个线程最快，再多只是在内核里互相等锁
    static let defaultWorkers = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount))

    static func walk<V: TreeVisitor>(roots: [String], workers: Int = defaultWorkers,
                                     qos: QualityOfService = .userInitiated, recursive: Bool = true,
                                     makeVisitor: () -> V) -> [V] {
        let queue = WorkQueue()
        for (i, root) in roots.enumerated() {
            var st = stat()
            guard lstat(root, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { continue }
            queue.push([Job(root: i, device: st.st_dev, path: root)])
        }
        let visitors = VisitorBox((0..<workers).map { _ in makeVisitor() })
        let group = DispatchGroup()
        for w in 0..<workers {
            group.enter()
            let thread = Thread {
                var visitor = visitors.take(w)
                run(queue, recursive, &visitor)
                visitors.put(visitor, w)
                group.leave()
            }
            thread.qualityOfService = qos
            thread.stackSize = 1 << 19
            thread.start()
        }
        group.wait()
        return visitors.all
    }

    // MARK: 工作线程

    private static let bufferSize = 128 * 1024

    private static func run<V: TreeVisitor>(_ queue: WorkQueue, _ recursive: Bool, _ visitor: inout V) {
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)
        defer { buffer.deallocate() }
        var found: [Job] = []
        while let job = queue.pop() {
            found.removeAll(keepingCapacity: true)
            read(job, buffer, &visitor, &found)
            queue.finish(adding: recursive ? found : [])
        }
    }

    private static func read<V: TreeVisitor>(_ job: Job, _ buffer: UnsafeMutableRawPointer,
                                             _ visitor: inout V, _ found: inout [Job]) {
        let fd = open(job.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }

        var attrs = attrlist()
        attrs.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrs.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | Attr.error | Attr.name
            | Attr.device | Attr.type | Attr.modified | Attr.fileID
        attrs.fileattr = Attr.linkCount | Attr.allocated | Attr.length

        while true {
            let count = getattrlistbulk(fd, &attrs, buffer, bufferSize, 0)
            guard count > 0 else { break }
            var record = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let size = Int(record.loadUnaligned(as: UInt32.self))
                parse(record, job, &visitor, &found)
                record += size
            }
        }
        visitor.endDirectory(root: job.root, path: job.path)
    }

    /// 返回的属性按位从低到高紧挨着排，缺的属性不占位置，所以要对照 returned 逐个取。
    private static func parse<V: TreeVisitor>(_ record: UnsafeRawPointer, _ job: Job,
                                              _ visitor: inout V, _ found: inout [Job]) {
        var p = record + 4
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size
        func next<T: BitwiseCopyable>(_ type: T.Type) -> T {
            defer { p += MemoryLayout<T>.size }
            return p.loadUnaligned(as: type)
        }

        let common = returned.commonattr
        if common & Attr.error != 0, next(UInt32.self) != 0 { return }
        guard common & Attr.name != 0 else { return }
        let nameAt = p
        let ref = next(attrreference_t.self)
        let name = UnsafeRawBufferPointer(start: nameAt + Int(ref.attr_dataoffset),
                                          count: max(0, Int(ref.attr_length) - 1))
        let device = common & Attr.device != 0 ? next(dev_t.self) : job.device
        let type = common & Attr.type != 0 ? next(fsobj_type_t.self) : 0
        let modified = common & Attr.modified != 0 ? next(timespec.self).tv_sec : 0
        let fileID = common & Attr.fileID != 0 ? next(UInt64.self) : 0

        if type == UInt32(VDIR.rawValue) {
            guard device == job.device else { return }
            found.append(Job(root: job.root, device: job.device,
                             path: job.path + "/" + String(decoding: name, as: UTF8.self)))
            return
        }
        let file = returned.fileattr
        let links = file & Attr.linkCount != 0 ? next(UInt32.self) : 1
        let allocated = file & Attr.allocated != 0 ? next(off_t.self) : 0
        let length = file & Attr.length != 0 ? next(off_t.self) : 0
        visitor.file(root: job.root, entry: RawEntry(
            name: name, isRegular: type == UInt32(VREG.rawValue), fileID: fileID,
            linkCount: links, allocated: allocated, length: length, modified: Int64(modified)))
    }

    private enum Attr {
        static let name = attrgroup_t(ATTR_CMN_NAME)
        static let device = attrgroup_t(ATTR_CMN_DEVID)
        static let type = attrgroup_t(ATTR_CMN_OBJTYPE)
        static let modified = attrgroup_t(ATTR_CMN_MODTIME)
        static let fileID = attrgroup_t(ATTR_CMN_FILEID)
        static let error = attrgroup_t(ATTR_CMN_ERROR)
        static let linkCount = attrgroup_t(ATTR_FILE_LINKCOUNT)
        static let allocated = attrgroup_t(ATTR_FILE_ALLOCSIZE)
        static let length = attrgroup_t(ATTR_FILE_DATALENGTH)
    }
}

// MARK: - 线程间共享

private struct Job {
    let root: Int
    let device: dev_t
    let path: String
}

/// 后进先出的待办目录栈；`active` 归零且栈空即全部完成。
private final class WorkQueue: @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [Job] = []
    private var active = 0

    func push(_ new: [Job]) {
        condition.lock()
        jobs.append(contentsOf: new)
        condition.unlock()
    }

    func pop() -> Job? {
        condition.lock()
        defer { condition.unlock() }
        while jobs.isEmpty {
            if active == 0 {
                condition.broadcast()
                return nil
            }
            condition.wait()
        }
        active += 1
        return jobs.removeLast()
    }

    func finish(adding new: [Job]) {
        condition.lock()
        active -= 1
        jobs.append(contentsOf: new)
        if new.count > 1 || (active == 0 && jobs.isEmpty) {
            condition.broadcast()
        } else if new.count == 1 {
            condition.signal()
        }
        condition.unlock()
    }
}

private final class VisitorBox<V>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [V]
    init(_ items: [V]) { self.items = items }
    func take(_ i: Int) -> V { lock.withLock { items[i] } }
    func put(_ v: V, _ i: Int) { lock.withLock { items[i] = v } }
    var all: [V] { lock.withLock { items } }
}
