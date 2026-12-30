import Foundation
import XCTest
@testable import SweepCore

/// 假的 diskutil：按真实输出的字段编一套硬盘，记下收到的命令。测试里没有任何命令会碰到真硬盘。
final class FakeDiskutil: @unchecked Sendable {
    typealias Plist = [String: Any]
    private let lock = NSLock()
    private var _calls: [[String]] = []
    var calls: [[String]] { lock.withLock { _calls } }
    /// 会改动硬盘的命令
    var changes: [[String]] { calls.filter { !["list", "info"].contains($0.first ?? "") && $0.first != "-nP" } }

    var info: [String: Plist] = [:]
    var list: [Plist] = []
    var answers: [String: CommandOutput] = [:]
    var lsof = "p1\ncother\nn/nowhere\n"
    /// 收到某个命令时改一下状态，比如半路换盘
    var on: [String: () -> Void] = [:]

    var runner: CommandRunner {
        CommandRunner { [self] tool, args in
            lock.withLock { _calls.append(args) }
            if tool.hasSuffix("lsof") { return CommandOutput(status: 0, data: Data(lsof.utf8)) }
            XCTAssertEqual(tool, "/usr/sbin/diskutil")
            on[args[0]]?()
            func plist(_ v: Plist?) -> CommandOutput {
                guard let v, let d = try? PropertyListSerialization.data(fromPropertyList: v, format: .xml, options: 0) else { return CommandOutput(status: 1) }
                return CommandOutput(status: 0, data: d)
            }
            switch args[0] {
            case "list": return plist(["AllDisksAndPartitions": list])
            case "info": return plist(info[args.last!])
            default: return answers[args[0]] ?? CommandOutput(status: 0)
            }
        }
    }

    static func whole(_ id: String, _ size: Int64, name: String = "USB SSD", inside: Bool = false, bus: String = "USB", kind: String = "Physical") -> Plist {
        ["DeviceIdentifier": id, "WholeDisk": true, "Internal": inside, "RemovableMediaOrExternalDevice": !inside, "OSInternalMedia": false,
         "SystemImage": false, "WritableMedia": true, "RAIDMaster": false, "RAIDSlice": false, "VirtualOrPhysical": kind, "BusProtocol": bus,
         "ParentWholeDisk": id, "Size": size, "MediaName": name]
    }

    /// disk0 内置（容器 disk3，启动卷），disk7 外置 APFS（容器 disk10，两个卷），disk8 磁盘镜像，disk6 外置 ExFAT
    init(mount: String = "/Volumes/Backup", uuid: String = "AAAA") {
        list = [
            ["DeviceIdentifier": "disk0", "Size": 500, "Partitions": [["DeviceIdentifier": "disk0s2", "Content": "Apple_APFS", "Size": 490, "DiskUUID": "P0"]]],
            ["DeviceIdentifier": "disk3", "Size": 490, "APFSPhysicalStores": [["DeviceIdentifier": "disk0s2"]],
             "APFSVolumes": [["DeviceIdentifier": "disk3s5", "VolumeName": "Data", "VolumeUUID": "BOOT"]]],
            ["DeviceIdentifier": "disk7", "Size": 1000, "Partitions": [
                ["DeviceIdentifier": "disk7s1", "Content": "EFI", "Size": 2, "VolumeName": "EFI", "DiskUUID": "P1"],
                ["DeviceIdentifier": "disk7s2", "Content": "Apple_APFS", "Size": 998, "DiskUUID": "P2"]]],
            ["DeviceIdentifier": "disk10", "Size": 998, "APFSPhysicalStores": [["DeviceIdentifier": "disk7s2"]], "APFSVolumes": [
                ["DeviceIdentifier": "disk10s1", "VolumeName": "Backup", "VolumeUUID": uuid],
                ["DeviceIdentifier": "disk10s2", "VolumeName": "Second", "VolumeUUID": "BBBB"]]],
            ["DeviceIdentifier": "disk8", "Size": 40, "Partitions": [["DeviceIdentifier": "disk8s1", "Content": "Windows_NTFS", "VolumeName": "IMG"]]],
            ["DeviceIdentifier": "disk6", "Size": 64, "Partitions": [
                ["DeviceIdentifier": "disk6s1", "Content": "Windows_NTFS", "Size": 60, "VolumeName": "STICK", "VolumeUUID": "CCCC"],
                ["DeviceIdentifier": "disk6s2", "Content": "Linux Filesystem", "Size": 4]]]
        ]
        func apfs(_ id: String, _ name: String, _ uuid: String, _ mount: String, _ used: Int64) -> Plist {
            ["DeviceIdentifier": id, "VolumeName": name, "VolumeUUID": uuid, "FilesystemType": "apfs", "MountPoint": mount,
             "APFSContainerSize": 998, "APFSContainerFree": 700, "CapacityInUse": used, "FreeSpace": 0, "WritableVolume": true]
        }
        info = [
            "/": ["DeviceIdentifier": "disk3s1s1", "ParentWholeDisk": "disk3", "FilesystemType": "apfs", "APFSPhysicalStores": [["APFSPhysicalStore": "disk0s2"]]],
            "disk0": Self.whole("disk0", 500, inside: true, bus: "Apple Fabric"),
            "disk3": Self.whole("disk3", 490, inside: true, kind: "Virtual").merging(["APFSPhysicalStores": [["APFSPhysicalStore": "disk0s2"]]]) { $1 },
            "disk7": Self.whole("disk7", 1000),
            "disk10": Self.whole("disk10", 998, kind: "Virtual").merging(["APFSPhysicalStores": [["APFSPhysicalStore": "disk7s2"]]]) { $1 },
            "disk8": Self.whole("disk8", 40, name: "Disk Image", bus: "Disk Image", kind: "Virtual"),
            "disk6": Self.whole("disk6", 64, name: "Flash"),
            "disk10s1": apfs("disk10s1", "Backup", uuid, mount, 200),
            "disk10s2": apfs("disk10s2", "Second", "BBBB", "/Volumes/Second", 90),
            "disk6s1": ["DeviceIdentifier": "disk6s1", "VolumeName": "STICK", "VolumeUUID": "CCCC", "FilesystemType": "exfat", "MountPoint": "/Volumes/STICK",
                        "TotalSize": 60, "FreeSpace": 20, "WritableVolume": true],
            "disk6s2": ["DeviceIdentifier": "disk6s2", "MountPoint": "", "TotalSize": 4, "FreeSpace": 0]
        ]
    }

    /// 格式化之后的样子
    func becomeEmpty(_ name: String, _ fs: String) {
        list.removeAll { ["disk7", "disk10"].contains($0["DeviceIdentifier"] as? String) }
        list.append(["DeviceIdentifier": "disk7", "Size": 1000, "Partitions": [["DeviceIdentifier": "disk7s2", "Content": "X", "VolumeName": name, "VolumeUUID": "NEW"]]])
        info["disk7s2"] = ["DeviceIdentifier": "disk7s2", "VolumeName": name, "VolumeUUID": "NEW", "FilesystemType": fs, "MountPoint": "/Volumes/" + name,
                           "TotalSize": 998, "FreeSpace": 990, "WritableVolume": true]
    }
}

/// 临时目录里的小磁盘镜像，当作外置硬盘用
final class TestImage {
    let mount: String
    private let file: String

    init(in dir: String, fs: String = "APFS", name: String = "TestDisk") throws {
        file = dir + "/\(name).sparseimage"
        mount = dir + "/mnt-" + name
        try FileManager.default.createDirectory(atPath: mount, withIntermediateDirectories: true)
        try Self.hdiutil("create", "-quiet", "-size", "300m", "-type", "SPARSE", "-fs", fs, "-volname", name, file)
        try attach()
    }

    func attach() throws { try Self.hdiutil("attach", "-quiet", "-nobrowse", "-mountpoint", mount, file) }
    func detach() { try? Self.hdiutil("detach", "-quiet", "-force", mount) }

    /// 给下一条测试用：重新接上，里面清空
    func clear() {
        let attached = MountedVolume.containing(mount)?.mountPoint == mount
        if !attached {
            for child in Links.children(mount) { _ = TreeRemover.remove(mount + "/" + child.name) }
            XCTAssertNoThrow(try attach())
        }
        for child in Links.children(mount) where !child.name.hasPrefix(".") { XCTAssertTrue(TreeRemover.remove(mount + "/" + child.name)) }
    }

    func destroy() {
        detach()
        try? FileManager.default.removeItem(atPath: (file as NSString).deletingLastPathComponent)
    }

    var volume: DiskVolume {
        let v = MountedVolume.containing(mount)!
        return DiskVolume(id: v.device, uuid: v.uuid, name: "TestDisk", fileSystem: v.fileSystem, mountPoint: mount, total: 300_000_000, writable: true)
    }

    private static func hdiutil(_ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        p.standardError = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw MoveError("hdiutil \(args[0]) 失败") }
    }
}

class DiskTestCase: XCTestCase {
    var root = "", home = ""
    let fm = FileManager.default

    override func setUpWithError() throws {
        let dir = fm.temporaryDirectory.appendingPathComponent("sweep-" + UUID().uuidString)
        try fm.createDirectory(at: dir.appendingPathComponent("home"), withIntermediateDirectories: true)
        root = String(cString: realpath(dir.path, nil))
        home = root + "/home"
        Paths.homeOverride = home
    }

    override func tearDown() {
        Paths.homeOverride = NSTemporaryDirectory() + "sweep-idle"
        _ = TreeRemover.remove(root)
    }

    @discardableResult
    func write(_ rel: String, _ text: String = "x", days: Double = 0) throws -> String {
        let path = rel.hasPrefix("/") ? rel : home + "/" + rel
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: path))
        if days > 0 { try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -days * 86400)], ofItemAtPath: path) }
        return path
    }

    func read(_ path: String) -> String? { try? String(contentsOfFile: path.hasPrefix("/") ? path : home + "/" + path, encoding: .utf8) }
}
