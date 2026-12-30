import AppKit
import SweepCore

/// 把外置硬盘上的某个分区挂到指定位置，比如挂进微信自己的目录：沙盒应用读不到 /Volumes，只读得到自己的目录。
/// 系统自动挂载时总会放到 /Volumes，普通后台脚本又没有权限动别的应用的目录，所以由 Sweep 来做。
///
/// 要挂哪些写在 mounts.json：[{"volume": "分区 UUID", "path": "~/…"}]。没有这个文件就什么都不做。
enum ExternalMounts {
    struct Entry: Codable, Equatable {
        let volume: String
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
    }

    static func entries() -> [Entry] {
        guard let data = FileManager.default.contents(atPath: file),
              let all = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        // 只认 UUID，只挂到家目录里面
        return all.filter { UUID(uuidString: $0.volume) != nil && $0.path.hasPrefix("~/") && !$0.path.contains("..") }
    }

    /// - Parameter current: 现在挂在哪；空字符串是接着但没挂，nil 是硬盘不在
    static func step(current: String?, wanted: String) -> Step {
        guard let current else { return .nothing }
        return current == wanted ? .nothing : current.isEmpty ? .mount : .move
    }

    private static func attachAll() {
        queue.async { entries().forEach(attach) }
    }

    private static func attach(_ e: Entry) {
        let wanted = Paths.expand(e.path)
        let step = step(current: mountPoint(of: e.volume), wanted: wanted)
        if step == .nothing { return }
        let fm = FileManager.default
        try? fm.createDirectory(atPath: wanted, withIntermediateDirectories: false)
        // 里面已经有东西就不盖上去，免得把它们藏起来
        guard (try? fm.contentsOfDirectory(atPath: wanted))?.isEmpty == true else { return }
        if step == .move, diskutil("unmount", e.volume) == nil { return }
        _ = diskutil("mount", "nobrowse", "-mountPoint", wanted, e.volume)
    }

    private static func mountPoint(of volume: String) -> String? {
        guard let data = diskutil("info", "-plist", volume),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return info["MountPoint"] as? String ?? ""
    }

    private static func diskutil(_ args: String...) -> Data? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? data : nil
    }
}
