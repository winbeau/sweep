import Foundation

public enum FormatKind: String, CaseIterable, Identifiable, Sendable {
    case apfs, exfat

    public var id: String { rawValue }
    public var title: String { self == .apfs ? "APFS" : "ExFAT" }
    public var note: String { self == .apfs ? "只适合 Mac，可以放搬来的内容" : "Windows、安卓也能读，不适合放项目" }

    /// 安卓和电视大多只认 MBR 分区表，但它最多管 2 TB
    func scheme(bytes: Int64) -> String { self == .exfat && bytes < 2_000_000_000_000 ? "MBR" : "GPT" }

    /// 名称不合适的原因
    public func problem(name: String) -> String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "请填写名称" }
        // diskutil 会把这两种当成选项
        if name.hasPrefix("-") || name.hasPrefix("%") { return "名称不能以 \(name.prefix(1)) 开头" }
        if name.hasPrefix(".") { return "名称不能以点开头" }
        let banned = self == .apfs ? "/:" : "/:\\*?\"<>|"
        if let bad = name.first(where: { banned.contains($0) }) { return "名称不能包含 \(bad)" }
        if name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { return "名称里有看不见的字符" }
        if self == .exfat, name.utf16.count > 11 { return "ExFAT 的名称最多 11 个字" }
        return name.utf8.count > 200 ? "名称太长" : nil
    }
}

/// 确认时看到的是哪块盘。执行前再读一遍，有一处不同就不动手。
struct DiskIdentity: Equatable, Sendable {
    let device: String
    let bytes: Int64
    let media: String
    /// 各个卷和分区的编号
    let uuids: [String]
}

/// 给用户看的确认内容
public struct FormatPlan: Sendable {
    public let disk: ExternalDisk
    /// 要用户照着输入的名称
    public let confirmName: String
    /// 里面大约有多少个文件；有的格式不记这个数
    public let files: Int64?
    /// 不给格式化的原因
    public let refusal: String?
    /// 格式化后会丢失的已搬走项目
    public let moved: [MovedItem]
    let identity: DiskIdentity

    init(disk: ExternalDisk, confirmName: String, files: Int64?, refusal: String?, moved: [MovedItem], identity: DiskIdentity) {
        self.disk = disk; self.confirmName = confirmName; self.files = files
        self.refusal = refusal; self.moved = moved; self.identity = identity
    }

    /// 演示和测试界面用。没有真实硬盘的编号，拿去格式化会被认出不一样而中止
    public init(demo disk: ExternalDisk, confirmName: String, files: Int64?, refusal: String? = nil, moved: [MovedItem] = []) {
        self.init(disk: disk, confirmName: confirmName, files: files, refusal: refusal, moved: moved,
                  identity: DiskIdentity(device: "", bytes: 0, media: "", uuids: []))
    }
}

public enum DiskFormatter {

    /// 只读，不改任何东西。读不到这块盘时返回 nil。
    /// - Parameters:
    ///   - pinned: 设置了自动挂载的卷，里面是某个应用的数据
    ///   - documents: 找链接时看不看文稿、桌面、下载，没给过权限时看了会弹窗
    ///   - search: 在家目录里找没有记录的链接，要几秒
    public static func plan(_ device: String, pinned: Set<String> = [], documents: Bool = false, search: Bool = true,
                            run: CommandRunner = .live) -> FormatPlan? {
        guard Disks.isWhole(device), let list = Disks.Layout(run), let info = run.plist("info", "-plist", device) else { return nil }
        let entry = list.entries.first { $0["DeviceIdentifier"] as? String == device } ?? ["DeviceIdentifier": device]
        let disk = Disks.disk(entry, info, list, run)
        let moved = MovedItems.load().filter { m in disk.volumes.contains { $0.uuid == m.volume } }
        let counts = disk.mountPoints.compactMap(MountedVolume.files)
        let named = disk.volumes.filter { !$0.name.isEmpty }.max { ($0.used ?? 0) < ($1.used ?? 0) }
        let uuids = (list.partitions(of: entry) + list.volumes(of: entry)).flatMap { p in
            ["VolumeUUID", "DiskUUID"].compactMap { p[$0] as? String }
        }
        return FormatPlan(
            disk: disk, confirmName: named?.name ?? disk.name, files: counts.isEmpty ? nil : counts.reduce(0, +),
            refusal: refusal(device, info, list, boot: run.plist("info", "-plist", "/"), home: homeDevice())
                ?? tied(disk, moved, pinned) ?? (search ? linked(disk, documents) : nil),
            moved: moved,
            identity: DiskIdentity(device: device, bytes: disk.bytes, media: disk.name, uuids: Set(uuids).sorted()))
    }

    private static func homeDevice() -> String? {
        var path = Paths.home
        while path.count > 1, MountedVolume.containing(path) == nil { path = (path as NSString).deletingLastPathComponent }
        return MountedVolume.containing(path)?.device
    }

    private static func tied(_ disk: ExternalDisk, _ moved: [MovedItem], _ pinned: Set<String>) -> String? {
        if MovedItems.isUnreadable { return "读不出搬走项目的记录，不知道会丢失什么" }
        if MoveJournal.all().contains(where: { j in disk.volumes.contains { $0.uuid == j.item.volume } }) { return "有内容搬到一半，还没收尾" }
        if !moved.isEmpty { return "\(moved.count) 项搬来的内容只在这块盘上，格式化后会丢失。先搬回电脑。" }
        return disk.volumes.contains { $0.uuid.map(pinned.contains) ?? false } ? "有应用的数据放在这块盘上，格式化后会丢失。" : nil
    }

    private static func linked(_ disk: ExternalDisk, _ documents: Bool) -> String? {
        let count = MovedItems.findLinks(to: disk.volumes, includingDocuments: documents).count
        return count == 0 ? nil : "电脑上还有 \(count) 个链接指向这块盘，格式化后内容会丢失。"
    }

    /// 只放行外置的物理整盘。全部看 diskutil 给的字段，缺一个就拒绝。
    static func refusal(_ device: String, _ info: [String: Any], _ list: Disks.Layout, boot: [String: Any]?, home: String?) -> String? {
        let incomplete = "磁盘信息不完整，不能格式化"
        guard Disks.isWhole(device) else { return "只能格式化整块硬盘" }
        if list.entries.contains(where: { $0["DeviceIdentifier"] as? String == device && $0["APFSPhysicalStores"] != nil })
            || info["APFSPhysicalStores"] != nil { return "这是 APFS 容器，不是整块硬盘" }
        func flag(_ key: String) -> Bool? { info[key] as? Bool }
        guard info["DeviceIdentifier"] as? String == device,
              let whole = flag("WholeDisk"), let inside = flag("Internal"), let external = flag("RemovableMediaOrExternalDevice"),
              let system = flag("OSInternalMedia"), let image = flag("SystemImage"), let writable = flag("WritableMedia"),
              let raidMaster = flag("RAIDMaster"), let raidSlice = flag("RAIDSlice"),
              let kind = info["VirtualOrPhysical"] as? String, let bus = info["BusProtocol"] as? String, !bus.isEmpty,
              let parent = info["ParentWholeDisk"] as? String, let bytes = Disks.int(info["Size"]), bytes > 0,
              let entry = list.entries.first(where: { $0["DeviceIdentifier"] as? String == device }),
              Disks.int(entry["Size"]) == bytes, let boot, let bootDisk = boot["ParentWholeDisk"] as? String else { return incomplete }
        if !whole || parent != device { return "只能格式化整块硬盘" }
        if image || bus == "Disk Image" { return "这是磁盘镜像，不是硬盘" }
        if inside { return "电脑内置的硬盘不能格式化" }
        if kind != "Physical" || !external { return "这不是一块外置的物理硬盘" }
        if raidMaster || raidSlice { return "这块盘属于磁盘阵列，不能格式化" }

        let containers = list.containers(on: device)
        let bootStores = Disks.Layout.stores(boot)
        if boot["APFSPhysicalStores"] == nil && boot["FilesystemType"] as? String == "apfs" { return incomplete }
        if bootDisk == device || bootStores.contains(where: { Disks.whole($0) == device }) || system
            || containers.contains(where: { $0["DeviceIdentifier"] as? String == bootDisk }) { return "启动盘不能格式化" }
        if containers.contains(where: { Disks.Layout.stores($0).contains { Disks.whole($0) != device } }) {
            return "和别的硬盘共用一个 APFS 容器，不能格式化"
        }
        guard let home else { return incomplete }
        if list.volumes(of: entry).contains(where: { $0["DeviceIdentifier"] as? String == home }) { return "个人文件夹在这块盘上" }
        return writable ? nil : "硬盘是只读的"
    }

    /// 清空整块盘。返回失败原因，nil 表示成功。
    /// - Parameter typed: 用户输入的当前卷名
    public static func format(_ plan: FormatPlan, typed: String, as kind: FormatKind, name: String,
                              pinned: Set<String> = [], run: CommandRunner = .live) -> String? {
        if let refusal = plan.refusal { return refusal }
        guard typed == plan.confirmName else { return "输入的名称和硬盘不一致" }
        if let problem = kind.problem(name: name) { return problem }
        let device = plan.identity.device
        /// 盘可能在确认期间被换过，设备标识会被下一块盘接着用
        func check() -> String? {
            guard let now = Self.plan(device, pinned: pinned, search: false, run: run) else { return "硬盘不在了，没有格式化" }
            return now.refusal ?? (now.identity == plan.identity ? nil : "硬盘和确认时不一样，没有格式化")
        }
        if let problem = check() { return problem }
        let unmount = run.diskutil("unmountDisk", device)
        guard unmount.status == 0 else {
            _ = run.diskutil("mountDisk", device)
            return DiskEject.reason(unmount, plan.disk.mountPoints, run) + "，没有格式化"
        }
        if let problem = check() { _ = run.diskutil("mountDisk", device); return problem }
        let erase = run.diskutil("eraseDisk", kind.title, name, kind.scheme(bytes: plan.disk.bytes), device)
        let after = Self.plan(device, search: false, run: run)
        if erase.status != 0 {
            if after?.identity == plan.identity { _ = run.diskutil("mountDisk", device); return "没有格式化，内容还在" }
            return "格式化没有完成，请用磁盘工具检查"
        }
        guard after?.disk.volumes.contains(where: { $0.fileSystem == kind.rawValue && $0.name == name }) == true else {
            return "格式化后没有找到新的卷，请用磁盘工具检查"
        }
        return nil
    }
}

public enum DiskEject {
    /// 推出整块盘，不强制。返回没推出的原因，nil 表示可以拔了。
    public static func eject(_ disk: ExternalDisk, run: CommandRunner = .live) -> String? {
        // 先问清楚再动手，免得几个卷里只卸下一半
        if let files = OpenFiles.read(run) {
            let programs = files.programs(in: disk.mountPoints)
            if !programs.isEmpty { return inUse(programs) }
        }
        let out = run.diskutil("eject", disk.id)
        guard out.status != 0 else { return nil }
        _ = run.diskutil("mountDisk", disk.id)
        return reason(out, disk.mountPoints, run)
    }

    private static func inUse(_ programs: [String]) -> String {
        "\(programs.prefix(2).joined(separator: "、"))\(programs.count > 2 ? " 等 \(programs.count) 个程序" : "")正在使用"
    }

    /// diskutil 会写出是哪个程序不让卸下；没写就自己查
    static func reason(_ out: CommandOutput, _ mounts: [String], _ run: CommandRunner) -> String {
        if let program = dissenter(out.text + "\n" + out.error) { return inUse([program]) }
        let programs = OpenFiles.read(run)?.programs(in: mounts) ?? []
        return programs.isEmpty ? "系统正在使用这块盘，稍后再试" : inUse(programs)
    }

    /// 形如 “Unmount was dissented by PID 123 (/Applications/A.app/Contents/MacOS/A)”
    static func dissenter(_ text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            guard let at = line.range(of: "dissented by PID "), let open = line[at.upperBound...].firstIndex(of: "("),
                  let close = line.lastIndex(of: ")"), open < close else { continue }
            let path = String(line[line.index(after: open)..<close])
            return ["mds", "mds_stores"].contains(OpenFiles.name(ofProgram: path)) ? "聚焦搜索" : OpenFiles.name(ofProgram: path)
        }
        return nil
    }
}
