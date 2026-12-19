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
    let cutoff: Int64
    let collectFiles: Bool
    private(set) var tally = WeChatTally()
    private var files: [File] = []

    init(root: String, cutoff: Int64, collectFiles: Bool) {
        self.root = root; self.cutoff = cutoff; self.collectFiles = collectFiles
    }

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
        var sizes: [String: Int64] = [:]
        if rule.hasReplacements {
            sizes.reserveCapacity(files.count)
            for f in files { sizes[f.name] = f.size }
        }
        var moving = Set<String>()

        for f in files {
            let kind = rule.kind(f.name, rel)
            tally.total += f.size
            tally.byKind[kind, default: 0] += f.size

            guard let group = WeChat.groupOf(kind) else { tally.never += f.size; continue }
            // 建议集以外的分组（原图、视频、转发、朋友圈…）都要人来判断
            guard WeChat.suggestedGroups.contains(group) else { tally.window += f.size; continue }
            // 跳过规则同 wxkit clean.rs
            if f.modified > cutoff { tally.skippedRecent += f.size; continue }
            if f.links > 1 { tally.skippedShared += f.size; continue }

            switch group {
            case "thumb":
                thumbs.append((f, kind))   // 等本目录的高清图都定下来再看
            case "img_hd":
                let hasOriginal = WeChat.replacements(rel: f.name, kind: kind).contains { (sizes[$0.0] ?? 0) > 0 }
                guard hasOriginal else { tally.skippedOrphan += f.size; continue }
                moving.insert(f.name)
                accept(f, kind, rel, nil)
            default:
                accept(f, kind, rel, nil)
            }
        }
        for (f, kind) in thumbs {
            let keep = WeChat.replacements(rel: f.name, kind: kind).first {
                (sizes[$0.0] ?? 0) > 0 && !moving.contains($0.0)
            }
            guard let keep else { tally.skippedNoOriginal += f.size; continue }
            accept(f, kind, rel, rel + keep.0)
        }
    }

    private mutating func accept(_ f: File, _ kind: String, _ rel: String, _ replacement: String?) {
        tally.suggested += f.size
        tally.suggestedCount += 1
        guard collectFiles else { return }
        tally.eligible.append(WeChatEligible(path: root + "/" + rel + f.name, rel: rel + f.name,
                                             bytes: f.size, kind: kind, replacement: replacement))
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
