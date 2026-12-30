import Foundation

/// 一个文件夹（或单个文件）里每一项此刻的样子。
/// 用来做两件事：判断原件在搬的过程中有没有变过，以及复制出来的是不是一模一样。
struct TreeSnapshot {
    struct Node: Equatable {
        let kind: FileKind
        let mode: mode_t
        let size: Int64
        let modified: timespec
        let changed: timespec
        let inode: UInt64
        let link: String?

        static func == (a: Node, b: Node) -> Bool {
            a.looksLike(b) && a.modified.tv_nsec == b.modified.tv_nsec && a.inode == b.inode
                && a.changed.tv_sec == b.changed.tv_sec && a.changed.tv_nsec == b.changed.tv_nsec
        }

        /// 复制出来的只能要求这些相同。HFS+ 的时间只精确到秒；文件夹的时间会因为访达写 .DS_Store 而变
        func looksLike(_ b: Node) -> Bool {
            kind == b.kind && mode == b.mode && link == b.link
                && (kind != .file || size == b.size && modified.tv_sec == b.modified.tv_sec)
        }
    }

    /// 键是相对路径，空字符串是它自己
    private(set) var nodes: [String: Node] = [:]
    /// 复制过去大约要占的空间
    private(set) var space: Int64 = 0
    private(set) var bytes: Int64 = 0

    var files: [String] { nodes.compactMap { $1.kind == .file ? $0 : nil } }

    static func path(_ root: String, _ rel: String) -> String { rel.isEmpty ? root : root + "/" + rel }

    /// 有一处读不了就抛错：漏掉的东西不能当成不存在
    static func take(_ root: String, _ control: MoveControl? = nil) throws -> TreeSnapshot {
        var out = TreeSnapshot(), stack = [""], device: dev_t?
        while let rel = stack.popLast() {
            if control?.isCancelled == true { throw MoveError.cancelled }
            let path = path(root, rel)
            var st = stat()
            guard lstat(path, &st) == 0 else { throw MoveError("有内容在搬的过程中不见了") }
            if let device, st.st_dev != device { throw MoveError("里面挂着另一块盘") }
            device = st.st_dev
            let kind = FileKind(st.st_mode)
            // 套接字、管道不用搬，程序启动时会重建
            if kind == .other { continue }
            if st.st_flags & UInt32(SF_DATALESS) != 0 { throw MoveError("有只存在 iCloud 里的文件") }
            out.nodes[rel] = Node(kind: kind, mode: st.st_mode & 0o7777, size: Int64(st.st_size), modified: st.st_mtimespec,
                                  changed: st.st_ctimespec, inode: st.st_ino, link: kind == .link ? Links.target(path) ?? "" : nil)
            switch kind {
            case .file:
                out.bytes += Int64(st.st_size)
                // 稀疏文件只算写过的部分；系统压缩过的文件复制后会展开
                let allocated = Int64(st.st_blocks) * 512
                out.space += st.st_flags & UInt32(UF_COMPRESSED) != 0 ? Int64(st.st_size) : min(allocated, Int64(st.st_size) + 4096)
            case .directory:
                errno = 0
                guard let d = opendir(path) else { throw MoveError("有读不了的文件夹") }
                closedir(d)
                for child in Links.children(path) { stack.append(rel.isEmpty ? child.name : rel + "/" + child.name) }
            default: break
            }
        }
        return out
    }

    /// 和之前一点没变。文件夹只看里面有哪些东西和权限；刚改过名的，顶层那一条的状态时间会变，不比
    func isUnchanged(since old: TreeSnapshot, renamed: Bool = false) -> Bool {
        guard nodes.count == old.nodes.count else { return false }
        return nodes.allSatisfy { rel, node in
            guard let before = old.nodes[rel] else { return false }
            if node.kind == .directory || renamed && rel.isEmpty {
                return node.inode == before.inode && node.looksLike(before)
                    && (node.kind == .directory || node.modified.tv_nsec == before.modified.tv_nsec)
            }
            return node == before
        }
    }

    /// 以前搬过一部分时，里面会有指向目的地的链接。那些已经在硬盘上了，不用再复制
    func links(into content: String) -> [String] {
        nodes.compactMap { rel, node in node.kind == .link && !rel.isEmpty && node.link == content + "/" + rel ? rel : nil }
    }

    func removing(_ gone: [String]) -> TreeSnapshot {
        var out = self
        for rel in gone { out.nodes[rel] = nil }
        return out
    }

    /// 其中一个子项的样子
    func part(_ rel: String) -> TreeSnapshot {
        if rel.isEmpty { return self }
        var out = TreeSnapshot()
        for (key, node) in nodes where key == rel || key.hasPrefix(rel + "/") { out.nodes[String(key.dropFirst(rel.count + 1))] = node }
        return out
    }

    /// 两边的结构、权限、大小、时间、链接都一样
    func looksLike(_ copy: TreeSnapshot) -> Bool {
        nodes.count == copy.nodes.count && nodes.allSatisfy { rel, node in copy.nodes[rel].map(node.looksLike) ?? false }
    }
}

/// 逐个文件比对内容
enum ContentCheck {
    private static let chunk = 1 << 20

    /// 系统自己加的标记，复制不过去，或者看一眼就会变
    private static let volatile: Set<String> = ["com.apple.provenance", "com.apple.macl", "com.apple.lastuseddate#PS"]

    /// 全部一样才返回 true。取消时抛错。
    static func same(_ a: String, _ b: String, _ snapshot: TreeSnapshot, _ control: MoveControl,
                     _ progress: @escaping (Int64) -> Void) throws -> Bool {
        let items = Array(snapshot.nodes.keys)
        let state = State(count: items.count)
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            guard let buffers = Buffers(chunk) else { state.fail(); return }
            while !control.isCancelled, let i = state.next() {
                let rel = items[i], x = TreeSnapshot.path(a, rel), y = TreeSnapshot.path(b, rel)
                var ok = attributes(x) == attributes(y)
                if ok, snapshot.nodes[rel]?.kind == .file { ok = sameFile(x, y, buffers, control) { progress(state.add($0)) } }
                if !ok { state.fail() }
            }
        }
        if control.isCancelled { throw MoveError.cancelled }
        return state.ok
    }

    static func attributes(_ path: String) -> [String: Data]? {
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { return nil }
        if size == 0 { return [:] }
        var names = [UInt8](repeating: 0, count: size)
        let got = names.withUnsafeMutableBytes { listxattr(path, $0.baseAddress!.assumingMemoryBound(to: CChar.self), size, XATTR_NOFOLLOW) }
        guard got >= 0 else { return nil }
        var out: [String: Data] = [:]
        for raw in names.prefix(got).split(separator: 0) {
            let name = String(decoding: raw, as: UTF8.self)
            if volatile.contains(name) { continue }
            // 下载来的文件带的隔离标记，复制时系统会改写里面的编号，只看它还在不在
            if name == "com.apple.quarantine" { out[name] = Data(); continue }
            let length = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
            guard length >= 0 else { return nil }
            var value = Data(count: length)
            let read = value.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, length, 0, XATTR_NOFOLLOW) }
            guard read == length else { return nil }
            out[name] = value
        }
        return out
    }

    private static func sameFile(_ a: String, _ b: String, _ buffers: Buffers, _ control: MoveControl, _ read: (Int64) -> Void) -> Bool {
        let x = open(a, O_RDONLY | O_NOFOLLOW | O_CLOEXEC), y = open(b, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        defer { if x >= 0 { close(x) }; if y >= 0 { close(y) } }
        guard x >= 0, y >= 0, forget(y), fcntl(y, F_NOCACHE, 1) == 0 else { return false }
        _ = fcntl(x, F_NOCACHE, 1)   // 免得把别的程序的缓存都挤掉
        while !control.isCancelled {
            let n = fill(x, buffers.a), m = fill(y, buffers.b)
            guard n >= 0, n == m else { return false }
            if n == 0 { return true }
            guard memcmp(buffers.a, buffers.b, n) == 0 else { return false }
            read(Int64(n))
        }
        return false
    }

    /// 刚写完的内容还在内存里，F_NOCACHE 碰到现成的缓存仍会直接用，所以先把缓存丢掉，读到的才是盘上的
    static func forget(_ fd: Int32) -> Bool {
        var st = stat()
        guard fstat(fd, &st) == 0 else { return false }
        guard st.st_size > 0 else { return true }
        guard let map = mmap(nil, Int(st.st_size), PROT_READ, MAP_SHARED, fd, 0), map != MAP_FAILED else { return false }
        defer { munmap(map, Int(st.st_size)) }
        return msync(map, Int(st.st_size), MS_INVALIDATE) == 0
    }

    private static func fill(_ fd: Int32, _ buffer: UnsafeMutableRawPointer) -> Int {
        var done = 0
        while done < chunk {
            let n = read(fd, buffer + done, chunk - done)
            if n < 0 { return -1 }
            if n == 0 { break }
            done += n
        }
        return done
    }

    private final class Buffers {
        let a: UnsafeMutableRawPointer, b: UnsafeMutableRawPointer
        init?(_ size: Int) {
            var x: UnsafeMutableRawPointer?, y: UnsafeMutableRawPointer?
            guard posix_memalign(&x, 16384, size) == 0, posix_memalign(&y, 16384, size) == 0, let x, let y else { return nil }
            a = x; b = y
        }
        deinit { free(a); free(b) }
    }

    private final class State: @unchecked Sendable {
        private let lock = NSLock(), count: Int
        private var index = 0, failed = false, bytes: Int64 = 0
        init(count: Int) { self.count = count }
        func next() -> Int? { lock.withLock { guard !failed, index < count else { return nil }; index += 1; return index - 1 } }
        func fail() { lock.withLock { failed = true } }
        func add(_ n: Int64) -> Int64 { lock.withLock { bytes += n; return bytes } }
        var ok: Bool { lock.withLock { !failed && index == count } }
    }
}

/// 删掉一整棵树，只读文件夹里的、上了锁的也能删干净。不跟随链接，不进别的盘。
enum TreeRemover {
    static func remove(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return errno == ENOENT }
        return remove(path, st, st.st_dev, top: true)
    }

    /// - Parameter top: 最外层那个。它的上级文件夹不归这里管，权限不能动
    private static func remove(_ path: String, _ st: stat, _ device: dev_t, top: Bool = false) -> Bool {
        guard st.st_dev == device else { return false }
        guard FileKind(st.st_mode) == .directory else {
            if unlink(path) == 0 { return true }
            if !top { loosen((path as NSString).deletingLastPathComponent) }
            loosen(path)
            return unlink(path) == 0
        }
        if st.st_mode & 0o700 != 0o700 || st.st_flags != 0 { loosen(path) }
        var clean = true
        for child in Links.children(path) {
            let inner = path + "/" + child.name
            var s = stat()
            if lstat(inner, &s) != 0 || !remove(inner, s, device) { clean = false }
        }
        guard clean else { return false }
        if rmdir(path) == 0 { return true }
        loosen(path)
        return rmdir(path) == 0
    }

    private static func loosen(_ path: String) {
        guard let kind = FileKind.of(path) else { return }
        lchflags(path, 0)
        if let empty = acl_init(1) {
            acl_set_link_np(path, ACL_TYPE_EXTENDED, empty)
            acl_free(UnsafeMutableRawPointer(empty))
        }
        if kind == .directory { chmod(path, 0o700) }
    }
}
