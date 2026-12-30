import Foundation

/// 已经搬到外置硬盘、原位置留了链接的一项
public struct MovedItem: Codable, Identifiable, Hashable, Sendable {
    /// 原位置，相对家目录
    public let home: String
    /// 卷的编号。挂载位置和设备标识都会变，只有它不变
    public let volume: String
    public let volumeName: String
    /// 在卷里的位置
    public let inside: String
    public let bytes: Int64
    public let date: Date

    public init(home: String, volume: String, volumeName: String, inside: String, bytes: Int64, date: Date) {
        self.home = home; self.volume = volume; self.volumeName = volumeName
        self.inside = inside; self.bytes = bytes; self.date = date
    }

    public var id: String { home }
    public var path: String { Paths.home + "/" + home }
    public var name: String { (home as NSString).lastPathComponent }

    func isPart(of whole: MovedItem) -> Bool {
        home.hasPrefix(whole.home + "/") && volume == whole.volume && inside == whole.inside + home.dropFirst(whole.home.count)
    }
}

public enum MovedState: Hashable, Sendable {
    case linked
    /// 硬盘没接
    case offline
    /// 链接被换成了真的文件夹，多半是应用更新时重建的。硬盘上那份还在，可以重新搬走
    case replaced
    /// 链接或内容有问题，附上原因
    case broken(String)
}

/// 已搬走项目的记录，存在链接数据库里。会读写磁盘，放到后台线程调用。
public enum MovedItems {
    public static func load() -> [MovedItem] { (try? LinkStore.read()) ?? [] }

    /// 记录存在但读不出来。这时不知道哪些东西在硬盘上，不能格式化
    public static var isUnreadable: Bool { (try? LinkStore.read()) == nil }

    static func update(_ change: (inout [MovedItem]) -> Void) throws { try LinkStore.update(change) }

    /// 里面以前单独搬过的，已经并进这一项，不再单独记
    static func add(_ item: MovedItem) throws { try update { $0.removeAll { $0.home == item.home || $0.isPart(of: item) }; $0.append(item) } }
    static func remove(home: String) throws { try update { $0.removeAll { $0.home == home } } }

    public static func state(of item: MovedItem) -> MovedState {
        guard let volume = MountedVolume.mounted(uuid: item.volume) else { return .offline }
        let content = volume.mountPoint + "/" + item.inside
        guard FileKind.of(content) != nil else { return .broken("硬盘上的内容不见了") }
        switch FileKind.of(item.path) {
        case nil: return .broken("原位置的链接不见了")
        case .link: return Links.leads(item.path, to: content) ? .linked : .broken("链接指向别处")
        default: return .replaced
        }
    }

    // MARK: 认领手工搬过的

    /// 把已有的链接记进来。只收确实指向外置卷、而且内容还在的，其余说明原因。
    /// - Parameter paths: 家目录里的路径，可以写成 ~/…
    @discardableResult
    public static func claim(_ paths: [String], volumes: [DiskVolume]) throws -> (added: [MovedItem], refused: [(path: String, reason: String)]) {
        var added: [MovedItem] = [], refused: [(String, String)] = []
        for raw in paths {
            switch check(Paths.expand(raw), volumes, measured: true) {
            case .success(let item): added.append(item)
            case .failure(let why): refused.append((raw, why.reason))
            }
        }
        if !added.isEmpty {
            let homes = Set(added.map(\.home))
            try update { $0.removeAll { homes.contains($0.home) }; $0 += added }
        }
        return (added, refused)
    }

    /// 默认搬到哪个卷：以前搬得最多的那个；都没搬过就选剩余最多的。
    /// 挂在别处的卷（比如挂进微信目录里的）是给某个应用专用的，不能往里放。同一块盘上的卷剩余空间一样，光比空间会选错。
    public static func defaultVolume(_ all: [DiskVolume], moved: [MovedItem]) -> DiskVolume? {
        let counts = Dictionary(grouping: moved, by: \.volume).mapValues(\.count)
        return usable(all).max { (counts[$0.uuid ?? ""] ?? 0, $0.free ?? 0, $1.id) < (counts[$1.uuid ?? ""] ?? 0, $1.free ?? 0, $0.id) }
    }
    public static func usable(_ all: [DiskVolume]) -> [DiskVolume] {
        all.filter { $0.moveProblem == nil && $0.mountPoint?.hasPrefix("/Volumes/") == true }
    }

    /// 在别处（比如命令行脚本）已经搬回电脑的，把记录去掉。
    /// 原位置是真的文件、硬盘上那份也确实没了，两样都看到才算；硬盘没接时不下结论。
    public static func forgetReturned() {
        let gone = load().filter { item in
            guard let kind = FileKind.of(item.path), kind == .file || kind == .directory,
                  let mount = MountedVolume.mounted(uuid: item.volume)?.mountPoint else { return false }
            return FileKind.of(mount + "/" + item.inside) == nil
        }.map(\.home)
        if !gone.isEmpty { try? update { all in all.removeAll { gone.contains($0.home) } } }
    }

    private static func check(_ path: String, _ volumes: [DiskVolume], measured: Bool = false) -> Result<MovedItem, MoveError> {
        guard let home = MoveGuard.relative(path) else { return .failure(.init("不在个人文件夹内")) }
        if Links.parentLink(path) != nil { return .failure(.init("上层文件夹是链接")) }
        guard FileKind.of(path) == .link, let target = Links.target(path) else { return .failure(.init("不是链接")) }
        guard target.hasPrefix("/"), !target.split(separator: "/").contains(".."),
              let volume = volumes.first(where: { v in v.mountPoint.map { target.hasPrefix($0 + "/") } ?? false }),
              let mount = volume.mountPoint, let uuid = volume.uuid else { return .failure(.init("没有指向外置硬盘")) }
        // 光看路径不够：硬盘没接时 /Volumes 下可能留着同名的普通文件夹
        guard let real = Links.resolve(target) else { return .failure(.init("硬盘上没有对应的内容")) }
        guard let landed = MountedVolume.containing(real), landed.mountPoint == mount, landed.uuid == uuid,
              real.hasPrefix(mount + "/") else { return .failure(.init("没有指向外置硬盘")) }
        let inside = String(target.dropFirst(mount.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !inside.isEmpty else { return .failure(.init("指向整个卷，不是搬走的内容")) }
        return .success(MovedItem(home: home, volume: uuid, volumeName: volume.name, inside: inside,
                                  bytes: measured ? Sizing.bytesSync(real) : 0, date: Links.modified(path)))
    }

    /// 手工搬过、还没有记录的链接，而且内容确实还在硬盘上。返回能直接交给 claim 的路径
    public static func unclaimed(on volumes: [DiskVolume], includingDocuments: Bool) -> [String] {
        let known = Set(load().map(\.path))
        return findLinks(to: volumes, includingDocuments: includingDocuments).filter { path in
            if known.contains(path) { return false }
            if case .success = check(path, volumes) { return true } else { return false }
        }
    }

    /// 在常放东西的地方找指向外置硬盘的链接，返回链接的路径。只列目录，不读文件。
    /// 文稿、桌面、下载第一次读会弹窗要权限，所以由调用的地方决定看不看。
    public static func findLinks(to volumes: [DiskVolume], includingDocuments: Bool) -> [String] {
        // 没挂载的卷，按系统平时会挂的位置找
        let mounts = Set(volumes.compactMap(\.mountPoint) + volumes.filter { !$0.name.isEmpty }.map { "/Volumes/" + $0.name })
        guard !mounts.isEmpty else { return [] }
        let guarded = Set(["Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music"].map { Paths.home + "/" + $0 })
        // Library 里只看这几处，别的应用的私有目录一碰就会弹窗
        let library = ["Application Support", "Caches", "Developer", "Developer/Xcode", "Android"].map { Paths.home + "/Library/" + $0 }
        var found: [String] = []
        func visit(_ dir: String, _ depth: Int) {
            for (name, type) in Links.children(dir) {
                let path = dir + "/" + name
                if type == DT_LNK, let target = Links.target(path), mounts.contains(where: { target.hasPrefix($0 + "/") }) { found.append(path) }
                guard type == DT_DIR, depth > 0, !["node_modules", ".git", ".Trash", "target", ".build"].contains(name),
                      !(guarded.contains(path) && !includingDocuments), path != Paths.home + "/Library" else { continue }
                visit(path, depth - 1)
            }
        }
        visit(Paths.home, 5)
        library.forEach { visit($0, 0) }
        return found
    }
}

struct MoveError: Error, Equatable {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

enum FileKind {
    case file, directory, link, other

    static func of(_ path: String) -> FileKind? {
        var st = stat()
        return lstat(path, &st) == 0 ? FileKind(st.st_mode) : nil
    }

    init(_ mode: mode_t) {
        switch mode & S_IFMT {
        case S_IFREG: self = .file
        case S_IFDIR: self = .directory
        case S_IFLNK: self = .link
        default: self = .other
        }
    }
}

enum Links {
    static func target(_ path: String) -> String? {
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        let n = readlink(path, &buffer, buffer.count)
        return n > 0 ? String(decoding: buffer.prefix(n), as: UTF8.self) : nil
    }

    /// 手工建的链接末尾可能多一个斜杠
    static func leads(_ link: String, to path: String) -> Bool {
        guard var target = target(link) else { return false }
        while target.count > 1, target.hasSuffix("/") { target.removeLast() }
        return target == path
    }

    static func resolve(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// 家目录往下、到这一项之前，路径里的第一个链接
    static func parentLink(_ path: String) -> String? {
        var cur = Paths.home
        for part in path.dropFirst(cur.count + 1).split(separator: "/").dropLast() {
            cur += "/" + part
            if FileKind.of(cur) == .link { return cur }
        }
        return nil
    }

    static func modified(_ path: String) -> Date {
        var st = stat()
        return lstat(path, &st) == 0 ? Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)) : .now
    }

    static func children(_ dir: String) -> [(name: String, type: Int32)] {
        guard let d = opendir(dir) else { return [] }
        defer { closedir(d) }
        var out: [(String, Int32)] = []
        while let e = readdir(d) {
            let name = withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { out.append((name, Int32(e.pointee.d_type))) }
        }
        return out
    }
}

/// 断电、拔盘之后还在的写入
enum Durable {
    static func write(_ data: Data, to path: String) throws {
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let temp = path + ".new"
        let fd = open(temp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MoveError("不能写入记录") }
        let ok = data.withUnsafeBytes { raw -> Bool in
            var done = 0
            while done < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + done, raw.count - done)
                if n <= 0 { return false }
                done += n
            }
            return true
        } && fcntl(fd, F_FULLFSYNC) == 0
        close(fd)
        guard ok, rename(temp, path) == 0 else { unlink(temp); throw MoveError("不能写入记录") }
        flush(dir)
    }

    /// 让硬盘把缓存里的东西真正写下去，等它确认
    @discardableResult
    static func flush(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return fcntl(fd, F_FULLFSYNC) == 0
    }

    /// 整个卷里还没写下去的都写下去。逐个文件做一遍的话，几万个小文件要等很久。
    static func flushVolume(at path: String) -> Bool {
        sync_volume_np(path, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT) == 0 && flush(path)
    }
}
