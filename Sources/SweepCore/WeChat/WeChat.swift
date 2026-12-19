import AppKit
import Foundation

public struct WeChatKind: Sendable, Hashable, Identifiable, Codable {
    public let name: String
    public let bytes: Int64
    public init(name: String, bytes: Int64) { self.name = name; self.bytes = bytes }
    public var id: String { name }
    /// 给人看的名字
    public var title: String { WeChat.kindTitles[name] ?? name }
}

public struct WeChatPlan: Sendable, Hashable, Codable {
    public let installed: Bool
    public let totalBytes: Int64
    /// 默认勾选的：缓存、有原件的缩略图和高清图
    public let suggestedBytes: Int64
    public let suggestedFiles: Int
    /// 能勾选、但默认不勾的
    public let windowBytes: Int64
    /// 数据库、配置和认不出来的，不可选
    public let neverBytes: Int64
    public let kinds: [WeChatKind]
    public let skippedRecentBytes: Int64
    public let skippedNoOrigBytes: Int64
    public let skippedOrphanBytes: Int64
    public let skippedSharedBytes: Int64
    public let warning: String
    public let wxid: String
    /// 各类别能移走多少
    public let sizes: WeChatSizes

    public init(installed: Bool, totalBytes: Int64, suggestedBytes: Int64, suggestedFiles: Int,
                windowBytes: Int64, neverBytes: Int64, kinds: [WeChatKind],
                skippedRecentBytes: Int64, skippedNoOrigBytes: Int64, skippedOrphanBytes: Int64,
                skippedSharedBytes: Int64, warning: String, wxid: String, sizes: WeChatSizes = WeChatSizes()) {
        self.installed = installed; self.totalBytes = totalBytes
        self.suggestedBytes = suggestedBytes; self.suggestedFiles = suggestedFiles
        self.windowBytes = windowBytes; self.neverBytes = neverBytes
        self.kinds = kinds
        self.skippedRecentBytes = skippedRecentBytes; self.skippedNoOrigBytes = skippedNoOrigBytes
        self.skippedOrphanBytes = skippedOrphanBytes; self.skippedSharedBytes = skippedSharedBytes
        self.warning = warning; self.wxid = wxid; self.sizes = sizes
    }

    public static let notInstalled = WeChatPlan(
        installed: false, totalBytes: 0, suggestedBytes: 0, suggestedFiles: 0,
        windowBytes: 0, neverBytes: 0, kinds: [],
        skippedRecentBytes: 0, skippedNoOrigBytes: 0, skippedOrphanBytes: 0,
        skippedSharedBytes: 0, warning: "", wxid: "")
}

public struct WeChatEligible: Sendable, Hashable {
    public let path: String
    public let rel: String
    public let bytes: Int64
    public let modified: Int64
    public let kind: String
    public let replacement: String?
}

public struct WeChatScan: Sendable {
    public let plan: WeChatPlan
    public let eligible: [WeChatEligible]
    public let error: String?
}

/// 原生实现，分类/分组/跳过规则参照 wxkit（src/domain/storage.rs、clean.rs）。
/// 只扫描文件系统，不解密数据库，不需要密钥。
public enum WeChat {

    // MARK: 路径与分组（对应 wxkit storage.rs）

    static func dateOK(_ seg: String) -> Bool {
        let b = Array(seg.utf8)
        guard b.count == 7, b[4] == UInt8(ascii: "-") else { return false }
        guard b[0..<4].allSatisfy({ $0 >= 48 && $0 <= 57 }),
              b[5..<7].allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return false }
        let month = Int(b[5] - 48) * 10 + Int(b[6] - 48)
        return (1...12).contains(month)
    }

    static func imgKind(_ name: String) -> String {
        guard name.hasSuffix(".dat") else { return "attach_other" }
        let stem = String(name.dropLast(4))
        if stem.hasSuffix("_t_M") { return "thumb_m" }
        if stem.hasSuffix("_t") { return "img_thumb" }
        if stem.hasSuffix("_h") { return "img_hd" }
        return "img_orig"
    }

    static func businessKind(_ sub: String) -> String {
        switch sub {
        case "sns": return "business_sns"
        case "emoticon": return "business_emoticon"
        case "xweb": return "business_xweb"
        default: return "business_other"
        }
    }

    static func classify(_ rel: String) -> String {
        let s = rel.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard s.count >= 2 else { return "misc" }
        switch s[0] {
        case "msg":
            switch s[1] {
            case "attach":
                if s.count >= 5, dateOK(s[3]) {
                    if s[4] == "Img" { return imgKind(s[s.count - 1]) }
                    if s[4] == "Rec" {
                        let sub = s.count > 6 ? s[6] : ""
                        switch sub {
                        case "Img": return "rec_img"
                        case "V": return "rec_video"
                        case "F": return "rec_file"
                        case "A": return "rec_audio"
                        default: return "rec_other"
                        }
                    }
                }
                return "attach_other"
            case "video":
                if s.count == 4, dateOK(s[2]) {
                    return s[3].contains("_thumb") ? "video_thumb" : "video"
                }
                return "attach_other"
            case "file": return "file"
            case "migrate": return "migrate"
            default: return "attach_other"
            }
        case "cache": return "cache"
        case "temp": return "temp"
        case "business": return businessKind(s.count >= 2 ? s[1] : "")
        case "db_storage":
            switch s.count >= 2 ? s[1] : "" {
            case "message": return "db_message"
            case "contact": return "db_contact"
            case "session": return "db_session"
            case "emoticon": return "db_emoticon"
            case "favorite": return "db_favorite"
            default: return "db_other"
            }
        case "config", "resource", "apm_record", "migrate": return "misc"
        default: return "misc"
        }
    }

    static let kindTitles: [String: String] = [
        "img_thumb": "图片缩略图", "thumb_m": "图片中图", "video_thumb": "视频封面",
        "img_hd": "高清图副本", "img_orig": "聊天图片", "video": "聊天视频", "file": "聊天文件",
        "rec_img": "转发记录里的图片", "rec_video": "转发记录里的视频", "rec_audio": "转发记录里的语音",
        "rec_file": "转发记录里的文件", "rec_other": "转发记录其它", "attach_other": "其它附件",
        "cache": "缓存", "temp": "临时文件", "migrate": "迁移残留",
        "business_sns": "朋友圈", "business_emoticon": "表情", "business_xweb": "小程序和网页",
        "business_other": "其它业务数据",
        "db_message": "聊天记录", "db_contact": "联系人", "db_session": "会话列表",
        "db_emoticon": "表情库", "db_favorite": "收藏", "db_other": "其它数据库", "misc": "配置和其它"
    ]

    /// 同目录、同资源名的替代文件（对应 wxkit thumbnail_replacement_paths）
    static func replacements(rel: String, kind: String) -> [(String, String)] {
        switch kind {
        case "img_hd":
            guard rel.hasSuffix("_h.dat") else { return [] }
            return [(String(rel.dropLast(6)) + ".dat", "local-original")]
        case "img_thumb":
            guard rel.hasSuffix("_t.dat") else { return [] }
            let stem = String(rel.dropLast(6))
            return [(stem + ".dat", "local-original"), (stem + "_h.dat", "local-alternative")]
        case "thumb_m":
            guard rel.hasSuffix("_t_M.dat") else { return [] }
            let stem = String(rel.dropLast(8))
            return [(stem + ".dat", "local-original"), (stem + "_h.dat", "local-alternative")]
        case "video_thumb":
            if rel.hasSuffix("_thumb.jpg") { return [(String(rel.dropLast(10)) + ".mp4", "local-original")] }
            if rel.hasSuffix("_thumb.png") { return [(String(rel.dropLast(10)) + ".mp4", "local-original")] }
            return []
        default: return []
        }
    }

    // MARK: 扫描

    public static var dataRoot: String { Paths.home + "/Library/Containers/com.tencent.xinWeChat" }

    public static func accountDir() -> String? {
        let base = Paths.home + "/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files"
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: base) else { return nil }
        if let first = items.first(where: { $0.hasPrefix("wxid_") }) { return base + "/" + first }
        return nil
    }

    public static var isInstalled: Bool { accountDir() != nil }

    /// 目录存在但读不了 —— 通常是 TCC（完全磁盘访问）没给
    public static func permissionBlocked() -> Bool {
        let base = Paths.home + "/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files"
        if FileManager.default.fileExists(atPath: base) {
            return (try? FileManager.default.contentsOfDirectory(atPath: base)) == nil
        }
        return false
    }

    /// - Parameter choice: 要移走哪些；只看数字时传 nil，不为几万个文件攒路径
    public static func scan(choice: WeChatChoice? = nil, qos: QualityOfService = .userInitiated) -> WeChatScan {
        guard let root = accountDir() else {
            return WeChatScan(plan: .notInstalled, eligible: [], error: "找不到微信数据目录")
        }
        return scan(root: root, choice: choice, qos: qos)
    }

    /// - Parameter only: 只看这些目录本身，不往下走。判定一个文件只需要它同目录的邻居。
    static func scan(root: String, choice: WeChatChoice?, only: [String]? = nil, qos: QualityOfService = .userInitiated,
                     now: Date = Date()) -> WeChatScan {
        let seconds = Int64(now.timeIntervalSince1970)
        let parts = TreeWalker.walk(roots: only ?? [root], qos: qos, recursive: only == nil) {
            WeChatVisitor(root: root, now: seconds, choice: choice)
        }
        var sum = WeChatTally()
        for p in parts { sum.merge(p.tally) }

        let kinds = sum.byKind.sorted { $0.value > $1.value }.map { WeChatKind(name: $0.key, bytes: $0.value) }
        let plan = WeChatPlan(
            installed: true, totalBytes: sum.total, suggestedBytes: sum.suggested,
            suggestedFiles: sum.suggestedCount, windowBytes: sum.window, neverBytes: sum.never,
            kinds: kinds,
            skippedRecentBytes: sum.skippedRecent, skippedNoOrigBytes: sum.skippedNoOriginal,
            skippedOrphanBytes: sum.skippedOrphan, skippedSharedBytes: sum.skippedShared,
            warning: "", wxid: (root as NSString).lastPathComponent, sizes: sum.sizes)
        return WeChatScan(plan: plan, eligible: sum.eligible, error: nil)
    }

    // MARK: 清理（隔离区，可还原）

    public static func quarantineRoot() -> String {
        Paths.support + "/wechat-quarantine"
    }

    /// 按勾选移到隔离区。动手前重新判定一遍，不用界面上的旧数字。
    /// - Parameter only: 只移这些文件（相对路径）。仍然要通过类别和时间的判定，但只读它们所在的目录，不用扫整个微信。
    /// - Returns: 真正移走的文件
    public static func clean(_ choice: WeChatChoice, only: Set<String>? = nil)
        -> (ok: Bool, added: Int64, moved: [WeChatEligible], batch: String) {
        guard !isWeChatRunning(), let root = accountDir() else { return (false, 0, [], "") }
        let directories = only.map { only in Set(only.map { root + "/" + ($0 as NSString).deletingLastPathComponent }).sorted() }
        var eligible = scan(root: root, choice: choice, only: directories).eligible
        if let only { eligible = eligible.filter { only.contains($0.rel) } }
        guard !eligible.isEmpty else { return (true, 0, [], "") }
        let fm = FileManager.default
        var stamp = Int(Date().timeIntervalSince1970)
        while fm.fileExists(atPath: "\(quarantineRoot())/\(stamp)") { stamp += 1 }   // 同一秒清两次
        let batch = String(stamp)
        let qroot = quarantineRoot() + "/" + batch
        // 先写清单再动手，中途崩溃也还原得了；没移成的，还原时自然跳过
        let manifest = eligible.map { "\(batch)\t\($0.rel)\t\($0.bytes)\t\($0.kind)\n" }.joined()
        guard (try? fm.createDirectory(atPath: qroot, withIntermediateDirectories: true)) != nil,
              fm.createFile(atPath: qroot + "/manifest.tsv", contents: Data(manifest.utf8), attributes: [.posixPermissions: 0o600])
        else { return (false, 0, [], "") }

        for dir in Set(eligible.map { ($0.rel as NSString).deletingLastPathComponent }) {
            try? fm.createDirectory(atPath: qroot + "/" + dir, withIntermediateDirectories: true)
        }
        let moved = eligible.filter { rename($0.path, qroot + "/" + $0.rel) == 0 }   // 同一块盘，改名即可
        if moved.isEmpty { try? fm.removeItem(atPath: qroot) }
        // 台账按分类记，逐个文件的明细在 manifest.tsv 里
        let now = Date().timeIntervalSince1970
        History.append(Dictionary(grouping: moved, by: \.kind).map { kind, files in
            let bytes = files.reduce(0) { $0 + $1.bytes }
            return HistoryRecord(ts: now, target: "wechat:" + kind, title: "微信" + (kindTitles[kind] ?? kind), path: qroot,
                                 bytes: bytes, freed: bytes, action: "clean")
        })
        return (true, moved.reduce(0) { $0 + $1.bytes }, moved, batch)
    }

    public static func restore(batch: String) -> (ok: Bool, count: Int) {
        let qroot = quarantineRoot() + "/" + batch
        guard let manifest = try? String(contentsOfFile: qroot + "/manifest.tsv", encoding: .utf8) else {
            return (false, 0)
        }
        guard let root = accountDir() else { return (false, 0) }
        var n = 0
        for line in manifest.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            guard parts.count >= 4 else { continue }
            let rel = String(parts[1])
            let dst = root + "/" + rel
            let src = qroot + "/" + rel
            guard !FileManager.default.fileExists(atPath: dst) else { continue }
            let dir = (dst as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            if (try? FileManager.default.moveItem(atPath: src, toPath: dst)) != nil { n += 1 }
        }
        if !hasFiles(qroot) { try? FileManager.default.removeItem(atPath: qroot) }   // 只剩清单和空目录
        return (true, n)
    }

    /// 清单里还有文件没还原或没删掉
    private static func hasFiles(_ qroot: String) -> Bool {
        guard let manifest = try? String(contentsOfFile: qroot + "/manifest.tsv", encoding: .utf8) else { return true }
        return manifest.split(separator: "\n").contains { line in
            let parts = line.split(separator: "\t")
            return parts.count > 1 && FileManager.default.fileExists(atPath: qroot + "/" + parts[1])
        }
    }

    /// 还留在隔离区里的批次，新的在前
    public static func quarantined() -> [QuarantineBatch] {
        let root = quarantineRoot()
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { Int($0) != nil && hasFiles(root + "/" + $0) }
        let sizes = Sizing.bytes(of: names.map { root + "/" + $0 })
        return zip(names, sizes).filter { $1 > 0 }
            .map { QuarantineBatch(id: $0, bytes: $1) }
            .sorted { $0.id > $1.id }
    }

    /// 放满 `days` 天的批次。0 表示从不自动删除。
    public static func expired(_ batches: [QuarantineBatch], days: Int, now: Date = Date()) -> [QuarantineBatch] {
        days > 0 ? batches.filter { $0.date <= now.addingTimeInterval(-Double(days) * 86400) } : []
    }

    /// 彻底删掉一个批次。隔离区和微信数据在同一块盘上，到这一步才真正腾出空间。
    public static func purge(batch: String) -> Bool {
        guard Int(batch) != nil else { return false }
        return (try? FileManager.default.removeItem(atPath: quarantineRoot() + "/" + batch)) != nil
    }

    public static let bundleID = "com.tencent.xinWeChat"

    /// 请微信自己退出（等同于点它的「退出」），不强制结束
    public static func requestQuit() {
        guard runningOverride == nil else { runningOverride = false; return }
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
    }

    /// 测试时替代真实状态
    static var runningOverride: Bool?
    public static func isWeChatRunning() -> Bool { runningOverride ?? Sizing.isRunning(bundleID: bundleID) }
}

public struct QuarantineBatch: Sendable, Hashable, Identifiable {
    public let id: String
    public let bytes: Int64
    public var date: Date { Date(timeIntervalSince1970: TimeInterval(id) ?? 0) }

    public init(id: String, bytes: Int64) { self.id = id; self.bytes = bytes }
}
