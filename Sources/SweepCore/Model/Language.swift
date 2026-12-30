import Foundation

public enum Language: String, CaseIterable, Sendable {
    case chinese = "zh", english = "en", system

    public static let key = "sweepLanguage"
    /// 界面本来是中文的，没选过就保持中文
    public static var chosen: Language {
        get { UserDefaults.standard.string(forKey: key).flatMap(Language.init) ?? .chinese }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key); isEnglish = newValue.resolvesToEnglish }
    }
    /// 命令行和测试不设它，一直是中文
    nonisolated(unsafe) public static var isEnglish = false

    public var resolvesToEnglish: Bool {
        self == .english || self == .system && !(Locale.preferredLanguages.first ?? "zh").hasPrefix("zh")
    }
    /// 模型写的理由最多多长。英文同样的意思要长一些
    static func limit(_ chinese: Int) -> Int { isEnglish ? chinese * 5 / 2 : chinese }
    /// 附在给模型的说明后面
    static var instruction: String { isEnglish ? "\n理由和说明一律用英文写，不超过 8 个单词，句首大写，句尾不加句号。" : "" }
    public static var locale: Locale { Locale(identifier: isEnglish ? "en_US" : "zh_CN") }
}

/// 界面上的文字。代码里只写中文，英文界面时在这里换掉；对照表见 English.swift。
/// 对照表里没有的（文件名、项目名）原样返回。
public func L(_ text: String) -> String { Language.isEnglish ? Translator.shared.english(text) : text }

final class Translator: @unchecked Sendable {
    static let shared = Translator(English.table)

    private struct Template { let regex: NSRegularExpression; let english: String; let weight: Int }
    private let exact: [String: String]
    private let templates: [Template]
    private let lock = NSLock()
    private var cache: [String: String] = [:]

    init(_ table: String) {
        var exact: [String: String] = [:], templates: [Template] = []
        for line in table.split(separator: "\n") {
            guard let cut = line.range(of: " = ", options: .backwards) else { continue }   // 中文里自己也可能有等号
            let parts = [String(line[..<cut.lowerBound]), String(line[cut.upperBound...])]
            let zh = parts[0].replacingOccurrences(of: "\\n", with: "\n"), en = parts[1].replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "␣", with: " ")
            guard zh.contains("{}") else { exact[zh] = en; continue }
            let pieces = zh.components(separatedBy: "{}")
            let pattern = "^" + pieces.map(NSRegularExpression.escapedPattern).joined(separator: "(.*?)") + "$"
            if let regex = try? NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators) {
                templates.append(Template(regex: regex, english: en, weight: pieces.reduce(0) { $0 + $1.count }))
            }
        }
        self.exact = exact
        self.templates = templates.sorted { $0.weight > $1.weight }   // 固定文字越多越具体，先试
    }

    public static func hasChinese(_ s: String) -> Bool { s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }

    func english(_ text: String) -> String {
        guard Self.hasChinese(text) || text.contains("，") else { return text }
        if let hit = exact[text] { return hit }
        if let hit = lock.withLock({ cache[text] }) { return hit }
        let out = fill(text) ?? text
        lock.withLock { if cache.count > 2000 { cache = [:] }; cache[text] = out }
        return out
    }

    /// 带数字、名字的句子：对上模板，把空里的内容也翻译了再填进去
    private func fill(_ text: String) -> String? {
        let all = NSRange(text.startIndex..., in: text)
        for t in templates {
            guard let m = t.regex.firstMatch(in: text, range: all) else { continue }
            var out = t.english
            for i in 1..<m.numberOfRanges {
                guard let r = Range(m.range(at: i), in: text) else { continue }
                out = out.replacingOccurrences(of: "{\(i)}", with: english(String(text[r])).replacingOccurrences(of: "、", with: ", "))
            }
            return Self.singular(out)
        }
        return nil
    }

    /// 1 items → 1 item
    private static let one = try? NSRegularExpression(pattern: #"(?<![\d.,])1 (item|file|copie|day|year|month|app|partition|link|model|time|simulator|selected item)s\b"#)
    private static func singular(_ s: String) -> String {
        guard let one, s.contains("1 ") else { return s }
        return one.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "1 $1").replacingOccurrences(of: "1 copie", with: "1 copy")
    }
}
