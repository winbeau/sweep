import Foundation

struct WeChatTally {
    var total: Int64 = 0
    var byKind: [String: Int64] = [:]
    var suggested: Int64 = 0
    var suggestedCount = 0
    var window: Int64 = 0
    var never: Int64 = 0
    var skippedRecent: Int64 = 0
    var skippedNoOriginal: Int64 = 0
    var skippedOrphan: Int64 = 0
    var skippedShared: Int64 = 0
    var sizes = WeChatSizes()
    var eligible: [WeChatEligible] = []

    mutating func merge(_ o: WeChatTally) {
        total += o.total
        byKind.merge(o.byKind, uniquingKeysWith: +)
        suggested += o.suggested
        suggestedCount += o.suggestedCount
        window += o.window
        never += o.never
        skippedRecent += o.skippedRecent
        skippedNoOriginal += o.skippedNoOriginal
        skippedOrphan += o.skippedOrphan
        skippedShared += o.skippedShared
        sizes.merge(o.sizes)
        eligible += o.eligible
    }
}

/// 逐目录判定。替代文件一定和缩略图、高清图在同一个目录里，
/// 所以一个目录读完就能下结论，不需要先把全部文件攒进内存。
struct WeChatVisitor: TreeVisitor {
    private struct File {
        let name: String
        let size: Int64
        let modified: Int64
        let links: UInt32
    }

    let root: String
    /// 各年龄段的分界，从近到远；第一个是「最近一天不动」
    let cutoffs: [Int64]
    /// 不为 nil 时，把这次要移走的文件收集起来
    let choice: WeChatChoice?
    private(set) var tally = WeChatTally()
    private var files: [File] = []

    init(root: String, now: Int64, choice: WeChatChoice?) {
        self.root = root; self.choice = choice
        cutoffs = WeChatAge.allCases.map { now - Int64($0.rawValue) * 86400 }
    }

    /// nil 表示太新，不动
    private func bucket(_ modified: Int64) -> Int? { cutoffs.lastIndex { modified <= $0 } }

    mutating func file(root: Int, entry: RawEntry) {
        guard entry.isRegular else { return }
        files.append(File(name: entry.nameString, size: entry.length,
                          modified: entry.modified, links: entry.linkCount))
    }

    mutating func endDirectory(root _: Int, path: String) {
        defer { files.removeAll(keepingCapacity: true) }
        guard !files.isEmpty else { return }
        let rel = path.count > root.count ? String(path.dropFirst(root.count + 1)) + "/" : ""
        let rule = Rule(directory: rel)

        var thumbs: [(File, String)] = []
        var siblings: [String: File] = [:]
        if rule.hasReplacements {
            siblings.reserveCapacity(files.count)
            for f in files where f.size > 0 { siblings[f.name] = f }
        }

        for f in files {
            let kind = rule.kind(f.name, rel)
            tally.total += f.size
            tally.byKind[kind, default: 0] += f.size

            guard let category = WeChatCategory.of(kind) else { tally.never += f.size; continue }
            let suggested = WeChatCategory.suggested.contains(category)
            if !suggested { tally.window += f.size }

            // 跳过规则同 wxkit clean.rs
            guard let age = bucket(f.modified) else {
                if suggested { tally.skippedRecent += f.size }
                continue
            }
            if f.links > 1 {
                if suggested { tally.skippedShared += f.size }
                continue
            }
            switch category {
            case .thumb:
                thumbs.append((f, kind))
            case .hd:
                guard WeChat.replacements(rel: f.name, kind: kind).contains(where: { siblings[$0.0] != nil }) else {
                    tally.skippedOrphan += f.size; continue
                }
                accept(f, kind, category, age, rel, nil)
            default:
                accept(f, kind, category, age, rel, nil)
            }
        }
        for (f, kind) in thumbs { judge(thumb: f, kind, rel, siblings) }
    }

    /// 缩略图只在原件留得下来时才移走：原件没了，它就是聊天里仅剩的预览。
    private mutating func judge(thumb f: File, _ kind: String, _ rel: String, _ siblings: [String: File]) {
        let candidates = WeChat.replacements(rel: f.name, kind: kind).compactMap { siblings[$0.0] }
        // 高清图有原图时可能一起被移走，所以只有在没有原图的情况下才算数
        guard let original = candidates.first else { tally.skippedNoOriginal += f.size; return }
        let source: WeChatCategory = kind == "video_thumb" ? .video : .image
        let isOriginal = !original.name.hasSuffix("_h.dat")
        var keepsPreview = false
        if isOriginal, original.links <= 1, let age = bucket(original.modified) {
            tally.sizes.addPreview(of: source, bucket: age, f.size)
            keepsPreview = choice?.moves(source, bucket: age) ?? false
        }
        accept(f, kind, .thumb, 0, rel, rel + original.name, skip: keepsPreview)
    }

    private mutating func accept(_ f: File, _ kind: String, _ category: WeChatCategory, _ age: Int,
                                 _ rel: String, _ replacement: String?, skip: Bool = false) {
        tally.sizes.add(category, bucket: age, f.size)
        if WeChatCategory.suggested.contains(category) {
            tally.suggested += f.size
            tally.suggestedCount += 1
        }
        guard !skip, let choice, choice.moves(category, bucket: age) else { return }
        tally.eligible.append(WeChatEligible(path: root + "/" + rel + f.name, rel: rel + f.name,
                                             bytes: f.size, modified: f.modified, kind: kind, replacement: replacement))
    }

    /// 同一目录里的文件大多同类，目录级判一次就够，不必每个文件都切路径
    private enum Rule {
        case image, video, fixed(String), perFile

        init(directory rel: String) {
            let s = rel.split(separator: "/").map(String.init)
            if s.count >= 5, s[0] == "msg", s[1] == "attach", WeChat.dateOK(s[3]), s[4] == "Img" {
                self = .image
            } else if s.count == 3, s[0] == "msg", s[1] == "video", WeChat.dateOK(s[2]) {
                self = .video
            } else if s.count < 2 || (s.count == 4 && s[1] == "attach") || (s.count == 6 && s[4] == "Rec") {
                self = .perFile   // 文件名本身参与分类
            } else {
                self = .fixed(WeChat.classify(rel + "x"))
            }
        }

        var hasReplacements: Bool {
            switch self {
            case .image, .video: return true
            default: return false
            }
        }

        func kind(_ name: String, _ rel: String) -> String {
            switch self {
            case .image: return WeChat.imgKind(name)
            case .video: return name.contains("_thumb") ? "video_thumb" : "video"
            case .fixed(let k): return k
            case .perFile: return WeChat.classify(rel + name)
            }
        }
    }
}
