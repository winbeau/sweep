import Foundation

public struct CommandOutput: Sendable {
    public let status: Int32
    public let data: Data
    public let error: String

    public init(status: Int32, data: Data = Data(), error: String = "") {
        self.status = status; self.data = data; self.error = error
    }

    var text: String { String(decoding: data, as: UTF8.self) }
}

/// 执行系统命令的唯一出口。测试时换成假的，既能检查参数，又保证碰不到真硬盘。
public struct CommandRunner: Sendable {
    let run: @Sendable (_ tool: String, _ arguments: [String]) -> CommandOutput

    public init(_ run: @escaping @Sendable (String, [String]) -> CommandOutput) { self.run = run }

    static let diskutilPath = "/usr/sbin/diskutil", lsofPath = "/usr/sbin/lsof"

    func diskutil(_ arguments: String...) -> CommandOutput { run(Self.diskutilPath, arguments) }

    func plist(_ arguments: String...) -> [String: Any]? {
        let out = run(Self.diskutilPath, arguments)
        guard out.status == 0 else { return nil }
        return try? PropertyListSerialization.propertyList(from: out.data, format: nil) as? [String: Any]
    }

    public static let live = CommandRunner { tool, arguments in
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C", "HOME": NSHomeDirectory()]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        guard (try? p.run()) != nil else { return CommandOutput(status: -1) }
        // 网络盘没响应时 lsof 会一直卡住，等够了就当作查不到。格式化要多久说不准，中途也不能打断。
        let limit = DispatchWorkItem { p.terminate() }
        if arguments.first != "eraseDisk" { DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: limit) }
        // 两个管道要同时读，只读一个时另一个写满了就会互相等
        let errors = Later { err.fileHandleForReading.readDataToEndOfFile() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let message = errors.value
        p.waitUntilExit()
        limit.cancel()
        return CommandOutput(status: p.terminationReason == .exit ? p.terminationStatus : -1, data: data,
                             error: String(decoding: message, as: UTF8.self))
    }
}

/// 此刻各个程序打开着哪些文件。只看得到本用户的程序。
struct OpenFiles {
    struct Entry { let pid: pid_t; let command: String; let path: String }
    let entries: [Entry]

    /// 查不到时返回 nil，调用的地方要当作「可能有人在用」
    static func read(_ run: CommandRunner) -> OpenFiles? {
        // 不加 -nP 会去查每个网络连接的域名，要卡很久
        let out = run.run(CommandRunner.lsofPath, ["-nP", "-Fpcn"])
        let entries = parse(out.data)
        return entries.isEmpty ? nil : OpenFiles(entries: entries)
    }

    static func parse(_ data: Data) -> [Entry] {
        var pid: pid_t = 0, command = "", out: [Entry] = []
        for line in data.split(separator: 10) {
            let value = line.dropFirst()
            switch line.first {
            case UInt8(ascii: "p"): pid = pid_t(String(decoding: value, as: UTF8.self)) ?? 0; command = ""
            case UInt8(ascii: "c"): command = unescape(value)
            case UInt8(ascii: "n") where value.first == UInt8(ascii: "/"): out.append(Entry(pid: pid, command: command, path: unescape(value)))
            default: break
            }
        }
        return out
    }

    /// 从访达启动的程序没有语言设置，lsof 会把中文写成 \xe4\xb8 这样，要还原回来才对得上路径
    static func unescape(_ raw: Data.SubSequence) -> String {
        guard raw.contains(92) else { return String(decoding: raw, as: UTF8.self) }
        var bytes: [UInt8] = [], i = raw.startIndex
        while i < raw.endIndex {
            guard raw[i] == 92, i + 1 < raw.endIndex else { bytes.append(raw[i]); i += 1; continue }
            if raw[i + 1] == UInt8(ascii: "x"), i + 3 < raw.endIndex,
               let byte = UInt8(String(decoding: raw[(i + 2)...(i + 3)], as: UTF8.self), radix: 16) {
                bytes.append(byte); i += 4
            } else {
                let plain: [UInt8: UInt8] = [UInt8(ascii: "n"): 10, UInt8(ascii: "t"): 9, UInt8(ascii: "r"): 13, UInt8(ascii: "b"): 8, UInt8(ascii: "f"): 12]
                bytes.append(plain[raw[i + 1]] ?? raw[i + 1]); i += 2
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// 系统里只是在看着文件夹变化的程序，几乎每个文件夹都有，不算在用
    static let watchers: Set<String> = [
        "mds", "mds_stores", "mdworker", "mdworker_shared", "mdsync", "fseventsd", "Finder", "NotificationCenter", "UserEventAgent",
        "QuickLookUIService", "QuickLookSatellite", "com.apple.appkit.xpc.openAndSavePanelService"
    ]
    /// lsof 给的名字可能被截短
    static func isWatcher(_ command: String) -> Bool {
        watchers.contains { $0 == command || command.count >= 15 && $0.hasPrefix(command) }
    }

    /// 哪些程序打开着这些位置里的东西，自己不算
    func programs(in paths: [String]) -> [String] {
        let own = getpid()
        var names: [String] = []
        for e in entries where e.pid != own {
            guard paths.contains(where: { e.path == $0 || e.path.hasPrefix($0 + "/") }), !Self.isWatcher(e.command) else { continue }
            let name = Self.name(of: e.pid) ?? e.command
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// 应用里的各种辅助程序都叫应用的名字，别的程序用可执行文件的名字
    static func name(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? name(ofProgram: String(decoding: buffer.prefix(Int(length)), as: UTF8.self)) : nil
    }

    static func name(ofProgram path: String) -> String {
        let parts = path.split(separator: "/")
        if let app = parts.first(where: { $0.hasSuffix(".app") }) { return String(app.dropLast(4)) }
        return parts.last.map(String.init) ?? path
    }
}
