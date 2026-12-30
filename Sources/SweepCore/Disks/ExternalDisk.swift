import Foundation

/// 外置硬盘上的一个卷
public struct DiskVolume: Identifiable, Hashable, Sendable {
    /// 设备标识，如 disk10s1。每次接上都可能变，记录里要用 uuid
    public let id: String
    public let uuid: String?
    public let name: String
    /// 系统里的叫法，如 apfs、exfat；认不出来的是空字符串
    public let fileSystem: String
    /// 没有挂载时为 nil
    public let mountPoint: String?
    public let total: Int64
    /// 没有挂载时可能不知道
    public let used: Int64?
    public let free: Int64?
    public let writable: Bool

    public init(id: String, uuid: String?, name: String, fileSystem: String, mountPoint: String?, total: Int64,
                used: Int64? = nil, free: Int64? = nil, writable: Bool = true) {
        self.id = id; self.uuid = uuid; self.name = name; self.fileSystem = fileSystem; self.mountPoint = mountPoint
        self.total = total; self.used = used; self.free = free; self.writable = writable
    }

    public var format: String {
        switch fileSystem {
        case "apfs": return "APFS"
        case "hfs": return "HFS+"
        case "exfat": return "ExFAT"
        case "msdos": return "FAT"
        case "ntfs": return "NTFS"
        case "": return "无法识别的格式"
        default: return fileSystem.uppercased()
        }
    }

    public var title: String { name.isEmpty ? "未命名" : name }

    /// 不能往这里搬的原因；nil 表示可以。软链接和权限只有苹果自己的两种格式能完整保存。
    public var moveProblem: String? {
        if !["apfs", "hfs"].contains(fileSystem) { return "\(format) 不能保存链接和权限，先格式化成 APFS" }
        if mountPoint == nil { return "没有挂载" }
        if !writable { return "只读" }
        return uuid == nil ? "读不到卷的编号" : nil
    }
}

/// 一整块外置的物理硬盘
public struct ExternalDisk: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let bytes: Int64
    public let volumes: [DiskVolume]

    public init(id: String, name: String, bytes: Int64, volumes: [DiskVolume]) {
        self.id = id; self.name = name; self.bytes = bytes; self.volumes = volumes
    }

    /// 同一个 APFS 容器里的卷共用剩余空间，只能算一次
    public var free: Int64 {
        var containers = Set<Substring>()
        return volumes.reduce(0) { sum, v in
            guard let free = v.free else { return sum }
            if v.fileSystem == "apfs", !containers.insert(Disks.whole(v.id)).inserted { return sum }
            return sum + free
        }
    }
    public var used: Int64 { volumes.reduce(0) { $0 + ($1.used ?? 0) } }
    public var mountPoints: [String] { volumes.compactMap(\.mountPoint) }
}

/// 用 diskutil 的结构化输出认硬盘。会阻塞，放到后台线程调用。
public enum Disks {

    /// 现在接着的外置物理硬盘；读不到时返回 nil
    public static func external(_ run: CommandRunner = .live) -> [ExternalDisk]? {
        guard let list = Layout(run) else { return nil }
        return list.physical.compactMap { entry in
            guard let id = entry["DeviceIdentifier"] as? String, let info = run.plist("info", "-plist", id),
                  info["Internal"] as? Bool == false, info["VirtualOrPhysical"] as? String == "Physical" else { return nil }
            return disk(entry, info, list, run)
        }
    }

    static func disk(_ entry: [String: Any], _ info: [String: Any], _ list: Layout, _ run: CommandRunner) -> ExternalDisk {
        let id = entry["DeviceIdentifier"] as? String ?? ""
        let name = (info["MediaName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "外置硬盘"
        return ExternalDisk(id: id, name: name, bytes: int(info["Size"]) ?? 0,
                            volumes: list.volumes(of: entry).map { volume($0, run) })
    }

    private static func volume(_ entry: [String: Any], _ run: CommandRunner) -> DiskVolume {
        let id = entry["DeviceIdentifier"] as? String ?? ""
        let info = run.plist("info", "-plist", id) ?? [:]
        let mount = (info["MountPoint"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let total = int(info["APFSContainerSize"]) ?? int(info["TotalSize"]) ?? int(entry["Size"]) ?? 0
        let isAPFS = info["APFSContainerFree"] != nil
        let free = int(info["APFSContainerFree"]) ?? (mount == nil ? nil : int(info["FreeSpace"]))
        let used = int(info["CapacityInUse"]) ?? (isAPFS ? nil : free.map { max(0, total - $0) })
        return DiskVolume(id: id, uuid: info["VolumeUUID"] as? String ?? entry["VolumeUUID"] as? String,
                          name: info["VolumeName"] as? String ?? entry["VolumeName"] as? String ?? "",
                          fileSystem: info["FilesystemType"] as? String ?? "", mountPoint: mount, total: total,
                          used: used, free: free, writable: info["WritableVolume"] as? Bool ?? false)
    }

    static func int(_ value: Any?) -> Int64? { (value as? NSNumber)?.int64Value }

    /// disk10s1 → disk10
    static func whole(_ device: String) -> Substring {
        guard device.hasPrefix("disk") else { return device[...] }
        return device.prefix(4 + device.dropFirst(4).prefix { $0.isASCII && $0.isNumber }.count)
    }

    static func isWhole(_ device: String) -> Bool { device.count > 4 && device.hasPrefix("disk") && whole(device) == device }

    /// `diskutil list -plist` 的内容：物理盘、分区，以及 APFS 容器放在哪个分区上
    struct Layout {
        let entries: [[String: Any]]

        init?(_ run: CommandRunner) {
            guard let entries = run.plist("list", "-plist")?["AllDisksAndPartitions"] as? [[String: Any]] else { return nil }
            self.entries = entries
        }

        var physical: [[String: Any]] { entries.filter { $0["APFSPhysicalStores"] == nil } }

        static func stores(_ container: [String: Any]) -> [String] {
            (container["APFSPhysicalStores"] as? [[String: Any]] ?? []).compactMap {
                $0["DeviceIdentifier"] as? String ?? $0["APFSPhysicalStore"] as? String
            }
        }

        /// 有一部分放在这块盘上的容器
        func containers(on disk: String) -> [[String: Any]] {
            entries.filter { Self.stores($0).contains { Disks.whole($0) == disk } }
        }

        /// 系统自己建的小分区，里面没有用户的东西
        private static let plumbing: Set<String> = ["EFI", "Microsoft Reserved", "Apple_Free", "Apple_partition_map", "Apple_Boot"]

        func partitions(of disk: [String: Any]) -> [[String: Any]] { disk["Partitions"] as? [[String: Any]] ?? [] }

        func volumes(of disk: [String: Any]) -> [[String: Any]] {
            let parts = partitions(of: disk)
            // 没有分区表、整块盘直接就是一个卷的 U 盘
            if parts.isEmpty { return disk["VolumeName"] != nil || disk["MountPoint"] != nil ? [disk] : [] }
            return parts.flatMap { part -> [[String: Any]] in
                let content = part["Content"] as? String ?? "", id = part["DeviceIdentifier"] as? String ?? ""
                if Self.plumbing.contains(content) { return [] }
                let containers = entries.filter { Self.stores($0).contains(id) }
                return containers.isEmpty ? [part] : containers.flatMap { $0["APFSVolumes"] as? [[String: Any]] ?? [] }
            }
        }
    }
}

private func fileSystemInfo(_ path: String) -> statfs? {
    var s = statfs()
    return statfs(path, &s) == 0 ? s : nil
}

/// 某个路径现在落在哪个卷上。不经过 diskutil，搬到一半随时可以查。
struct MountedVolume: Equatable {
    let mountPoint: String
    let device: String
    let fileSystem: String
    let readOnly: Bool
    let uuid: String?

    /// 路径本身不存在时返回 nil
    static func containing(_ path: String) -> MountedVolume? { fileSystemInfo(path).map(MountedVolume.init) }

    /// 编号为 uuid 的卷现在挂在哪；没接上返回 nil。只看本地的盘，网络盘没响应时不会被拖住。
    static func mounted(uuid: String) -> MountedVolume? {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return nil }
        var all = Array(repeating: statfs(), count: Int(count) + 8)
        let got = getfsstat(&all, Int32(all.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        for s in all.prefix(Int(max(0, got))) where s.f_flags & UInt32(MNT_LOCAL) != 0 {
            let type = text(s.f_fstypename)
            guard ["apfs", "hfs", "exfat", "msdos"].contains(type) else { continue }
            let volume = MountedVolume(s)
            if volume.uuid == uuid { return volume }
        }
        return nil
    }

    private init(_ s: statfs) {
        mountPoint = Self.text(s.f_mntonname)
        device = String(Self.text(s.f_mntfromname).dropFirst("/dev/".count))
        fileSystem = Self.text(s.f_fstypename)
        readOnly = s.f_flags & UInt32(MNT_RDONLY) != 0
        uuid = s.f_flags & UInt32(MNT_LOCAL) == 0 ? nil
            : try? URL(fileURLWithPath: mountPoint).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    private static func text<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// 卷里已有的文件数；ExFAT 之类不记这个数
    static func files(at mountPoint: String) -> Int64? {
        guard let s = fileSystemInfo(mountPoint), ["apfs", "hfs"].contains(text(s.f_fstypename)), s.f_files >= s.f_ffree else { return nil }
        return Int64(s.f_files - s.f_ffree)
    }

    static func free(at path: String) -> Int64 {
        fileSystemInfo(path).map { Int64($0.f_bavail) * Int64($0.f_bsize) } ?? 0
    }
}
