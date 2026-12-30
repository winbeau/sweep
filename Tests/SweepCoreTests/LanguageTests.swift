import XCTest
@testable import SweepCore

/// 英文界面不能漏翻：直接读源码，把每一句中文都查一遍
final class LanguageTests: XCTestCase {
    override func tearDown() { Language.isEnglish = false; super.tearDown() }

    /// 不会显示在界面上的：演示数据、认文件用的关键词、发给模型的说明
    private let skipped: Set<String> = ["Demo.swift", "DemoShots.swift", "PrivateFiles.swift", "AIAgent.swift", "English.swift", "Language.swift", "Duplicates.swift", "AI.swift"]
    /// 硬盘上的文件夹名和语言自己的名字，不翻译
    private let kept: Set<String> = ["Mac-旧版本", "中文"]

    /// 取出字符串字面量，插值换成一个数字；插值里嵌套的字符串也算
    private func literals(_ source: [Character]) -> [String] {
        var out: [String] = [], i = 0
        func at(_ k: Int, _ c: Character) -> Bool { k < source.count && source[k] == c }
        while i < source.count {
            if at(i, "/"), at(i + 1, "/") { while i < source.count, source[i] != "\n" { i += 1 }; continue }
            if at(i, "\""), at(i + 1, "\""), at(i + 2, "\"") {
                i += 3
                while i < source.count, !(at(i, "\"") && at(i + 1, "\"") && at(i + 2, "\"")) { i += 1 }
                i += 3; continue
            }
            guard source[i] == "\"" else { i += 1; continue }
            i += 1
            var text = ""
            while i < source.count, source[i] != "\"" {
                guard source[i] == "\\" else { text.append(source[i]); i += 1; continue }
                guard at(i + 1, "(") else { text.append(at(i + 1, "n") ? "\n" : source[i + 1]); i += 2; continue }
                let start = i + 2
                var depth = 1, k = start, quoted = false
                while depth > 0, k < source.count {
                    if source[k] == "\\", quoted, !at(k + 1, "(") { k += 2; continue }
                    if source[k] == "\"" { quoted.toggle() } else if source[k] == "(" { depth += 1 } else if source[k] == ")" { depth -= 1 }
                    k += 1
                }
                out += literals(Array(source[start..<max(start, k - 1)]))
                text += "7"
                i = k
            }
            out.append(text)
            i += 1
        }
        return out
    }

    func testEverythingIsTranslated() throws {
        Language.isEnglish = true
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        var missing = Set<String>(), count = 0
        for case let file as URL in try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        where file.pathExtension == "swift" && !skipped.contains(file.lastPathComponent) && !file.path.contains("SweepCLI") {
            for text in literals(Array(try String(contentsOf: file, encoding: .utf8))) where Translator.hasChinese(text) && !kept.contains(text) {
                count += 1
                if Translator.hasChinese(L(text)) { missing.insert("\(file.lastPathComponent)：\(text)") }
            }
        }
        XCTAssertGreaterThan(count, 500, "源码没读到")
        XCTAssertEqual(missing.sorted(), [])
    }

    func testSentences() {
        XCTAssertEqual(L("已搬走 5 GB"), "已搬走 5 GB", "中文界面原样")
        Language.isEnglish = true
        let expected = [
            "已搬走 5 GB": "Moved 5 GB", "3 项，跳过 1 项": "3 items, 1 skipped", "搬走 1 项？": "Move 1 item?", "搬走 21 项？": "Move 21 items?", "1 个文件": "1 file",
            "4 个文件，移到废纸篓": "4 files, to Trash", "退出 Claude、ChatGPT 后再搬": "Quit Claude, ChatGPT first", "只在启动时读取，2 个月没改动": "Read at launch, idle for 2 months",
            "共 2 个分区，已用 3 GB，约 120 个文件，都会删除。": "2 partitions, 3 GB used, about 120 files. All of it will be erased.",
            "不到 1 MB": "under 1 MB", "我的论文.pdf": "我的论文.pdf", "Papers": "Papers",
            "在 Cargo 的 dev profile 中设置 incremental = false 可减小体积": "Turn off incremental builds in Cargo's dev profile to shrink it",
            "重新扫描（⌘R）\n上次扫描：yesterday": "Rescan (⌘R)\nLast scan: yesterday"
        ]
        for (zh, en) in expected { XCTAssertEqual(L(zh), en) }
        XCTAssertEqual(L(L("已选 3 项")), "3 selected", "翻两遍也不会错")
    }

    func testTableHasNoMistakes() {
        var seen = Set<String>()
        for line in English.table.split(separator: "\n") {
            guard let cut = line.range(of: " = ", options: .backwards) else { XCTFail("缺等号：\(line)"); continue }
            let zh = String(line[..<cut.lowerBound]), en = String(line[cut.upperBound...]), blanks = zh.components(separatedBy: "{}").count - 1
            XCTAssertTrue(seen.insert(zh).inserted, "重复：\(zh)")
            XCTAssertFalse(en.contains("{\(blanks + 1)}") || en.contains("{}"), "空位对不上：\(line)")
        }
    }

    func testSystemLanguage() {
        XCTAssertTrue(Language.english.resolvesToEnglish); XCTAssertFalse(Language.chinese.resolvesToEnglish)
        XCTAssertEqual(Language.system.resolvesToEnglish, !(Locale.preferredLanguages.first ?? "zh").hasPrefix("zh"))
    }
}
