import Foundation

// MARK: - 模糊搜索（M1）
// 匹配：本地化名 + 英文原名 + 中文全拼 + 首字母缩写；按匹配强度排序。

enum SearchEngine {

    /// 过滤并按相关度排序（保持原有相对顺序的稳定排序）
    static func filter(_ entries: [Entry], query raw: String) -> [Entry] {
        let query = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return entries }
        return entries.compactMap { entry -> (Entry, Int)? in
            guard let rank = rank(of: entry, query: query) else { return nil }
            return (entry, rank)
        }
        .sorted { $0.1 < $1.1 }
        .map { $0.0 }
    }

    /// 匹配强度：越小越好。0 精确 / 1 前缀 / 2 包含；拼音与英文同级参与
    private static func rank(of entry: Entry, query: String) -> Int? {
        let pins = pinyin(for: entry.name)
        let pinsEn = pinyin(for: entry.nameEn)
        let full = pins.full, initials = pins.initials
        let fullEn = pinsEn.full

        let candidates: [(String, Int)] = [
            (entry.name.lowercased(), 0),
            (entry.nameEn.lowercased(), 0),
            (full, 2),
            (initials, 2),
            (fullEn, 2),
        ]
        var best: Int?
        for (text, penalty) in candidates {
            guard !text.isEmpty else { continue }
            let r: Int
            if text == query { r = penalty }
            else if text.hasPrefix(query) { r = penalty + 1 }
            else if text.contains(query) { r = penalty + 2 }
            else { continue }
            if best == nil || r < best! { best = r }
        }
        return best
    }

    // MARK: 拼音转换（系统 CFStringTransform，零依赖）

    private static var pinyinCache: [String: (full: String, initials: String)] = [:]

    static func pinyin(for text: String) -> (full: String, initials: String) {
        if let cached = pinyinCache[text] { return cached }
        let m = NSMutableString(string: text)
        CFStringTransform(m, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(m, nil, kCFStringTransformStripCombiningMarks, false)
        let lower = (m as String).lowercased()
        let syllables = lower.split(separator: " ").map(String.init)
        let initials = syllables.compactMap { $0.first.map(String.init) }.joined()
        let result = (lower.replacingOccurrences(of: " ", with: ""), initials)
        pinyinCache[text] = result
        return result
    }
}
