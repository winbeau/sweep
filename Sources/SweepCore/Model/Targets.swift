import Foundation

/// 目标注册表：数据，不是代码。加一个目标 = 加一条记录。
public enum Targets {

    public static let registry: [CleanupTarget] = [
        // ── 可回收：缓存 ──────────────────────────────────────────────
        .init(id: "go-build", title: "Go 编译缓存", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Caches/go-build",
              note: "下次编译自动重建", deletesContents: false),
        .init(id: "uv", title: "uv 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/.cache/uv",
              note: "Python 包，用到时重新下载", deletesContents: false),
        .init(id: "homebrew", title: "Homebrew 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Caches/Homebrew",
              note: "旧版本和下载过的安装包", deletesContents: false),
        .init(id: "npm", title: "npm 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/.npm", note: "装依赖时重新下载", deletesContents: false),
        .init(id: "pip", title: "pip 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Caches/pip", note: "装依赖时重新下载", deletesContents: false),
        .init(id: "chrome-cache", title: "Chrome 缓存", tier: .reclaimable, category: "浏览器",
              template: "~/Library/Caches/Google", note: "网页缓存，不含登录态", deletesContents: false),
        .init(id: "wechat-cache", title: "微信应用缓存", tier: .reclaimable, category: "应用",
              template: "~/Library/Caches/com.tencent.xinWeChat", note: "不含聊天记录", deletesContents: false),
        .init(id: "claude-vm", title: "Claude 虚拟机镜像", tier: .reclaimable, category: "应用",
              template: "~/Library/Application Support/Claude/vm_bundles",
              note: "Cowork 虚拟机，下次用会重新下载", deletesContents: false,
              requiresQuit: "com.anthropic.claudefordesktop",
              hint: "用一次 Cowork 就会重新下载"),
        .init(id: "xcode-derived", title: "Xcode 编译产物", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Developer/Xcode/DerivedData",
              note: "下次打开项目时重建索引", deletesContents: false),
        .init(id: "gradle", title: "Gradle 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/.gradle", note: "安卓构建缓存，下次构建重新下载", deletesContents: false),
        .init(id: "cargo-registry", title: "Cargo 下载缓存", tier: .reclaimable, category: "开发工具",
              template: "~/.cargo/registry", note: "crates.io 源码，编译时重新下载", deletesContents: false),

        // ── 一次性 ────────────────────────────────────────────────────
        // 这两个会重新生成，但里面的数据不会回来，所以不算缓存
        .init(id: "colima", title: "colima 虚拟机", tier: .oneTime, category: "开发工具",
              template: "~/.colima", note: "容器、镜像和数据卷会一起删掉", deletesContents: false),
        .init(id: "android-avd", title: "安卓模拟器", tier: .oneTime, category: "开发工具",
              template: "~/.android/avd", note: "模拟器和里面装过的东西", deletesContents: false,
              hint: "开一次模拟器就会重新生成"),
        .init(id: "trash", title: "废纸篓", tier: .oneTime, category: "系统",
              template: "~/.Trash", note: "清空后找不回来", deletesContents: true),

        // ── 常驻大件（只读展示）──────────────────────────────────────
        .init(id: "wechat-data", title: "微信聊天文件", tier: .resident, category: "常驻",
              template: "~/Library/Containers/com.tencent.xinWeChat",
              note: "聊天里的图片、视频和文件", deletesContents: false),
        .init(id: "papers", title: "Papers 文件夹", tier: .resident, category: "常驻",
              template: "~/Papers", note: "论文与权重", deletesContents: false),
        .init(id: "applications", title: "已安装的应用", tier: .resident, category: "常驻",
              template: "/Applications", note: "不用的应用可以自己卸载", deletesContents: false)
    ]

    /// 动态发现：各个 Rust 项目的 target/debug，一次编译就能吃掉几十 GB。
    /// 逐层并行列目录，跳过隐藏目录、node_modules，也不钻进 target 里面。
    public static func rustDebugTargets(root: String = "~/Developer", maxDepth: Int = 4) -> [CleanupTarget] {
        var level = [Paths.expand(root)]
        var found: [String] = []
        for _ in 0...maxDepth where !level.isEmpty {
            let current = level
            var next = [[String]](repeating: [], count: current.count)
            next.withUnsafeMutableBufferPointer { out in
                let slots = Slots(out)
                DispatchQueue.concurrentPerform(iterations: current.count) { i in
                    slots.base[i] = subdirectories(current[i])
                }
            }
            level = []
            for (i, names) in next.enumerated() {
                for name in names {
                    let path = current[i] + "/" + name
                    if name == "target" {
                        if isDirectory(path + "/debug") { found.append(path + "/debug") }
                    } else if name != "node_modules" {
                        level.append(path)
                    }
                }
            }
        }
        return found.sorted().map { path in
            CleanupTarget(
                id: "rust-debug:" + path,
                title: projectName(path),
                tier: .reclaimable, category: "Rust", template: path,
                note: "调试编译产物，下次编译重建",
                hint: "想少占一点：在 Cargo 的 dev profile 里设 incremental = false",
                group: "Rust 编译产物")
        }
    }

    /// 下载目录里的安装包，一个文件一条。只认这些后缀，目录里的其它东西一概不碰。
    static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "xip", "iso", "zip"]

    public static func installerTargets(root: String = "~/Downloads") -> [CleanupTarget] {
        let dir = Paths.expand(root)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        return names.sorted().compactMap { name in
            let path = dir + "/" + name
            guard !name.hasPrefix("."),
                  installerExtensions.contains((name as NSString).pathExtension.lowercased()),
                  isRegularFile(path) else { return nil }
            return CleanupTarget(
                id: "installers", title: name, tier: .oneTime, category: "下载", template: path,
                note: "装完通常就没用了", group: "下载的安装包")
        }
    }

    /// …/myapp/src-tauri/target/debug → myapp/src-tauri
    private static func projectName(_ debugDir: String) -> String {
        let parts = debugDir.split(separator: "/").dropLast(2).map(String.init)
        guard let last = parts.last else { return debugDir }
        let generic: Set<String> = ["src-tauri", "rust", "core", "backend", "native", "crates"]
        return generic.contains(last) && parts.count > 1 ? parts[parts.count - 2] + "/" + last : last
    }

    private static func subdirectories(_ dir: String) -> [String] {
        guard let d = opendir(dir) else { return [] }
        defer { closedir(d) }
        var out: [String] = []
        while let e = readdir(d) {
            guard e.pointee.d_type == UInt8(DT_DIR), e.pointee.d_name.0 != 46 /* . */ else { continue }
            out.append(withUnsafePointer(to: &e.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) }
            })
        }
        return out
    }

    private static func mode(_ path: String) -> mode_t {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_mode & S_IFMT : 0
    }
    private static func isDirectory(_ path: String) -> Bool { mode(path) == S_IFDIR }
    private static func isRegularFile(_ path: String) -> Bool { mode(path) == S_IFREG }
}

/// concurrentPerform 的每个下标各写各的格子
private struct Slots: @unchecked Sendable {
    let base: UnsafeMutableBufferPointer<[String]>
    init(_ base: UnsafeMutableBufferPointer<[String]>) { self.base = base }
}
