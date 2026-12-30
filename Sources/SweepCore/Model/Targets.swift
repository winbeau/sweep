import Foundation

/// 目标注册表：数据，不是代码。加一个目标 = 加一条记录。
public enum Targets {

    public static let registry: [CleanupTarget] = [
        // ── 可回收：缓存 ──────────────────────────────────────────────
        .init(id: "go-build", title: "Go 编译缓存", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Caches/go-build",
              note: "", deletesContents: false),
        .init(id: "uv", title: "uv 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/.cache/uv",
              note: "", deletesContents: false),
        .init(id: "homebrew", title: "Homebrew 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Caches/Homebrew",
              note: "", deletesContents: false),
        .init(id: "npm", title: "npm 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/.npm", note: "", deletesContents: false),
        .init(id: "pip", title: "pip 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Caches/pip", note: "", deletesContents: false),
        .init(id: "chrome-cache", title: "Chrome 缓存", tier: .reclaimable, category: "浏览器",
              template: "~/Library/Caches/Google", note: "不影响登录状态", deletesContents: false),
        .init(id: "wechat-cache", title: "微信应用缓存", tier: .reclaimable, category: "应用",
              template: "~/Library/Caches/com.tencent.xinWeChat", note: "不含聊天记录", deletesContents: false),
        .init(id: "claude-vm", title: "Claude 虚拟机镜像", tier: .reclaimable, category: "应用",
              template: "~/Library/Application Support/Claude/vm_bundles",
              note: "保留会话数据，使用时重新下载其余部分", deletesContents: false,
              requiresQuit: "com.anthropic.claudefordesktop",
              hint: "保留会话数据，使用时重新下载其余部分"),
        .init(id: "xcode-derived", title: "Xcode 编译产物", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Developer/Xcode/DerivedData",
              note: "", deletesContents: false),
        .init(id: "gradle", title: "Gradle 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/.gradle", note: "", deletesContents: false),
        .init(id: "cargo-registry", title: "Cargo 下载缓存", tier: .reclaimable, category: "开发工具",
              template: "~/.cargo/registry", note: "", deletesContents: false),
        .init(id: "swiftpm-cache", title: "SwiftPM 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Caches/org.swift.swiftpm", note: ""),
        .init(id: "pnpm-cache", title: "pnpm 缓存", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Caches/pnpm", note: ""),
        .init(id: "electron-cache", title: "Electron 下载缓存", tier: .reclaimable, category: "开发工具",
              template: "~/Library/Caches/electron", note: ""),
        .init(id: "lark-cache", title: "飞书缓存", tier: .reclaimable, category: "应用",
              template: "~/Library/Caches/LarkShell", note: "不含聊天记录", requiresQuit: "com.electron.lark"),

        // ── 要重新下载 ────────────────────────────────────────────────
        .init(id: "playwright", title: "Playwright 浏览器", tier: .refetch, category: "开发工具",
              template: "~/Library/Caches/ms-playwright", note: ""),

        // ── 一次性 ────────────────────────────────────────────────────
        // 这两个会重新生成，但里面的数据不会回来，所以不算缓存
        .init(id: "colima", title: "colima 虚拟机", tier: .oneTime, category: "开发工具",
              template: "~/.colima", note: "包含容器、镜像和数据卷", deletesContents: false),
        .init(id: "android-avd", title: "Android 模拟器", tier: .oneTime, category: "开发工具",
              template: "~/.android/avd", note: "包含已安装的应用和数据", deletesContents: false,
              hint: "启动模拟器时重新生成"),
        .init(id: "trash", title: "废纸篓", tier: .oneTime, category: "系统",
              template: "~/.Trash", note: "", deletesContents: true),

        // ── 常驻大件（只读展示）──────────────────────────────────────
        .init(id: "wechat-data", title: "微信", tier: .resident, category: "常驻",
              template: "~/Library/Containers/com.tencent.xinWeChat",
              note: "", deletesContents: false),
        .init(id: "papers", title: "Papers 文件夹", tier: .resident, category: "常驻",
              template: "~/Papers", note: "", deletesContents: false),
        .init(id: "applications", title: "应用程序", tier: .resident, category: "常驻",
              template: "/Applications", note: "", deletesContents: false)
    ]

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
                note: "", group: "下载的安装包")
        }
    }

    private static func mode(_ path: String) -> mode_t {
        var st = stat()
        return lstat(path, &st) == 0 ? st.st_mode & S_IFMT : 0
    }
    private static func isRegularFile(_ path: String) -> Bool { mode(path) == S_IFREG }
}
