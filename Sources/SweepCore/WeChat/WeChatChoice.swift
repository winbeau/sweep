import Foundation

/// 用户能勾选的微信类别。数据库、配置和认不出来的文件不在里面，永远不会被移动。
public enum WeChatCategory: String, CaseIterable, Sendable, Codable, Identifiable {
    case cache, thumb, hd, web, migrate
    case image, video, file, forward, moments, emoji

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .cache: return "缓存和临时文件"
        case .thumb: return "缩略图"
        case .hd: return "高清图副本"
        case .web: return "小程序和网页"
        case .migrate: return "旧版本迁移残留"
        case .image: return "图片"
        case .video: return "视频"
        case .file: return "文件"
        case .forward: return "转发记录中的附件"
        case .moments: return "朋友圈"
        case .emoji: return "表情"
        }
    }

    public var note: String? {
        switch self {
        case .thumb: return "仅限原图还在的"
        case .hd: return "保留普通清晰度的图片"
        default: return nil
        }
    }

    var kinds: [String] {
        switch self {
        case .cache: return ["cache", "temp"]
        case .thumb: return ["img_thumb", "thumb_m", "video_thumb"]
        case .hd: return ["img_hd"]
        case .web: return ["business_xweb"]
        case .migrate: return ["migrate"]
        case .image: return ["img_orig"]
        case .video: return ["video"]
        case .file: return ["file"]
        case .forward: return ["rec_img", "rec_video", "rec_audio", "rec_file"]
        case .moments: return ["business_sns"]
        case .emoji: return ["business_emoticon"]
        }
    }

    /// 聊天里的内容：移走后在聊天中打不开，时间范围也只对它们生效
    public var isContent: Bool { Self.content.contains(self) }
    public static let content: [WeChatCategory] = [.image, .video, .file, .forward, .moments, .emoji]
    public static let caches: [WeChatCategory] = [.cache, .thumb, .hd, .web, .migrate]
    /// 默认勾选，同 wxkit 的 SUGGESTED
    public static let suggested: Set<WeChatCategory> = [.cache, .thumb, .hd]

    private static let byKind: [String: WeChatCategory] = Dictionary(
        uniqueKeysWithValues: allCases.flatMap { c in c.kinds.map { ($0, c) } })
    static func of(_ kind: String) -> WeChatCategory? { byKind[kind] }

    var index: Int { Self.allCases.firstIndex(of: self)! }
}

/// 文件最后修改时间的下限。最近一天的文件始终不动。
public enum WeChatAge: Int, CaseIterable, Sendable, Codable, Identifiable {
    case any = 1, month = 30, quarter = 90, halfYear = 180, year = 365

    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .any: return "全部时间"
        case .month: return "1 个月前"
        case .quarter: return "3 个月前"
        case .halfYear: return "半年前"
        case .year: return "1 年前"
        }
    }
    var bucket: Int { Self.allCases.firstIndex(of: self)! }
}

public struct WeChatChoice: Sendable, Hashable {
    public var categories: Set<WeChatCategory>
    public var age: WeChatAge

    public init(categories: Set<WeChatCategory> = WeChatCategory.suggested, age: WeChatAge = .any) {
        self.categories = categories; self.age = age
    }

    /// 某个年龄段的文件会不会被移走
    func moves(_ category: WeChatCategory, bucket: Int) -> Bool {
        categories.contains(category) && (!category.isContent || bucket >= age.bucket)
    }
}

/// 一次扫描算好「类别 × 年龄段」，改勾选时只做加法，不用重扫。
public struct WeChatSizes: Sendable, Hashable, Codable {
    static let buckets = WeChatAge.allCases.count

    private var cells = [Int64](repeating: 0, count: WeChatCategory.allCases.count * buckets)
    /// 原图或原视频被移走时要留下来当预览的缩略图，按原件的年龄段记
    private var imagePreviews = [Int64](repeating: 0, count: buckets)
    private var videoPreviews = [Int64](repeating: 0, count: buckets)

    public init() {}

    public mutating func add(_ category: WeChatCategory, bucket: Int = 0, _ bytes: Int64) {
        cells[category.index * Self.buckets + bucket] += bytes
    }
    mutating func remove(_ category: WeChatCategory, modified: Int64, now: Int64, _ bytes: Int64) {
        let bucket = category.isContent ? WeChatAge.allCases.lastIndex { modified <= now - Int64($0.rawValue) * 86400 } ?? 0 : 0
        cells[category.index * Self.buckets + bucket] = max(0, cells[category.index * Self.buckets + bucket] - bytes)
    }
    mutating func addPreview(of original: WeChatCategory, bucket: Int, _ bytes: Int64) {
        if original == .video { videoPreviews[bucket] += bytes } else { imagePreviews[bucket] += bytes }
    }
    mutating func merge(_ o: WeChatSizes) {
        for i in cells.indices { cells[i] += o.cells[i] }
        for i in imagePreviews.indices {
            imagePreviews[i] += o.imagePreviews[i]
            videoPreviews[i] += o.videoPreviews[i]
        }
    }

    /// 勾上这一类能移走多少。不看它现在有没有勾上，但会考虑别的勾选对它的影响。
    public func bytes(_ category: WeChatCategory, _ choice: WeChatChoice) -> Int64 {
        let row = cells[(category.index * Self.buckets)..<((category.index + 1) * Self.buckets)]
        if category.isContent { return row.dropFirst(choice.age.bucket).reduce(0, +) }
        var sum = row.reduce(0, +)
        if category == .thumb {
            if choice.categories.contains(.image) { sum -= imagePreviews.dropFirst(choice.age.bucket).reduce(0, +) }
            if choice.categories.contains(.video) { sum -= videoPreviews.dropFirst(choice.age.bucket).reduce(0, +) }
        }
        return sum
    }

    public func total(_ choice: WeChatChoice) -> Int64 {
        choice.categories.reduce(0) { $0 + bytes($1, choice) }
    }
}

extension WeChatPlan {
    /// 减掉刚移走的文件
    public func removing(_ files: [(category: WeChatCategory, bytes: Int64, modified: Int64)], now: Date = Date()) -> WeChatPlan {
        var sizes = sizes
        var suggested: Int64 = 0, content: Int64 = 0
        let seconds = Int64(now.timeIntervalSince1970)
        for f in files {
            sizes.remove(f.category, modified: f.modified, now: seconds, f.bytes)
            if WeChatCategory.suggested.contains(f.category) { suggested += f.bytes } else { content += f.bytes }
        }
        return WeChatPlan(installed: installed, totalBytes: max(0, totalBytes - suggested - content),
                          suggestedBytes: max(0, suggestedBytes - suggested), suggestedFiles: suggestedFiles,
                          windowBytes: max(0, windowBytes - content), neverBytes: neverBytes, kinds: kinds,
                          skippedRecentBytes: skippedRecentBytes, skippedNoOrigBytes: skippedNoOrigBytes,
                          skippedOrphanBytes: skippedOrphanBytes, skippedSharedBytes: skippedSharedBytes,
                          warning: warning, wxid: wxid, sizes: sizes)
    }
}

extension WeChatEligible {
    public var category: WeChatCategory { WeChatCategory.of(kind)! }   // 没有类别的文件进不了清单
}
