import Foundation

/// 开机自启：一个 LaunchAgent plist，App 和命令行共用。
public enum LoginItem {
    public static let label = "com.sweep.menubar"
    public static var plistPath: String { Paths.home + "/Library/LaunchAgents/\(label).plist" }
    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistPath) }

    /// KeepAlive 只在崩溃时拉起；用户自己退出就不再启动
    @discardableResult
    public static func install(executable: String) -> Bool {
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false]
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        else { return false }
        let dir = (plistPath as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return (try? data.write(to: URL(fileURLWithPath: plistPath), options: .atomic)) != nil
    }

    /// 0.1 写的是 KeepAlive = true，退出后会被立刻拉起。改成只在崩溃时拉起，启动路径不变。
    public static func migrate() {
        guard let data = FileManager.default.contents(atPath: plistPath),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["KeepAlive"] as? Bool == true,
              let executable = (plist["ProgramArguments"] as? [String])?.first else { return }
        install(executable: executable)
    }

    public static func uninstall() {
        try? FileManager.default.removeItem(atPath: plistPath)
    }

    /// 让 launchd 立刻加载 / 卸下。卸下会结束由它启动的进程，所以 App 关掉自启时不调。
    @discardableResult
    public static func launchctl(_ args: String...) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}
