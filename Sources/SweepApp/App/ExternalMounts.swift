import AppKit
import SweepCore

/// 把外置硬盘上的内容接到指定位置，比如接进微信自己的目录：沙盒应用读不到 /Volumes，软链接也打不开，只读得到自己的目录。
/// 内容可以是一个分区，也可以是放在硬盘上的一个磁盘映像文件，后一种不用另外分区。
/// 系统自动挂载时总会放到 /Volumes，普通后台脚本又没有权限动别的应用的目录，所以由 Sweep 来做。
///
/// 要挂哪些写在 mounts.json：[{"volume": "分区 UUID", "image": "分区里映像文件的位置，可以不写", "path": "~/…"}]。没有这个文件就什么都不做。
enum ExternalMounts {
    struct Entry: Codable, Equatable {
        let volume: String
        var image: String?
        let path: String
    }

    enum Step: Equatable { case nothing, mount, move }

    private static let queue = DispatchQueue(label: "sweep.mounts", qos: .utility)
    static var file: String { Paths.support + "/mounts.json" }

    @MainActor
    static func start() {
        attachAll()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: nil) { _ in
            attachAll()
        }
        // 没推出就拔了，映像还挂着一个空壳，要收掉，下次才接得上
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: nil) { _ in
            attachAll()
        }
    }

    /// 整个分区都给某个应用用的
    static func wholeVolumes() -> Set<String> { Set(entries().filter { $0.image == nil }.map(\.volume)) }

    static func entries() -> [Entry] {
        guard let data = FileManager.default.contents(atPath: file),
              let all = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        // 只认 UUID，只挂到家目录里面
        return all.filter { UUID(uuidString: $0.volume) != nil && $0.path.hasPrefix("~/") && !$0.path.contains("..")
            && $0.image.map { !$0.isEmpty && !$0.hasPrefix("/") && !$0.contains("..") } ?? true }
    }

    /// - Parameter current: 现在挂在哪；空字符串是接着但没挂，nil 是硬盘不在
    static func step(current: String?, wanted: String) -> Step {
        guard let current else { return .nothing }
        return current == wanted ? .nothing : current.isEmpty ? .mount : .move
    }

    /// 正在推出的卷。放开映像时系统也会发通知，不记着就会马上又接回去，盘就推不出来
    nonisolated(unsafe) private static var leaving = Set<String>()   // 只在 queue 里读写

    static func attachAll() {
        queue.async { entries().filter { !leaving.contains($0.volume) }.forEach(attach) }
    }

    /// 推出一块盘：先放开上面的映像，再做 work；没推成就接回来
    static func whileLeaving(_ volumes: Set<String>, _ work: () -> String?) -> String? {
        let problem = queue.sync { () -> String? in
            leaving.formUnion(volumes)
            return release(volumes)
        } ?? work()
        queue.sync { leaving.subtract(volumes) }
        attachAll()   // 推出去了的话盘不在，什么都不会做
        return problem
    }

    static func attach(_ e: Entry) {
        let wanted = Paths.expand(e.path)
        if let image = e.image { return attach(image: image, on: e.volume, to: wanted) }
        let step = step(current: mountPoint(of: e.volume), wanted: wanted)
        if step == .nothing { return }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: wanted, withIntermediateDirectories: false)
        // 里面已经有东西就不盖上去，免得把它们藏起来
        guard (try? fm.contentsOfDirectory(atPath: wanted))?.isEmpty == true else { return }
        if step == .move, diskutil("unmount", e.volume) == nil { return }
        _ = diskutil("mount", "nobrowse", "-mountPoint", wanted, e.volume)
    }

    private static func attach(image: String, on volume: String, to wanted: String) {
        guard let root = mountPoint(of: volume), !root.isEmpty else {
            if isMounted(wanted) { _ = tool("/usr/bin/hdiutil", ["detach", "-quiet", "-force", wanted]) }
            return
        }
        let file = root + "/" + image, fm = FileManager.default
        guard !isMounted(wanted), fm.fileExists(atPath: file) else { return }
        try? fm.createDirectory(atPath: wanted, withIntermediateDirectories: false)
        guard (try? fm.contentsOfDirectory(atPath: wanted))?.isEmpty == true else { return }
        _ = tool("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", wanted, file])
    }

    /// 推出硬盘前先放开上面的映像，不强制。返回没放开的原因
    static func release(_ volumes: Set<String>) -> String? {
        for e in entries() where e.image != nil && volumes.contains(e.volume) {
            let wanted = Paths.expand(e.path)
            if isMounted(wanted), tool("/usr/bin/hdiutil", ["detach", "-quiet", wanted]) == nil { return "有应用正在读上面的文件，退出后再试" }
        }
        return nil
    }

    static func isMounted(_ path: String) -> Bool {
        var here = stat(), above = stat()
        return lstat(path, &here) == 0 && lstat((path as NSString).deletingLastPathComponent, &above) == 0 && here.st_dev != above.st_dev
    }

    private static func mountPoint(of volume: String) -> String? {
        guard let data = diskutil("info", "-plist", volume),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return info["MountPoint"] as? String ?? ""
    }

    private static func diskutil(_ args: String...) -> Data? { tool("/usr/sbin/diskutil", args) }

    private static func tool(_ path: String, _ args: [String]) -> Data? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }
}
