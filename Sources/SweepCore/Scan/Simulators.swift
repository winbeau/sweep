import Foundation

/// 模拟器的系统镜像，一份约 8 GB。放在系统目录里，只能请 simctl 删，不能直接动文件。
/// Xcode 选用的那份不列出来，删了会影响正常开发。
enum Simulators {
    struct Runtime: Equatable, Sendable {
        let uuid: String
        let title: String
        let path: String
        let bytes: Int64
        let devices: Int
        let booted: Bool
    }

    static let group = "模拟器镜像"

    static func target(_ r: Runtime) -> CleanupTarget {
        CleanupTarget(id: "simulator:" + r.uuid, title: r.title, tier: .refetch, category: "开发工具", template: r.path,
                      note: r.devices > 0 ? "\(r.devices) 个模拟器在用" : "没有模拟器在用", group: group, simulator: r.uuid)
    }

    // MARK: 查询

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: [Runtime]?

    /// 查一次约 0.3 秒，还会唤醒模拟器服务，所以打开面板时的快速刷新沿用上次的结果
    static func list(fresh: Bool) -> [Runtime] {
        guard Paths.homeOverride == nil else { return [] }
        if !fresh, let old = lock.withLock({ cached }) { return old }
        let new = query()
        lock.withLock { cached = new }
        return new
    }

    private static func query() -> [Runtime] {
        guard let runtimes = simctl("runtime", "list", "-j").output,
              let matches = simctl("runtime", "match", "list", "-j").output,
              let devices = simctl("list", "devices", "-j").output else { return [] }
        return parse(runtimes: runtimes, matches: matches, devices: devices)
    }

    static func parse(runtimes: Data, matches: Data, devices: Data) -> [Runtime] {
        func object(_ d: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:] }
        let chosen = Set(object(matches).values.compactMap { ($0 as? [String: Any])?["chosenRuntimeBuild"] as? String })
        guard !chosen.isEmpty else { return [] }   // 不知道 Xcode 用哪份时，一份也不给删
        let byRuntime = object(devices)["devices"] as? [String: [[String: Any]]] ?? [:]
        return object(runtimes).values.compactMap { value -> Runtime? in
            guard let r = value as? [String: Any], r["state"] as? String == "Ready", r["deletable"] as? Bool == true,
                  let uuid = r["identifier"] as? String, UUID(uuidString: uuid) != nil,
                  let build = r["build"] as? String, !chosen.contains(build),
                  let version = r["version"] as? String, let path = r["path"] as? String,
                  let id = r["runtimeIdentifier"] as? String, let bytes = r["sizeBytes"] as? NSNumber else { return nil }
            // …SimRuntime.iOS-27-2-iPhone19-4：平台、版本，后面可能还有只给某个机型用的标记
            let parts = (id.split(separator: ".").last ?? "").split(separator: "-").map(String.init)
            let model = parts.dropFirst(1 + version.split(separator: ".").count).joined(separator: ",")
            let own = byRuntime[id] ?? []
            return Runtime(uuid: uuid, title: "\(parts.first ?? "iOS") \(version)" + (model.isEmpty ? "（\(build)）" : " · \(model) 专用"),
                           path: path, bytes: bytes.int64Value, devices: own.count,
                           booted: own.contains { $0["state"] as? String != "Shutdown" })
        }.sorted { $0.title < $1.title }
    }

    // MARK: 删除

    /// 返回失败原因；nil 表示成功
    static func delete(_ uuid: String, dryRun: Bool) -> String? {
        guard let now = list(fresh: true).first(where: { $0.uuid == uuid }) else { return "镜像已不在，或正被 Xcode 选用" }
        if now.booted { return "模拟器正在运行" }
        if dryRun { return nil }
        let result = simctl("runtime", "delete", uuid)
        return result.output != nil ? nil : result.error.isEmpty ? "simctl 未能删除" : result.error
    }

    /// 直接找 Xcode 里的 simctl。不用 xcrun：没装开发工具时它会弹窗要求安装。
    private static func simctl(_ args: String...) -> (output: Data?, error: String) {
        let selected = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")
        let tool = (selected ?? "/Applications/Xcode.app/Contents/Developer") + "/usr/bin/simctl"
        guard FileManager.default.fileExists(atPath: "/Library/Developer/CoreSimulator"),
              FileManager.default.isExecutableFile(atPath: tool) else { return (nil, "") }
        let p = Process(), out = Pipe(), err = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = out
        p.standardError = err
        guard (try? p.run()) != nil else { return (nil, "") }
        // 模拟器服务偶尔会卡住，不能让扫描跟着等
        let timeout = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        timeout.cancel()
        return (p.terminationStatus == 0 ? data : nil, message.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
