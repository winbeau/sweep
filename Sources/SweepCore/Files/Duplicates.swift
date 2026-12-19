import CryptoKit
import Foundation

/// 找内容完全相同的文件。先比大小，再比首尾，最后才读全文，绝大多数文件一个字节都不用读。
public enum Duplicates {
    static func find(_ entries: [FileEntry]) -> [[String]] {
        var groups = split([entries.indices.filter { !entries[$0].inProject }]) { entries[$0].bytes }
        groups = split(groups, hashing: entries) { digest($0.path, bytes: $0.bytes, full: false) }
        groups = split(groups, hashing: entries) { digest($0.path, bytes: $0.bytes, full: true) }
        // 能省得多的排前面；一样多时按路径，保证每次顺序相同
        return groups.map { $0.map { entries[$0] }.sorted(by: keepFirst) }
            .sorted { a, b in
                let (x, y) = (a[0].bytes * Int64(a.count - 1), b[0].bytes * Int64(b.count - 1))
                return x == y ? a[0].path < b[0].path : x > y
            }
            .map { $0.map(\.path) }
    }

    /// 留哪一份：自己整理过的文件夹优先，其次是没有「(1)」「副本」的名字，再其次是更早的
    static func keepFirst(_ a: FileEntry, _ b: FileEntry) -> Bool {
        func rank(_ e: FileEntry) -> (Int, Int, Int64, String) {
            let place: Int
            switch e.origin {
            case .wechat: place = 2
            case .folder(let title, _): place = title == "下载" ? 1 : 0
            }
            return (place, FileNames.isCopy(e.name) ? 1 : 0, e.modified, e.path)
        }
        return rank(a) < rank(b)
    }

    private static func split<K: Hashable>(_ groups: [[Int]], by key: (Int) -> K?) -> [[Int]] {
        groups.flatMap { group in
            var buckets: [K: [Int]] = [:]
            for i in group { if let k = key(i) { buckets[k, default: []].append(i) } }
            return buckets.values.filter { $0.count > 1 }
        }
    }

    private static func split(_ groups: [[Int]], hashing entries: [FileEntry],
                              _ hash: @escaping @Sendable (FileEntry) -> FileID?) -> [[Int]] {
        let todo = groups.flatMap { $0 }
        let results = Results(count: todo.count)
        DispatchQueue.concurrentPerform(iterations: todo.count) { n in results.set(n, hash(entries[todo[n]])) }
        var ids: [Int: FileID] = [:]
        for (n, i) in todo.enumerated() { ids[i] = results.values[n] }
        return split(groups) { ids[$0]?.digest }.map { group in
            // 硬链接是同一个文件的两个名字，删一个不省空间，不算重复
            var seen = Set<FileID>()
            return group.filter { seen.insert(ids[$0]!).inserted }
        }.filter { $0.count > 1 }
    }

    struct FileID: Hashable { let digest: Data; let device: Int32; let inode: UInt64 }

    private static let edge = 16 * 1024

    static func digest(_ path: String, bytes: Int64, full: Bool) -> FileID? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, Int64(st.st_size) == bytes,
              st.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        let size = full ? 1 << 20 : edge
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        var sha = SHA256()
        var offset: off_t = 0
        while offset < st.st_size {
            let n = pread(fd, buffer.baseAddress, size, offset)
            guard n > 0 else { return nil }   // 读不完整就不下结论
            sha.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<n]))
            offset += off_t(n)
            // 只看首尾时，读完开头直接跳到结尾
            if !full && offset < st.st_size - off_t(edge) { offset = st.st_size - off_t(edge) }
        }
        return FileID(digest: Data(sha.finalize()), device: st.st_dev, inode: st.st_ino)
    }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var values: [FileID?]
        init(count: Int) { values = Array(repeating: nil, count: count) }
        func set(_ i: Int, _ v: FileID?) { lock.withLock { values[i] = v } }
    }
}

enum FileNames {
    private static let copyMarks = try! NSRegularExpression(
        pattern: #"(\s*[（(]\d{1,3}[)）]|\s*(的)?副本\s*\d*|[ _-]copy\s*\d*)$"#, options: .caseInsensitive)
    /// 只认明确写出来的版本标记。「第 1 章」「实验 2」这种数字不是版本，不能归到一起。
    private static let versionMarks = try! NSRegularExpression(
        pattern: #"[\s_\-（(\[]*(v\d+(\.\d+)*|最终版|最终|终版|终稿|定稿|初稿|初版|修改版|修订版|修改|final|draft)[)）\]]*$"#,
        options: .caseInsensitive)

    static func isCopy(_ name: String) -> Bool { strip(stem(name), copyMarks) != stem(name) }

    /// 去掉副本和版本标记后的名字，相同的就是同一份文件的不同版本
    static func family(_ name: String) -> String {
        var s = stem(name)
        while true {
            let next = strip(strip(s, copyMarks), versionMarks)
            if next == s || next.isEmpty { break }
            s = next
        }
        return s.lowercased() + "." + (name as NSString).pathExtension.lowercased()
    }

    private static func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }
    private static func strip(_ s: String, _ re: NSRegularExpression) -> String {
        re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
    }
}
