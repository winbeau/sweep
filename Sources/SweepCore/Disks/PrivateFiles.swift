import Foundation

/// 本机认一认文件夹里有没有合同、证件这类丢了很难补的东西。只看名字和类型，不打开文件。
/// 宁可多认几个：认错了只是留在 Mac，用户还可以自己勾。
enum PrivateFiles {
    static let reason = "可能有合同或证件"

    private static let chinese = [
        "合同", "协议", "证件", "身份证", "户口", "护照", "签证", "驾照", "驾驶证", "行驶证", "证书", "证明", "毕业证", "学位", "成绩单", "录取", "录用",
        "发票", "报销", "工资", "社保", "公积金", "银行", "流水", "对账", "贷款", "税", "保单", "保险", "简历", "病历", "体检", "处方", "诊断", "公证", "房产", "房本"
    ]
    private static let english: Set<String> = [
        "contract", "contracts", "agreement", "agreements", "passport", "passports", "visa", "invoice", "invoices", "receipt", "receipts",
        "resume", "resumes", "certificate", "certificates", "diploma", "payslip", "payslips", "salary", "tax", "taxes", "insurance", "medical", "prescription"
    ]
    static let documents: Set<String> = FileLister.officeExtensions.union(["ofd", "csv", "eml"])
    /// 扫描和拍照的证件多半是图片
    private static let scans: Set<String> = ["jpg", "jpeg", "png", "heic", "tif", "tiff", "zip", "rar", "7z"]

    static func matches(_ name: String) -> Bool {
        if chinese.contains(where: name.contains) { return true }
        // 英文要整个词对上，不然 taxonomy 也会算
        return !english.isDisjoint(with: name.lowercased().split { !$0.isASCII || !$0.isLetter }.map(String.init))
    }

    static func isDocument(_ ext: String) -> Bool { documents.contains(ext) }
    static func canBePrivate(_ ext: String) -> Bool { documents.contains(ext) || scans.contains(ext) }
}

/// 一个文件夹里看到了什么
struct FolderFacts {
    /// 最近一次写入
    var newest: Int64 = 0
    var files = 0
    var documents = 0
    /// 名字像合同、证件的
    var isPrivate = false
    /// 挑几个文件名，文档优先
    var samples: [String] = []

    /// 一半以上是文档，但看不出是什么
    var isMostlyDocuments: Bool { documents >= 5 && documents * 2 >= files }

    static let sampleCount = 8

    mutating func add(_ other: FolderFacts) {
        newest = max(newest, other.newest)
        files += other.files
        documents += other.documents
        isPrivate = isPrivate || other.isPrivate
        samples = Self.pick(samples + other.samples)
    }

    static func pick(_ names: [String]) -> [String] {
        func rank(_ n: String) -> Int { PrivateFiles.isDocument((n as NSString).pathExtension.lowercased()) ? 0 : 1 }
        return Array(names.sorted { (rank($0), $0) < (rank($1), $1) }.prefix(sampleCount))
    }

    static func read(_ paths: [String]) -> [FolderFacts] {
        let parts = TreeWalker.walk(roots: paths) { FactsVisitor(roots: paths) }
        return paths.enumerated().map { i, path in
            var all = parts.reduce(into: FolderFacts()) { $0.add($1.facts[i]) }
            let name = (path as NSString).lastPathComponent
            if FileKind.of(path) == .file {
                let ext = (name as NSString).pathExtension.lowercased()
                all = FolderFacts(files: 1, documents: PrivateFiles.isDocument(ext) ? 1 : 0, isPrivate: PrivateFiles.canBePrivate(ext) && PrivateFiles.matches(name))
            } else if PrivateFiles.matches(name) { all.isPrivate = true }
            if all.newest == 0 { all.newest = Int64(Links.modified(path).timeIntervalSince1970) }
            return all
        }
    }
}

private struct FactsVisitor: TreeVisitor {
    let roots: [String]
    private(set) var facts: [FolderFacts]
    private var names: [String] = []

    init(roots: [String]) { self.roots = roots; facts = Array(repeating: FolderFacts(), count: roots.count) }

    mutating func file(root: Int, entry: RawEntry) {
        guard entry.isRegular else { return }
        let name = entry.nameString
        if name == ".DS_Store" { return }
        facts[root].newest = max(facts[root].newest, entry.modified)
        if !name.hasPrefix(".") { names.append(name) }
    }

    mutating func endDirectory(root: Int, path: String) {
        defer { names.removeAll(keepingCapacity: true) }
        let inner = path.dropFirst(roots[root].count).split(separator: "/")
        // 依赖和隐藏文件夹里的不是用户自己放的
        guard !names.isEmpty, !inner.contains(where: { $0.hasPrefix(".") || $0 == "node_modules" || $0 == "site-packages" }) else { return }
        var found = FolderFacts(files: names.count), candidates: [String] = []
        for name in names {
            let ext = (name as NSString).pathExtension.lowercased()
            if PrivateFiles.isDocument(ext) { found.documents += 1 }
            if PrivateFiles.canBePrivate(ext) {
                candidates.append(name)
                if !found.isPrivate, PrivateFiles.matches(name) || inner.last.map({ PrivateFiles.matches(String($0)) }) == true { found.isPrivate = true }
            }
        }
        found.samples = FolderFacts.pick(candidates.isEmpty ? Array(names.prefix(FolderFacts.sampleCount)) : candidates)
        facts[root].add(found)
    }
}
