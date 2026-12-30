import XCTest
@testable import SweepCore

/// 认硬盘、推出、格式化。diskutil 全是假的
final class DiskTests: DiskTestCase {
    private let fake = FakeDiskutil()

    private func refusal(_ id: String) -> String? { DiskFormatter.plan(id, run: fake.runner)?.refusal }

    func testListsOnlyExternalPhysicalDisks() throws {
        let disks = try XCTUnwrap(Disks.external(fake.runner))
        XCTAssertEqual(disks.map(\.id), ["disk7", "disk6"])
        XCTAssertEqual(disks[0].volumes.map(\.name), ["Backup", "Second"], "EFI 不列")
        XCTAssertEqual(disks[0].free, 700, "同一个容器的剩余空间只算一次")
        XCTAssertEqual(disks[0].used, 290)
        XCTAssertEqual(disks[1].volumes.map(\.format), ["ExFAT", "无法识别的格式"])
        XCTAssertNil(disks[0].volumes[0].moveProblem)
        XCTAssertEqual(disks[1].volumes[0].moveProblem, "ExFAT 不能保存链接和权限，先格式化成 APFS")
        XCTAssertEqual(fake.changes, [], "看一眼不能改动任何东西")
    }

    func testOnlyExternalPhysicalWholeDiskCanBeFormatted() {
        XCTAssertNil(refusal("disk7"))
        XCTAssertNil(refusal("disk6"))
        XCTAssertEqual(refusal("disk0"), "电脑内置的硬盘不能格式化")
        XCTAssertEqual(refusal("disk8"), "这是磁盘镜像，不是硬盘")
        XCTAssertEqual(refusal("disk10"), "这是 APFS 容器，不是整块硬盘")
        XCTAssertEqual(refusal("disk3"), "这是 APFS 容器，不是整块硬盘")
        for id in ["disk7s2", "disk10s1", "/Volumes/NAS", "//nas/share", "/", "", "disk", "disk7 "] {
            XCTAssertNil(DiskFormatter.plan(id, run: fake.runner), id)
        }
    }

    /// 从外置盘启动时，那块盘也不能动
    func testStartupAndHomeDisksAreRefused() throws {
        fake.info["/"] = ["ParentWholeDisk": "disk10", "FilesystemType": "apfs", "APFSPhysicalStores": [["APFSPhysicalStore": "disk7s2"]]]
        XCTAssertEqual(refusal("disk7"), "启动盘不能格式化")
        fake.info["/"] = ["ParentWholeDisk": "disk7", "FilesystemType": "hfs"]
        XCTAssertEqual(refusal("disk7"), "启动盘不能格式化")
        fake.info["/"] = nil
        XCTAssertEqual(refusal("disk7"), "磁盘信息不完整，不能格式化")
        let normal = FakeDiskutil(), list = try XCTUnwrap(Disks.Layout(normal.runner))
        XCTAssertEqual(DiskFormatter.refusal("disk7", normal.info["disk7"]!, list, boot: normal.info["/"], home: "disk10s2"), "个人文件夹在这块盘上")
        XCTAssertEqual(DiskFormatter.refusal("disk7", normal.info["disk7"]!, list, boot: normal.info["/"], home: nil), "磁盘信息不完整，不能格式化")
    }

    /// 每个用来判断的字段，缺了都要拒绝
    func testMissingFieldsAreRefused() {
        for key in ["DeviceIdentifier", "WholeDisk", "Internal", "RemovableMediaOrExternalDevice", "OSInternalMedia", "SystemImage", "WritableMedia",
                    "RAIDMaster", "RAIDSlice", "VirtualOrPhysical", "BusProtocol", "ParentWholeDisk", "Size"] {
            let f = FakeDiskutil()
            f.info["disk7"]![key] = nil
            XCTAssertEqual(DiskFormatter.plan("disk7", run: f.runner)?.refusal, "磁盘信息不完整，不能格式化", key)
        }
        for (key, value) in [("Internal", true), ("RemovableMediaOrExternalDevice", false), ("WholeDisk", false), ("SystemImage", true), ("RAIDSlice", true),
                             ("WritableMedia", false), ("OSInternalMedia", true)] {
            let f = FakeDiskutil()
            f.info["disk7"]![key] = value
            XCTAssertNotNil(DiskFormatter.plan("disk7", run: f.runner)?.refusal, key)
        }
        fake.list.removeAll { $0["DeviceIdentifier"] as? String == "disk7" }
        XCTAssertNotNil(refusal("disk7"), "清单里没有的盘")
    }

    func testContainerSpanningTwoDisksIsRefused() {
        let i = fake.list.firstIndex { $0["DeviceIdentifier"] as? String == "disk10" }!
        fake.list[i]["APFSPhysicalStores"] = [["DeviceIdentifier": "disk7s2"], ["DeviceIdentifier": "disk6s1"]]
        XCTAssertEqual(refusal("disk7"), "和别的硬盘共用一个 APFS 容器，不能格式化")
    }

    // MARK: 执行

    private func plan() throws -> FormatPlan { try XCTUnwrap(DiskFormatter.plan("disk7", run: fake.runner)) }

    func testFormatArguments() throws {
        let plan = try plan()
        XCTAssertEqual(plan.confirmName, "Backup", "多个卷时用内容最多的那个")
        XCTAssertEqual(plan.disk.volumes.count, 2)
        fake.on["eraseDisk"] = { [fake] in fake.becomeEmpty("Work Disk", "apfs") }
        XCTAssertNil(DiskFormatter.format(plan, typed: "Backup", as: .apfs, name: "Work Disk", run: fake.runner))
        XCTAssertEqual(fake.changes, [["unmountDisk", "disk7"], ["eraseDisk", "APFS", "Work Disk", "GPT", "disk7"]])
        XCTAssertFalse(fake.calls.joined().contains("force"))
    }

    func testFormatExFAT() throws {
        let plan = try plan()
        fake.on["eraseDisk"] = { [fake] in fake.becomeEmpty("SHARE", "exfat") }
        XCTAssertNil(DiskFormatter.format(plan, typed: "Backup", as: .exfat, name: "SHARE", run: fake.runner))
        XCTAssertEqual(fake.changes.last, ["eraseDisk", "ExFAT", "SHARE", "MBR", "disk7"])
        XCTAssertEqual(FormatKind.exfat.scheme(bytes: 4_000_000_000_000), "GPT")
    }

    func testWrongNameDoesNothing() throws {
        let plan = try plan()
        for typed in ["", "backup", "Backup ", "Second"] {
            XCTAssertEqual(DiskFormatter.format(plan, typed: typed, as: .apfs, name: "X", run: fake.runner), "输入的名称和硬盘不一致")
        }
        XCTAssertEqual(fake.changes, [])
    }

    func testNewNamesAreChecked() throws {
        let plan = try plan()
        for name in ["", "  ", "-noEFI", "%noformat%", "a/b", "a:b", "a\nb", ".x"] {
            XCTAssertNotNil(DiskFormatter.format(plan, typed: "Backup", as: .apfs, name: name, run: fake.runner), name)
        }
        XCTAssertNotNil(FormatKind.exfat.problem(name: "123456789012"))
        XCTAssertNil(FormatKind.exfat.problem(name: "移动硬盘"))
        XCTAssertEqual(fake.changes, [])
    }

    /// 确认之后盘被换过：标识还是 disk7，但容量、卷编号或者整块盘不一样了
    func testSwappedDiskAborts() throws {
        for change in ["size", "volume", "partition", "gone"] {
            let fake = FakeDiskutil(), plan = try XCTUnwrap(DiskFormatter.plan("disk7", run: fake.runner))
            let disk = fake.list.firstIndex { $0["DeviceIdentifier"] as? String == "disk7" }!
            let box = fake.list.firstIndex { $0["DeviceIdentifier"] as? String == "disk10" }!
            switch change {
            case "size": fake.list[disk]["Size"] = 1001; fake.info["disk7"]!["Size"] = 1001
            case "volume": fake.list[box]["APFSVolumes"] = [["DeviceIdentifier": "disk10s1", "VolumeName": "Backup", "VolumeUUID": "OTHER"]]
            case "partition": fake.list[disk]["Partitions"] = [["DeviceIdentifier": "disk7s2", "Content": "Apple_APFS", "DiskUUID": "P9"]]
            default: fake.info["disk7"] = nil
            }
            let result = try XCTUnwrap(DiskFormatter.format(plan, typed: "Backup", as: .apfs, name: "X", run: fake.runner))
            XCTAssertTrue(result.hasSuffix("没有格式化"), "\(change)：\(result)")
            XCTAssertEqual(fake.changes, [], change)
        }
    }

    /// 卸下之后、清空之前换的盘也要认出来
    func testSwapDuringUnmountAborts() throws {
        let plan = try plan()
        fake.on["unmountDisk"] = { [fake] in
            let i = fake.list.firstIndex { $0["DeviceIdentifier"] as? String == "disk10" }!
            fake.list[i]["APFSVolumes"] = [["DeviceIdentifier": "disk10s1", "VolumeName": "Backup", "VolumeUUID": "OTHER"]]
        }
        XCTAssertEqual(DiskFormatter.format(plan, typed: "Backup", as: .apfs, name: "X", run: fake.runner), "硬盘和确认时不一样，没有格式化")
        XCTAssertFalse(fake.changes.contains { $0[0] == "eraseDisk" })
    }

    func testDiskHoldingMovedItemsIsRefused() throws {
        let before = try plan()
        try MovedItems.add(MovedItem(home: "a", volume: "BBBB", volumeName: "Second", inside: "Mac/a", bytes: 5, date: .now))
        let now = try plan()
        XCTAssertEqual(now.moved.map(\.home), ["a"])
        XCTAssertEqual(now.refusal, "1 项搬来的内容只在这块盘上，格式化后会丢失。先搬回电脑。")
        // 打开确认页之后才搬过去的，也要拦住
        XCTAssertEqual(DiskFormatter.format(before, typed: "Backup", as: .apfs, name: "X", run: fake.runner), now.refusal)
        XCTAssertEqual(fake.changes, [])
        XCTAssertNil(refusal("disk6"), "别的盘不受影响")

        try Data("坏".utf8).write(to: URL(fileURLWithPath: LinkStore.file))
        XCTAssertEqual(refusal("disk7"), "读不出搬走项目的记录，不知道会丢失什么")
    }

    func testOtherTiesAreRefused() throws {
        XCTAssertEqual(DiskFormatter.plan("disk7", pinned: ["BBBB"], run: fake.runner)?.refusal, "有应用的数据放在这块盘上，格式化后会丢失。")
        // 手工建的、没有记录的链接
        try fm.createDirectory(atPath: home + "/Developer/x", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: home + "/Developer/x/models", withDestinationPath: "/Volumes/Backup/Archive/models")
        XCTAssertEqual(refusal("disk7"), "电脑上还有 1 个链接指向这块盘，格式化后内容会丢失。")
        try fm.removeItem(atPath: home + "/Developer/x/models")
        // 搬到一半的
        let item = MovedItem(home: "a", volume: "AAAA", volumeName: "Backup", inside: "Mac/a", bytes: 5, date: .now)
        try MoveJournal(id: "1", direction: .out, item: item, mount: "/Volumes/Backup", inode: 1).save()
        XCTAssertEqual(refusal("disk7"), "有内容搬到一半，还没收尾")
    }

    func testFormatStopsWhenBusy() throws {
        let plan = try plan()
        fake.answers["unmountDisk"] = CommandOutput(status: 1, error: "Unmount was dissented by PID 42 (/Applications/Some App.app/Contents/MacOS/x)")
        XCTAssertEqual(DiskFormatter.format(plan, typed: "Backup", as: .apfs, name: "X", run: fake.runner), "Some App正在使用，没有格式化")
        XCTAssertFalse(fake.changes.contains { $0[0] == "eraseDisk" })
    }

    // MARK: 推出

    func testEjectNamesTheProgram() throws {
        let disk = try XCTUnwrap(Disks.external(fake.runner)?.first)
        XCTAssertNil(DiskEject.eject(disk, run: fake.runner))
        XCTAssertEqual(fake.changes, [["eject", "disk7"]])

        fake.lsof = "p999991\ncvim\nn/Volumes/Backup/a.txt\np999992\ncmds\nn/Volumes/Backup\np999993\ncFinder\nn/Volumes/Backup\n"
        XCTAssertEqual(DiskEject.eject(disk, run: fake.runner), "vim正在使用")
        XCTAssertEqual(fake.changes.count, 1, "有程序在用就不去推")

        fake.lsof = "p1\ncx\nn/other\n"
        fake.answers["eject"] = CommandOutput(status: 1, data: Data("Unmount was dissented by PID 9 (/usr/bin/tail)\n".utf8))
        XCTAssertEqual(DiskEject.eject(disk, run: fake.runner), "tail正在使用")
        XCTAssertFalse(fake.calls.joined().contains("force"), "不强制推出")
    }

    func testOpenFilesParsing() {
        // 没有语言设置时，lsof 把中文和反斜杠写成转义
        let out = OpenFiles.parse(Data("p12\ncnode\nn/Users/me/\\xe4\\xb8\\xad\\xe6\\x96\\x87/a\\\\b\nn->0x1\np13\nczsh\nn/x\n".utf8))
        XCTAssertEqual(out.map(\.path), ["/Users/me/中文/a\\b", "/x"])
        XCTAssertEqual(out.map(\.command), ["node", "zsh"])
        XCTAssertNil(OpenFiles.read(CommandRunner { _, _ in CommandOutput(status: 1) }), "查不到不能当作没人用")
        let files = OpenFiles(entries: [.init(pid: 999991, command: "vim", path: "/a/bc"), .init(pid: getpid(), command: "me", path: "/a/b/x"),
                                        .init(pid: 999992, command: "NotificationCenter", path: "/a/b"), .init(pid: 999993, command: "UserEventAgent", path: "/a/b")])
        XCTAssertEqual(files.programs(in: ["/a/b"]), [], "名字只是开头相同的不算，自己和只在监视的系统程序也不算")
        XCTAssertEqual(files.programs(in: ["/a/bc"]), ["vim"])
    }
}
