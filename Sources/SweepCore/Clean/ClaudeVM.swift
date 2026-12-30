import Foundation

/// Claude 的虚拟机文件夹里，镜像能重新下载，会话数据删了就没了，两样混在一起放。
/// 所以不能整个删，只删认得出名字的镜像；认不出的都留着。
enum ClaudeVM {
    static let targetID = "claude-vm"
    static let folder = "Library/Application Support/Claude/vm_bundles"
    private static let images = ["rootfs.img", "initrd", "vmlinuz"]
    /// 镜像本身、压缩包，以及各自记录来源的小文件
    private static let names = Set(images.flatMap { [$0, $0 + ".zst", ".\($0).origin", ".\($0).zst.origin"] })

    /// 正好是 vm_bundles/某个.bundle/镜像
    static func isImage(_ rel: String) -> Bool {
        guard rel.hasPrefix(folder + "/") else { return false }
        let parts = rel.dropFirst(folder.count + 1).split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0].hasSuffix(".bundle") && names.contains(String(parts[1]))
    }

    /// 可以删的那些文件。看目标编号而不看存下来的扫描结果：旧版本存的那份是整个文件夹
    static func files(of target: CleanupTarget) -> [String]? {
        guard target.id == targetID else { return nil }
        let root = Paths.home + "/" + folder
        return Projects.subdirectories(root).sorted().flatMap { bundle in
            Links.children(root + "/" + bundle).filter { $0.type == DT_REG && isImage("\(folder)/\(bundle)/\($0.name)") }
                .map { "\(root)/\(bundle)/\($0.name)" }.sorted()
        }
    }
}
