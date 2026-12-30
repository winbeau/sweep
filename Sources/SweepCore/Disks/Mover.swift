import Foundation

extension MoveError {
    static let cancelled = MoveError("已取消")
}

public struct MoveProgress: Sendable, Equatable {
    public enum Phase: Sendable { case checking, copying, comparing, finishing }
    public let phase: Phase
    public let done: Int64
    public let total: Int64

    public init(_ phase: Phase, done: Int64 = 0, total: Int64 = 0) { self.phase = phase; self.done = done; self.total = total }
}

/// 取消一次搬动。换链接之前随时可以停，之后会先做完。
public final class MoveControl: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    public init() {}

    public var isCancelled: Bool { lock.withLock { cancelled } }

    public func cancel() {
        lock.withLock { cancelled = true; if let process, process.isRunning { process.terminate() } }
    }

    /// 已经取消就不启动
    fileprivate func start(_ p: Process) -> Bool {
        lock.withLock {
            guard !cancelled, (try? p.run()) != nil else { return false }
            process = p
            return true
        }
    }
}

/// 搬动时用到的外部能力，测试时可以换掉其中一样
struct MoveTools: Sendable {
    /// 返回失败原因；每复制完一个文件回调一次它的相对路径
    var copy: @Sendable (_ from: String, _ to: String, _ control: MoveControl, _ copied: @escaping (String) -> Void) -> String? = MoveTools.cp
    var openFiles: @Sendable () -> OpenFiles? = { OpenFiles.read(.live) }
    var usage: @Sendable () -> Usage = { Usage.now() }
    var link: @Sendable (_ target: String, _ path: String) -> Bool = { symlink($0, $1) == 0 }
    var free: @Sendable (String) -> Int64 = { MountedVolume.free(at: $0) }

    static let live = MoveTools()

    /// cp -a 会保留权限、时间、扩展属性、链接和稀疏文件的空洞
    @Sendable private static func cp(_ from: String, _ to: String, _ control: MoveControl, _ copied: @escaping (String) -> Void) -> String? {
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/cp")
        p.arguments = ["-a", "-v", from, to]
        p.environment = ["LC_ALL": "C"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        guard control.start(p) else { return control.isCancelled ? MoveError.cancelled.reason : "无法开始复制" }
        let errors = Later { err.fileHandleForReading.readDataToEndOfFile() }
        let middle = " -> " + to
        var rest = Data()
        while case let data = out.fileHandleForReading.availableData, !data.isEmpty {
            rest += data
            guard let end = rest.lastIndex(of: 10) else { continue }
            for line in String(decoding: rest[...end], as: UTF8.self).split(separator: "\n") {
                guard line.hasPrefix(from), let cut = line.range(of: middle) else { continue }
                copied(String(line[..<cut.lowerBound].dropFirst(from.count).drop { $0 == "/" }))
            }
            rest = Data(rest[rest.index(after: end)...])
        }
        let lines = String(decoding: errors.value, as: UTF8.self).split(separator: "\n")
        p.waitUntilExit()
        if control.isCancelled { return MoveError.cancelled.reason }
        let real = lines.filter { !$0.hasSuffix("is a socket (not copied).") && !$0.hasSuffix("is a socket (not copied)") }
        if real.isEmpty { return p.terminationStatus == 0 || !lines.isEmpty && p.terminationReason == .exit ? nil : "复制中断" }
        let text = real.joined(separator: "\n")
        for (sign, reason) in [("No space left", "硬盘空间不够"), ("Permission denied", "有读不了的文件"), ("not permitted", "有读不了的文件"),
                               ("Input/output error", "硬盘读写出错"), ("not configured", "硬盘断开了")] where text.contains(sign) { return reason }
        return "复制出错"
    }
}

/// 动手之前写下的记录。中途崩溃或拔盘，下次靠它认出做到哪一步。
struct MoveJournal: Codable, Equatable {
    enum Direction: String, Codable { case out, back }
    enum Step: String, Codable {
        /// 正在复制和比对，原件没动
        case copying
        /// 比对通过，正在换链接
        case swapping
        /// 换好了，正在删原件
        case removing
        /// 退回去了，还要清掉硬盘上的那一份
        case undone
    }

    let id: String
    let direction: Direction
    let item: MovedItem
    /// 动手时卷挂在哪，链接里写的是它
    let mount: String
    /// 要搬的那一份的编号，用来确认还是它
    let inode: UInt64
    var copyInode: UInt64 = 0
    /// 复制好的东西分几处放进目的地，相对路径。目的地原来没有时就是整个一处
    var places: [String] = []
    var step = Step.copying

    var path: String { item.path }
    private var folder: String { (path as NSString).deletingLastPathComponent }
    func content(_ mount: String) -> String { mount + "/" + item.inside }

    /// 复制时先用自己的名字，全部对上了才改成正式的，半成品不会被当成完整的
    func staging(_ mount: String) -> String {
        (direction == .out ? (content(mount) as NSString).deletingLastPathComponent : folder) + "/.sweep-\(id)-new"
    }
    /// 原位置上的东西换下来时叫这个
    var aside: String { folder + "/.sweep-\(id)-old" }
    /// 重新搬走时，硬盘上原来那份先改成这个名字
    func older(_ mount: String) -> String { (content(mount) as NSString).deletingLastPathComponent + "/.sweep-\(id)-older" }

    // MARK: 存取

    static var directory: String { Paths.support + "/moves" }
    private var file: String { Self.directory + "/\(id).json" }

    func save() throws { try Durable.write(JSONEncoder().encode(self), to: file) }
    func drop() { unlink(file) }

    static func all() -> [MoveJournal] {
        Links.children(directory).filter { $0.name.hasSuffix(".json") }.compactMap {
            FileManager.default.contents(atPath: directory + "/" + $0.name).flatMap { try? JSONDecoder().decode(MoveJournal.self, from: $0) }
        }
    }
}

/// 把家目录里的一项搬到外置硬盘，原位置留软链接；或者搬回来。
/// 会阻塞很久，放到后台线程调用。任何一步不对，原件都留在原处。
public enum Mover {
    /// 一次只做一件：恢复时会清理没做完的，不能和正在做的撞上。
    /// 应用和命令行可能同时开着，所以除了本进程的锁，还要一把跨进程的文件锁
    private static let local = NSLock()
    static var lockFile: String { Paths.support + "/moves.lock" }

    private static func exclusively<T>(_ work: () -> T) -> T {
        local.withLock {
            try? FileManager.default.createDirectory(atPath: Paths.support, withIntermediateDirectories: true)
            let fd = open(lockFile, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            defer { if fd >= 0 { close(fd) } }   // 关掉就放开了，进程中途退出也一样
            if fd >= 0 { flock(fd, LOCK_EX) }
            return work()
        }
    }

    /// 原位置所在的盘至少留出这么多
    static let reserve: Int64 = 2_000_000_000

    public static func moveOut(_ path: String, to volume: DiskVolume, control: MoveControl = MoveControl(),
                               progress: @escaping @Sendable (MoveProgress) -> Void = { _ in }) -> Result<MovedItem, Error> {
        moveOut(path, to: volume, control: control, tools: .live, progress: progress)
    }

    public static func moveBack(_ item: MovedItem, control: MoveControl = MoveControl(),
                                progress: @escaping @Sendable (MoveProgress) -> Void = { _ in }) -> Result<Void, Error> {
        moveBack(item, control: control, tools: .live, progress: progress)
    }

    public static func reason(_ error: Error) -> String { (error as? MoveError)?.reason ?? "写入出错" }
    public static func isCancelled(_ error: Error) -> Bool { error as? MoveError == .cancelled }

    // MARK: 搬走

    static func moveOut(_ path: String, to volume: DiskVolume, control: MoveControl, tools: MoveTools,
                        progress: @escaping @Sendable (MoveProgress) -> Void = { _ in }) -> Result<MovedItem, Error> {
        exclusively { Result { try out(path, volume, control, tools, progress) } }
    }

    private static func out(_ path: String, _ volume: DiskVolume, _ control: MoveControl, _ tools: MoveTools,
                            _ progress: @escaping @Sendable (MoveProgress) -> Void) throws -> MovedItem {
        progress(MoveProgress(.checking))
        if let refusal = MoveGuard.load().refusal(path) { throw MoveError(refusal) }
        if let problem = volume.moveProblem { throw MoveError(problem) }
        guard let home = MoveGuard.relative(path), let mount = volume.mountPoint, let uuid = volume.uuid else { throw MoveError("硬盘未连接") }
        try requireVolume(mount, uuid)
        let inside = "Mac/" + home, content = mount + "/" + inside
        try requireIdle([path], tools)
        let before = try TreeSnapshot.take(path, control)
        let linked = before.links(into: content), wanted = before.removing(linked)
        // 以前搬走过，链接被应用换成了新的：以电脑上的为准，硬盘上那份换下来留着
        let replacing = FileKind.of(content) != nil && linked.isEmpty
        if replacing, !MovedItems.load().contains(where: { $0.home == home && $0.volume == uuid && $0.inside == inside }) { throw MoveError("硬盘上已有同名的内容") }
        guard linked.allSatisfy({ FileKind.of(content + "/" + $0) != nil }) else { throw MoveError("里面有失效的链接") }
        let places = replacing ? [""] : try Self.places(for: wanted, from: path, in: content)
        guard tools.free(mount) > before.space + before.space / 50 + 20_000_000 else { throw MoveError("硬盘空间不够") }

        let old = MovedItems.load()
        var item = MovedItem(home: home, volume: uuid, volumeName: volume.name, inside: inside, bytes: Sizing.bytesSync(path), date: .now)
        let parts = old.filter { $0.isPart(of: item) }.reduce(0) { $0 + $1.bytes }
        item = MovedItem(home: home, volume: uuid, volumeName: volume.name, inside: inside, bytes: item.bytes + parts, date: item.date)
        var journal = MoveJournal(id: UUID().uuidString, direction: .out, item: item, mount: mount, inode: before.nodes[""]?.inode ?? 0)
        try journal.save()
        let staging = journal.staging(mount), aside = journal.aside, copied: TreeSnapshot
        do {
            try makeFolders(for: content, under: mount)
            copied = try copy(path, staging, before, without: linked, volume: mount, control, tools, progress)
            progress(MoveProgress(.finishing))
            // 复制和比对要很久，动手前把开头查过的再查一遍
            try requireVolume(mount, uuid)
            try requireIdle([path], tools)
            guard try TreeSnapshot.take(path).isUnchanged(since: before) else { throw MoveError("复制之后原件又变过") }
            if !replacing { guard try Self.places(for: wanted, from: path, in: content) == places else { throw MoveError("硬盘上的内容变过") } }
            if let refusal = MoveGuard.load().refusal(path) { throw MoveError(refusal) }
            if control.isCancelled { throw MoveError.cancelled }
            journal.places = places
            journal.step = .swapping
            try journal.save()
        } catch {
            // 盘已经不在的话留着记录，接上之后再清
            if isMounted(mount, uuid), TreeRemover.remove(staging) { prune(content, mount); journal.drop() }
            throw error
        }

        /// 退回到什么都没发生的样子：先放回原件，再清掉硬盘上的那一份
        func undo(_ reason: String) -> MoveError {
            if FileKind.of(aside) != nil {
                if FileKind.of(path) == .link, Links.leads(path, to: content) { unlink(path) }
                guard renamex_np(aside, path, UInt32(RENAME_EXCL)) == 0 else {
                    return MoveError("\(reason)，原件在同一文件夹的 \((aside as NSString).lastPathComponent)")
                }
            }
            journal.step = .undone
            try? journal.save()
            // 换上链接的那一瞬间可能有程序写进了硬盘上的那份，变过就不删
            if isMounted(mount, uuid), withdraw(journal, mount, isOurs: { rel in
                (try? TreeSnapshot.take(TreeSnapshot.path(content, rel)))?.isUnchanged(since: copied.part(rel), renamed: true) == true
            }), putBack(journal, mount) { journal.drop() }
            return MoveError(reason)
        }
        if replacing, renamex_np(content, journal.older(mount), UInt32(RENAME_EXCL)) != 0 { throw undo("硬盘上的旧版本不能改名") }
        for rel in places where renamex_np(TreeSnapshot.path(staging, rel), TreeSnapshot.path(content, rel), UInt32(RENAME_EXCL)) != 0 {
            throw undo("放不进硬盘上的位置")
        }
        guard Durable.flushVolume(at: mount) else { throw undo("硬盘没有确认写入") }
        guard renamex_np(path, aside, UInt32(RENAME_EXCL)) == 0 else { throw undo("原件不能改名") }
        guard tools.link(content, path), Links.leads(path, to: content), sameFile(path, content) else { throw undo("不能建立链接") }
        // 改名之前就打开着文件的程序，改名后还能继续往原件里写
        do { try requireIdle([aside, path], tools) } catch { throw undo(reason(error)) }
        guard let now = try? TreeSnapshot.take(aside), now.isUnchanged(since: before, renamed: true) else { throw undo("复制之后原件又变过") }
        guard isMounted(mount, uuid), Durable.flush((path as NSString).deletingLastPathComponent) else { throw undo("硬盘断开了") }
        do { try MovedItems.add(item) } catch { throw undo("不能写入记录") }
        journal.step = .removing
        do { try journal.save() } catch { try? MovedItems.update { $0 = old }; throw undo("不能写入记录") }
        // 没删干净的留着记录，下次启动接着删
        if TreeRemover.remove(aside), TreeRemover.remove(staging), archive(journal, mount) { journal.drop() }
        return item
    }

    /// 没搬成：硬盘上换下来的那份放回去
    private static func putBack(_ journal: MoveJournal, _ mount: String) -> Bool {
        let older = journal.older(mount)
        return FileKind.of(older) == nil || renamex_np(older, journal.content(mount), UInt32(RENAME_EXCL)) == 0
    }

    /// 搬成了：换下来的那份收进「旧版本」，不删，由用户自己决定
    private static func archive(_ journal: MoveJournal, _ mount: String) -> Bool {
        let older = journal.older(mount)
        guard FileKind.of(older) != nil else { return true }
        let day = Date().formatted(.iso8601.year().month().day()), kept = mount + "/" + olderFolder + "/\(day)-\(journal.id.prefix(8))/" + journal.item.home
        return (try? makeFolders(for: kept, under: mount)) != nil && renamex_np(older, kept, UInt32(RENAME_EXCL)) == 0
    }
    static let olderFolder = "Mac-旧版本"

    /// 复制好的东西该放进目的地的哪几处。两边都是文件夹就进去逐个看，同名又不一样的不能动。
    private static func places(for wanted: TreeSnapshot, from path: String, in content: String) throws -> [String] {
        var children: [String: [String]] = [:]
        for rel in wanted.nodes.keys where !rel.isEmpty { children[(rel as NSString).deletingLastPathComponent, default: []].append(rel) }
        var out: [String] = [], stack = [""]
        while let rel = stack.popLast() {
            let there = TreeSnapshot.path(content, rel)
            guard let kind = FileKind.of(there) else { out.append(rel); continue }
            if kind == .directory, wanted.nodes[rel]?.kind == .directory { stack += children[rel] ?? []; continue }
            guard matches(TreeSnapshot.path(path, rel), there) else { throw MoveError("硬盘上已有同名但不同的内容") }
        }
        return out.sorted()
    }

    /// 把放进目的地的几处撤掉，连同暂存的那份。只删确认是我们放的，全部撤干净返回 true
    private static func withdraw(_ journal: MoveJournal, _ mount: String, isOurs: (String) -> Bool) -> Bool {
        let staging = journal.staging(mount), content = journal.content(mount)
        var clean = true
        for rel in journal.places where FileKind.of(TreeSnapshot.path(staging, rel)) == nil {
            let placed = TreeSnapshot.path(content, rel)
            if FileKind.of(placed) != nil, !isOurs(rel) || !TreeRemover.remove(placed) { clean = false }
        }
        if !TreeRemover.remove(staging) { clean = false }
        prune(content, mount)
        return clean
    }

    // MARK: 搬回

    static func moveBack(_ item: MovedItem, control: MoveControl, tools: MoveTools,
                         progress: @escaping @Sendable (MoveProgress) -> Void = { _ in }) -> Result<Void, Error> {
        exclusively { Result { try back(item, control, tools, progress) } }
    }

    private static func back(_ item: MovedItem, _ control: MoveControl, _ tools: MoveTools,
                             _ progress: @escaping @Sendable (MoveProgress) -> Void) throws {
        progress(MoveProgress(.checking))
        guard let volume = MountedVolume.mounted(uuid: item.volume) else { throw MoveError("硬盘未连接") }
        let mount = volume.mountPoint, content = mount + "/" + item.inside, path = item.path
        guard !volume.readOnly else { throw MoveError("硬盘是只读的") }
        guard MoveGuard.relative(path) != nil, !item.inside.split(separator: "/").contains("..") else { throw MoveError("记录里的位置不对") }
        guard let kind = FileKind.of(content), kind == .file || kind == .directory, MountedVolume.containing(content) == volume
        else { throw MoveError("硬盘上的内容不见了") }
        if Links.parentLink(path) != nil { throw MoveError("上层文件夹是链接") }
        /// 原位置只能是空的，或者是我们留下的链接；卷换了挂载位置时，旧链接指向的地方是空的
        func isOurs() -> Bool {
            switch FileKind.of(path) {
            case nil: return true
            case .link: return Links.leads(path, to: content) || Links.resolve(path) == nil && Links.target(path)?.hasSuffix("/" + item.inside) == true
            default: return false
            }
        }
        guard isOurs() else { throw MoveError("原位置已有别的内容") }
        try requireIdle([content, path], tools)
        let before = try TreeSnapshot.take(content, control)
        guard tools.free(Paths.home) > before.space + before.space / 50 + reserve else { throw MoveError("电脑空间不够") }

        var journal = MoveJournal(id: UUID().uuidString, direction: .back, item: item, mount: mount, inode: before.nodes[""]?.inode ?? 0)
        try journal.save()
        let staging = journal.staging(mount), aside = journal.aside
        do {
            try makeFolders(for: path, under: Paths.home)
            _ = try copy(content, staging, before, volume: Paths.home, control, tools, progress)
            progress(MoveProgress(.finishing))
            try requireVolume(mount, item.volume)
            try requireIdle([content, path], tools)
            guard try TreeSnapshot.take(content).isUnchanged(since: before) else { throw MoveError("复制之后内容又变过") }
            guard isOurs() else { throw MoveError("原位置已有别的内容") }
            if control.isCancelled { throw MoveError.cancelled }
            var st = stat()
            guard lstat(staging, &st) == 0 else { throw MoveError("复制出来的内容不见了") }
            journal.copyInode = st.st_ino
            journal.step = .swapping
            try journal.save()
        } catch {
            if TreeRemover.remove(staging) { journal.drop() }
            throw error
        }

        func undo(_ reason: String) -> MoveError {
            if FileKind.of(staging) == nil, renamex_np(path, staging, UInt32(RENAME_EXCL)) != 0 { return MoveError(reason) }
            if FileKind.of(aside) == .link, renamex_np(aside, path, UInt32(RENAME_EXCL)) != 0 { return MoveError(reason) }
            if TreeRemover.remove(staging) { journal.drop() }
            return MoveError(reason)
        }
        if FileKind.of(path) == .link {
            guard renamex_np(path, aside, UInt32(RENAME_EXCL)) == 0 else { throw undo("原位置的链接不能改名") }
        }
        guard renamex_np(staging, path, UInt32(RENAME_EXCL)) == 0 else { throw undo("原位置已有别的内容") }
        do { try requireIdle([content, path], tools) } catch { throw undo(reason(error)) }
        guard let now = try? TreeSnapshot.take(content), now.isUnchanged(since: before) else { throw undo("复制之后内容又变过") }
        guard Durable.flushVolume(at: Paths.home) else { throw undo("电脑没有确认写入") }
        do { try MovedItems.remove(home: item.home) } catch { throw undo("不能写入记录") }
        journal.step = .removing
        do { try journal.save() } catch { try? MovedItems.add(item); throw undo("不能写入记录") }
        unlink(aside)
        if TreeRemover.remove(content) { prune(content, mount); journal.drop() }
    }

    // MARK: 共用的步骤

    /// 复制，写到盘上，再从盘上读出来逐个比对。返回复制出来的样子
    private static func copy(_ from: String, _ staging: String, _ before: TreeSnapshot, without linked: [String] = [], volume: String,
                             _ control: MoveControl, _ tools: MoveTools,
                             _ progress: @escaping @Sendable (MoveProgress) -> Void) throws -> TreeSnapshot {
        let meter = CopyMeter(before, free: { MountedVolume.free(at: volume) }) { progress(MoveProgress(.copying, done: $0, total: before.bytes)) }
        let problem = tools.copy(from, staging, control) { meter.copied($0) }
        meter.stop()
        if let problem { throw problem == MoveError.cancelled.reason ? .cancelled : MoveError(problem) }
        for rel in linked { try dropLink(staging, rel, before) }
        let wanted = before.removing(linked)
        progress(MoveProgress(.comparing, total: before.bytes))
        guard Durable.flushVolume(at: volume), Durable.flush(staging) else { throw MoveError("硬盘没有确认写入") }
        let copy = try TreeSnapshot.take(staging, control)
        guard wanted.looksLike(copy),
              try ContentCheck.same(from, staging, wanted, control, { progress(MoveProgress(.comparing, done: $0, total: before.bytes)) })
        else { throw MoveError("复制的内容和原件不一致") }
        return copy
    }

    /// 从暂存的那份里去掉已经搬过的链接，不改动所在文件夹的权限和时间
    private static func dropLink(_ staging: String, _ rel: String, _ before: TreeSnapshot) throws {
        let link = staging + "/" + rel, parent = (rel as NSString).deletingLastPathComponent
        let folder = TreeSnapshot.path(staging, parent)
        guard FileKind.of(link) == .link, let node = before.nodes[parent] else { throw MoveError("复制的内容和原件不一致") }
        chmod(folder, node.mode | 0o700)
        let gone = unlink(link) == 0
        chmod(folder, node.mode)
        utimensat(AT_FDCWD, folder, [node.modified, node.modified], AT_SYMLINK_NOFOLLOW)
        if !gone { throw MoveError("复制的内容和原件不一致") }
    }

    private static func isMounted(_ mount: String, _ uuid: String) -> Bool {
        guard let now = MountedVolume.containing(mount) else { return false }
        return now.mountPoint == mount && now.uuid == uuid
    }

    private static func requireVolume(_ mount: String, _ uuid: String) throws {
        guard isMounted(mount, uuid), let now = MountedVolume.containing(mount) else { throw MoveError("硬盘未连接") }
        guard ["apfs", "hfs"].contains(now.fileSystem) else { throw MoveError("这种格式不能保存链接和权限，先格式化成 APFS") }
        guard !now.readOnly else { throw MoveError("硬盘是只读的") }
        guard MountedVolume.containing(Paths.home)?.uuid != uuid else { throw MoveError("这就是电脑自己的硬盘") }
    }

    /// 有程序打开着里面的文件、停在里面、或者就是从里面启动的，都不能动
    private static func requireIdle(_ paths: [String], _ tools: MoveTools) throws {
        guard let files = tools.openFiles() else { throw MoveError("查不到有没有程序在用") }
        let usage = tools.usage()
        if let name = files.programs(in: paths).first ?? paths.lazy.compactMap(usage.program).first { throw MoveError("\(name)正在使用，退出后再试") }
        for path in paths {
            if let rel = MoveGuard.relative(path), let app = AppData.running(rel, usage) { throw MoveError("\(app)正在运行，退出后再试") }
        }
        // 数据库开着的时候旁边会有这个文件
        if paths.contains(where: { FileKind.of($0) == .file && FileKind.of($0 + "-wal") != nil }) { throw MoveError("数据库正在使用") }
    }

    /// 逐级建文件夹。已有的必须是真的文件夹，不能顺着链接写到别处去
    private static func makeFolders(for path: String, under root: String) throws {
        var cur = root
        for part in path.dropFirst(root.count + 1).split(separator: "/").dropLast() {
            cur += "/" + part
            if FileKind.of(cur) == nil, mkdir(cur, 0o755) != 0 { throw MoveError("不能建立文件夹") }
            guard FileKind.of(cur) == .directory else { throw MoveError("要放的位置被占用") }
        }
    }

    /// 去掉搬空之后剩下的空文件夹，最外面那层留着。rmdir 只删得掉空的
    private static func prune(_ path: String, _ mount: String) {
        var dir = (path as NSString).deletingLastPathComponent
        while dir.hasPrefix(mount + "/"), dir.dropFirst(mount.count + 1).contains("/"), rmdir(dir) == 0 {
            dir = (dir as NSString).deletingLastPathComponent
        }
    }

    private static func sameFile(_ a: String, _ b: String) -> Bool {
        var x = stat(), y = stat()
        return stat(a, &x) == 0 && stat(b, &y) == 0 && x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }

    // MARK: 恢复

    /// 收拾上次没做完的。启动时和硬盘接上时调用。返回要告诉用户的话。
    @discardableResult
    public static func recover() -> [String] {
        exclusively { MoveJournal.all().compactMap(recover) }
    }

    private static func recover(_ journal: MoveJournal) -> String? {
        let mounted = MountedVolume.mounted(uuid: journal.item.volume).flatMap { $0.readOnly ? nil : $0.mountPoint }
        return journal.direction == .out ? recoverOut(journal, mounted) : recoverBack(journal, mounted)
    }

    private static func recoverOut(_ start: MoveJournal, _ mount: String?) -> String? {
        var journal = start
        let path = journal.path, aside = journal.aside, name = journal.item.name
        /// 原件已经在原处，清掉硬盘上的那一份。硬盘没接就留着记录等下次
        func clear() -> String? {
            if journal.step != .undone { journal.step = .undone; try? journal.save() }
            guard let mount else { return nil }
            let clean = withdraw(journal, mount) { matches(TreeSnapshot.path(path, $0), TreeSnapshot.path(journal.content(mount), $0)) }
            guard putBack(journal, mount) || archive(journal, mount) else { return nil }
            journal.drop()
            return clean ? nil : "「\(name)」没有搬走，硬盘上另有一份内容不同的，请自己查看"
        }
        func restore() -> String? {
            if FileKind.of(path) == .link { unlink(path) }
            guard renamex_np(aside, path, UInt32(RENAME_EXCL)) == 0 else { return stuck }
            _ = clear()
            return "「\(name)」没搬完，已放回原位置"
        }
        var stuck: String { "「\(name)」没搬完，原件在同一文件夹的 \((aside as NSString).lastPathComponent)" }
        let linked = FileKind.of(path) == .link && Links.leads(path, to: journal.content(journal.mount))

        switch journal.step {
        case .copying:
            // 复制中的那份没人用过，直接清掉
            guard let mount else { return nil }
            if TreeRemover.remove(journal.staging(mount)) { prune(journal.content(mount), mount); journal.drop() }
            return nil
        case .undone:
            return FileKind.of(aside) == nil ? clear() : FileKind.of(path) == nil || linked ? restore() : stuck
        case .swapping:
            guard FileKind.of(aside) != nil else {
                guard inode(path) == journal.inode else { return stuck }
                return clear()
            }
            if FileKind.of(path) == nil { return restore() }
            guard linked else { return stuck }
            // 链接已经换上，用户可能已经照着用了一阵。只有两边一样才能删原件；硬盘不在就把原件放回来先用着
            guard let mount, mount == journal.mount, FileKind.of(journal.content(mount)) != nil else { return restore() }
            guard covers(journal.content(mount), aside) else { return "「\(name)」两边的内容不一样，都留着，原件在同一文件夹的 \((aside as NSString).lastPathComponent)" }
            guard (try? MovedItems.add(journal.item)) != nil else { return nil }
            journal.step = .removing
            guard (try? journal.save()) != nil else { return nil }
            fallthrough
        case .removing:
            guard let mount else { return nil }   // 看得见硬盘上那份，才能接着删原件
            guard FileKind.of(aside) == nil || FileKind.of(journal.content(mount)) != nil else { return stuck }
            if TreeRemover.remove(aside), TreeRemover.remove(journal.staging(mount)), archive(journal, mount) { journal.drop(); return nil }
            return "「\(name)」已搬走，原件没有删干净"
        }
    }

    private static func recoverBack(_ start: MoveJournal, _ mount: String?) -> String? {
        var journal = start
        let path = journal.path, aside = journal.aside, name = journal.item.name, staging = journal.staging(journal.mount)
        switch journal.step {
        case .copying, .undone:
            if TreeRemover.remove(staging) { journal.drop() }
            return nil
        case .swapping:
            if FileKind.of(staging) != nil {   // 还没换上，把链接放回去
                if FileKind.of(aside) == .link, renamex_np(aside, path, UInt32(RENAME_EXCL)) != 0 { return "「\(name)」没搬回，原位置已有别的内容" }
                if TreeRemover.remove(staging) { journal.drop() }
                return "「\(name)」没搬回，内容还在硬盘上"
            }
            guard inode(path) == journal.copyInode else { return "「\(name)」没搬回，内容还在硬盘上" }
            guard let mount else { return nil }
            let content = journal.content(mount)
            // 换上之后可能已经改过；和硬盘上的不一样，就两边都留着
            let same = FileKind.of(content) != nil && matches(path, content)
            try? MovedItems.remove(home: journal.item.home)
            unlink(aside)
            guard same else { journal.drop(); return "「\(name)」已搬回，硬盘上的那份没有删" }
            journal.step = .removing
            guard (try? journal.save()) != nil else { return nil }
            fallthrough
        case .removing:
            guard let mount else { return nil }
            guard let kind = FileKind.of(path), kind != .link else { return "「\(name)」不在原位置了，硬盘上的那份没有删" }
            if FileKind.of(aside) == .link { unlink(aside) }
            if TreeRemover.remove(journal.content(mount)) { prune(journal.content(mount), mount); journal.drop(); return nil }
            return "「\(name)」已搬回，硬盘上的那份没有删干净"
        }
    }

    private static func inode(_ path: String) -> UInt64? {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_ino : nil
    }

    /// 原件里的每一样，硬盘上都有一模一样的。硬盘上可以更多，以前搬过去的不用再比
    private static func covers(_ content: String, _ original: String) -> Bool {
        guard let all = try? TreeSnapshot.take(original), let there = try? TreeSnapshot.take(content) else { return false }
        let linked = all.links(into: content), wanted = all.removing(linked)
        guard linked.allSatisfy({ there.nodes[$0] != nil }),
              wanted.nodes.allSatisfy({ rel, node in there.nodes[rel].map { node.kind == .directory ? $0.kind == .directory : node.looksLike($0) } ?? false })
        else { return false }
        let folders = wanted.nodes.filter { $1.kind == .directory }.map(\.key)
        return (try? ContentCheck.same(original, content, wanted.removing(folders), MoveControl()) { _ in }) ?? false
    }

    /// 完整比对两份内容，不依赖之前的记录
    private static func matches(_ a: String, _ b: String) -> Bool {
        guard let x = try? TreeSnapshot.take(a), let y = try? TreeSnapshot.take(b), x.looksLike(y) else { return false }
        return (try? ContentCheck.same(a, b, x, MoveControl()) { _ in }) ?? false
    }
}

/// 复制到哪了。cp 每复制完一个文件报一次；碰上很大的单个文件，看硬盘少了多少空间。
private final class CopyMeter: @unchecked Sendable {
    private let lock = NSLock()
    private let sizes: [String: Int64], largest: Int64, total: Int64
    private let free: () -> Int64, report: (Int64) -> Void
    private let start: Int64
    private var done: Int64 = 0
    private var shown: Int64 = 0
    private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))

    init(_ tree: TreeSnapshot, free: @escaping () -> Int64, report: @escaping (Int64) -> Void) {
        sizes = tree.nodes.filter { $1.kind == .file }.mapValues(\.size)
        largest = sizes.values.max() ?? 0
        total = tree.bytes
        self.free = free; self.report = report
        start = free()
        timer.schedule(deadline: .now(), repeating: .milliseconds(300))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
    }

    func copied(_ rel: String) { lock.withLock { done += sizes[rel] ?? 0 } }

    private func tick() {
        let taken = start - free()
        let now = lock.withLock { () -> Int64 in
            // 别的程序也可能在写这块盘，最多只多算一个文件
            shown = max(shown, min(total, max(done, min(taken, done + largest))))
            return shown
        }
        report(now)
    }

    func stop() { timer.cancel() }
}
