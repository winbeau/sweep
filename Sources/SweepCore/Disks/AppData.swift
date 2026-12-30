import AppKit
import Foundation
import Security

/// 应用自己的数据目录。整个搬走有两个坑：应用开着时会接着写；
/// 自更新把新版从这里改名到「应用程序」，换到别的盘就成了跨卷复制，有的更新程序会因此弄坏应用。
enum AppData {
    /// 这个位置属于哪个应用，返回应用那一层的文件夹名；不是应用数据返回 nil
    static func owner(_ rel: String) -> String? {
        let parts = rel.split(separator: "/").map(String.init)
        let shared = [["library", "application support"], ["library", "caches"], [".local", "share"], [".local", "state"], [".cache"], [".config"]]
        let low = parts.map { $0.lowercased() }
        for root in shared where low.starts(with: root) { return parts.count > root.count ? parts[root.count] : nil }
        guard let first = parts.first, first.hasPrefix("."), first != ".Trash" else { return nil }
        return String(first.dropFirst())
    }

    private static func plain(_ s: some StringProtocol) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// 这个应用正开着。它可能一时没有打开目录里的文件，所以还要按名字认
    static func running(_ rel: String, _ usage: Usage) -> String? {
        guard owner(rel) != nil else { return nil }
        return usage.running.first { matches(rel, $0) }.map { OpenFiles.name(ofProgram: $0.files.first ?? "") }
    }

    /// 这个进程是不是这份数据的主人
    static func matches(_ rel: String, _ r: Usage.Running) -> Bool {
        guard let owner = owner(rel), let program = r.files.first else { return false }
        // com.company.App 这种取最后一段
        let names = Set([plain(owner)] + (owner.split(separator: ".").count > 2 ? [plain(owner.split(separator: ".").last!)] : []))
        let apps = program.split(separator: "/").filter { $0.hasSuffix(".app") }.map { plain($0.dropLast(4)) }
        return !names.isDisjoint(with: apps + [plain(r.name)])
    }

    /// 有没有叫这个名字的沙盒应用。有容器目录还不够，要看应用现在的签名里开没开沙盒
    static func isSandboxedApp(_ name: String) -> Bool {
        let wanted = plain(name)
        guard wanted.count > 3 else { return false }
        return Links.children(Paths.home + "/Library/Containers").contains { child in
            let parts = child.name.split(separator: ".").map(plain)
            guard parts.count > 1, parts.last == wanted || parts.dropFirst().joined() == wanted,
                  let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: child.name) else { return false }
            var code: SecStaticCode?, info: CFDictionary?
            guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
                  SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return true }   // 看不出来就当是
            let rights = (info as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
            return rights?["com.apple.security.app-sandbox"] as? Bool == true
        }
    }

    // MARK: 更新

    private static let updaters = ["updater", "autoupdate", "shipit", "sparkle"]
    private static let stagings = ["update", "upgrade", "pending", "staging", "staged", "installer"]
    private static let packages = [".app", ".zip", ".dmg", ".pkg", ".mpkg", ".xip", ".tar.gz", ".tgz", ".nupkg", ".delta", ".exe"]

    /// 里面有没有更新暂存区或安装器。看名字也看内容，说不准的算有。
    static func hasUpdater(_ root: String) -> Bool {
        let own = (root as NSString).lastPathComponent.lowercased()   // 可能就是从应用数据里拆出来的暂存区
        if updaters.contains(where: own.contains) { return true }
        var stack = [(path: root, staging: stagings.contains(where: own.contains))]
        while let (dir, staging) = stack.popLast() {
            guard FileKind.of(dir) == .directory else { continue }
            guard let handle = opendir(dir) else { return true }   // 看不到里面，当作有
            closedir(handle)
            let children = Links.children(dir)
            if staging, children.allSatisfy({ $0.name == ".DS_Store" }) { return true }   // 更新装完后暂存区是空的，下次还会用
            for child in children {
                let name = child.name.lowercased(), isFolder = child.type == DT_DIR
                if name.hasSuffix(".app") || updaters.contains(where: name.contains) { return true }
                if staging, packages.contains(where: name.hasSuffix) { return true }
                if isFolder, name != ".git" { stack.append((dir + "/" + child.name, staging || stagings.contains(where: name.contains))) }
            }
        }
        return false
    }
}
