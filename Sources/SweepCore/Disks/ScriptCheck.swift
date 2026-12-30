import Foundation

/// 有的脚本用改名把下载文件夹里的文件收进来。改名只在同一个卷里有效，搬到别的盘后就会失败。
enum ScriptCheck {
    static let reason = "有脚本从下载文件夹移动文件"

    private static let extensions: Set<String> = ["py", "sh", "zsh", "bash", "command", "js", "mjs", "cjs", "ts", "rb", "pl", "swift", "go", "lua"]
    private static let skipped: Set<String> = ["node_modules", "site-packages", "venv", "target", "build", "dist", "Pods", "vendor"]
    private static let shells: Set<String> = ["sh", "zsh", "bash", "command"]
    private static let limit = 3000

    /// 有脚本同时提到下载文件夹和改名。脚本太多没看完时当作没有，确认时还有一句提醒
    static func movesFiles(_ root: String) -> Bool {
        var stack = [root], read = 0
        while let dir = stack.popLast() {
            for child in Links.children(dir) where !child.name.hasPrefix(".") {
                let path = dir + "/" + child.name
                if child.type == DT_DIR, !skipped.contains(child.name) { stack.append(path); continue }
                let ext = (child.name as NSString).pathExtension.lowercased()
                guard child.type == DT_REG, extensions.contains(ext) else { continue }
                read += 1
                if read > limit { return false }
                if let text = head(path), mentions(text, shell: shells.contains(ext)) { return true }
            }
        }
        return false
    }

    private static func head(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        return (try? h.read(upToCount: 512 * 1024)).map { String(decoding: $0, as: UTF8.self) }
    }

    static func mentions(_ text: String, shell: Bool) -> Bool {
        guard text.contains("Downloads") else { return false }
        if ["rename(", "renameSync(", "shutil.move(", "os.replace(", "moveItem(", "move_file"].contains(where: text.contains) { return true }
        return shell && text.range(of: #"(^|[\s;&|])mv\s"#, options: .regularExpression) != nil
    }
}
