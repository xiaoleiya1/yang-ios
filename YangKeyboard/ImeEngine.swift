import Foundation

/// YANG 输入法引擎（6.3 完全重构）。
///
/// 架构借鉴开源输入法的分层思路（Rime 的
/// segmentor / translator / dictionary / user-dict
/// 学习、Trime/Fcitx 的候选与组字模型），但全部用
/// 原生 Swift 重写：不嵌 librime C++（键盘扩展内存
/// 与构建风险），不复制任何 GPL 代码/词库，词库为
/// 手工整理的日常 + 门店常用词。
///
/// 旧引擎根因：候选只做整串精确/前缀匹配，长拼音串
/// （nihaoma、rongyaoshouji）无切分 → 候选消失；
/// 选候选整串清空 → 没法连续打长句。
///
/// 新引擎：
/// - DP 切分：音节边 + 词组边 + 未打完的尾音节
///   前缀边 + 简拼首字母边（nh→你好、rysj→荣耀
///   手机），整句最佳路径候选置首。
/// - 候选带 consumed（消耗的组字长度）：选候选只
///   消耗这一段，剩余组字继续出候选，连续打长句
///   永不无候选；任何输入都有兜底候选（组字串
///   本身），永远有上屏出口。
/// - 词组候选、单字候选、词组前缀联想、尾部
///   联想（你好→你好吗/呀）。
/// - T9 同理按数字编码 DP 切分（64426→你好，
///   6442662→你好吗），并给出拼音筛选选项。
/// - 用户选词学习调频：选词计数存 App Group
///   defaults（无完全访问时退回本机 defaults），
///   下次同编码排序提前，DP 路径也吃学习权重。
/// - 组字串显示切分（ni'hao'ma）。

struct ImeCandidate: Identifiable, Equatable {
    enum Kind: Equatable {
        case sentence   // 整句最佳路径
        case word       // 词组（精确或前缀段）
        case char       // 单字
        case prediction // 未打完的词组联想
        case initials   // 简拼
        case raw        // 组字串本身兜底
        case english
    }
    var text: String
    /// 选这个候选消耗多少个组字字符（拼音字母或
    /// T9 数字）；剩余组字保留继续出候选。
    var consumed: Int
    /// 对应拼音编码（T9 拼音筛选、学习调频用）。
    var code: String
    var kind: Kind
    var score: Double
    var id: String { "\(text)|\(consumed)|\(code)" }
}

struct ImeResult {
    var candidates: [ImeCandidate] = []
    /// 切分显示，如 ni'hao'ma；T9 显示拼音切分。
    var segmented: String = ""
    /// T9 拼音筛选选项（首段音节），拼音模式为空。
    var syllableOptions: [String] = []
}

final class ImeEngine {
    static let shared = ImeEngine()

    private struct WordEntry {
        var text: String
        var freq: Int
    }

    private struct Edge {
        var to: Int
        var text: String
        var code: String
        var score: Double
        /// exact=词/音节精确；tail=未打完尾音节；
        /// initial=简拼首字母。整句路径质量取最低。
        var quality: Int // 2 exact, 1 tail, 0 initial
    }

    // MARK: 词库索引（懒构建一次，扩展内存友好）

    private lazy var syllables: [String: String] = {
        var dict = PinyinLexicon.syllables
        for (k, v) in Self.extraSyllables where dict[k] == nil {
            dict[k] = v
        }
        return dict
    }()

    private lazy var wordDict: [String: [WordEntry]] = {
        var dict: [String: [WordEntry]] = [:]
        func add(code: String, text: String, freq: Int) {
            var list = dict[code] ?? []
            if let i = list.firstIndex(where: {
                $0.text == text
            }) {
                if freq > list[i].freq { list[i].freq = freq }
            } else {
                list.append(WordEntry(text: text, freq: freq))
            }
            dict[code] = list
        }
        for (code, texts) in PinyinLexicon.words {
            for (i, t) in texts.enumerated() {
                add(code: code, text: t, freq: 70 - i * 6)
            }
        }
        for entry in Self.extraWords {
            add(code: entry.0, text: entry.1, freq: 62)
        }
        for code in dict.keys {
            dict[code]?.sort { $0.freq > $1.freq }
        }
        return dict
    }()

    private lazy var sortedWordCodes: [String] =
        wordDict.keys.sorted()

    /// 简拼索引：首字母串 → [(全拼, 词)]。
    private lazy var initialsIndex:
        [String: [(code: String, text: String, freq: Int)]] = {
        var index: [String: [(String, String, Int)]] = [:]
        for (code, entries) in wordDict {
            guard let parts = segmentSyllables(code),
                  parts.count >= 2 else { continue }
            let initials = parts.compactMap { $0.first }
                .map { String($0) }.joined()
            guard initials.count >= 2 else { continue }
            for e in entries {
                index[initials, default: []]
                    .append((code, e.text, e.freq))
            }
        }
        for key in index.keys {
            index[key]?.sort { $0.2 > $1.2 }
        }
        return index
    }()

    private lazy var sortedInitials: [String] =
        initialsIndex.keys.sorted()

    /// T9：数字编码 → 词 / 音节。
    private lazy var t9WordIndex:
        [String: [(code: String, text: String, freq: Int)]] = {
        var index: [String: [(String, String, Int)]] = [:]
        for (code, entries) in wordDict {
            let digits = Self.t9Encode(code)
            for e in entries {
                index[digits, default: []]
                    .append((code, e.text, e.freq))
            }
        }
        for key in index.keys {
            index[key]?.sort { $0.2 > $1.2 }
        }
        return index
    }()

    private lazy var sortedT9Codes: [String] =
        t9WordIndex.keys.sorted()

    private lazy var t9SyllableIndex: [String: [String]] = {
        var index: [String: [String]] = [:]
        for syllable in syllables.keys {
            index[Self.t9Encode(syllable), default: []]
                .append(syllable)
        }
        for key in index.keys {
            index[key]?.sort {
                charRank(firstChar(of: $0))
                    < charRank(firstChar(of: $1))
            }
        }
        return index
    }()

    /// 常用字序（越靠前越常用），给单字/尾音节排序。
    private lazy var commonRank: [Character: Int] = {
        var rank: [Character: Int] = [:]
        for (i, ch) in Self.commonChars.enumerated()
        where rank[ch] == nil {
            rank[ch] = i
        }
        return rank
    }()

    private func charRank(_ ch: Character?) -> Int {
        guard let ch else { return 999 }
        return commonRank[ch] ?? 500
    }

    private func firstChar(of syllable: String) -> Character? {
        syllables[syllable]?.first
    }

    // MARK: 用户学习（选词调频）

    private static let userDictKey = "yang-kb-userdict-v1"
    private lazy var userCounts: [String: Int] = {
        let defaults = UserDefaults(
            suiteName: "group.com.yang.workbench") ?? .standard
        return defaults.dictionary(forKey: Self.userDictKey)
            as? [String: Int] ?? [:]
    }()

    /// 选词学习：同编码同词计数 +1，下次排序提前。
    func learn(code: String, text: String) {
        guard !code.isEmpty, !text.isEmpty else { return }
        userCounts["\(code)|\(text)", default: 0] += 1
        userCounts["|\(text)", default: 0] += 1
        if userCounts.count > 800 {
            // 只留计数最高的 600 条，防无限膨胀。
            let kept = userCounts.sorted { $0.value > $1.value }
                .prefix(600)
            userCounts = Dictionary(
                uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        let defaults = UserDefaults(
            suiteName: "group.com.yang.workbench") ?? .standard
        defaults.set(userCounts, forKey: Self.userDictKey)
    }

    private func learnBonus(code: String, text: String)
        -> Double {
        let exact = userCounts["\(code)|\(text)"] ?? 0
        let anyCode = userCounts["|\(text)"] ?? 0
        return min(180, Double(exact) * 30)
            + min(60, Double(anyCode) * 8)
    }

    // MARK: 通用 DP 最佳路径

    private struct Path {
        var text: String
        var code: String
        var segments: [String]
        var score: Double
        var quality: Int
        var edges: Int
    }

    /// 在 input 上求覆盖整串的最佳路径；edgesAt 给出
    /// 从位置 i 出发的所有边。无路返回 nil。
    private func bestPath(
        length n: Int,
        edgesAt: (Int) -> [Edge]
    ) -> Path? {
        guard n > 0 else { return nil }
        var dp: [Path?] = Array(repeating: nil, count: n + 1)
        dp[0] = Path(text: "", code: "", segments: [],
                     score: 0, quality: 2, edges: 0)
        for i in 0..<n {
            guard let base = dp[i] else { continue }
            for edge in edgesAt(i) where edge.to > i
                && edge.to <= n {
                let candidate = Path(
                    text: base.text + edge.text,
                    code: base.code + edge.code,
                    segments: base.segments + [edge.code],
                    // 每多切一刀扣分，偏好长词整词。
                    score: base.score + edge.score - 15,
                    quality: min(base.quality, edge.quality),
                    edges: base.edges + 1)
                if let existing = dp[edge.to] {
                    if candidate.score > existing.score
                        || (candidate.score == existing.score
                            && candidate.edges < existing.edges) {
                        dp[edge.to] = candidate
                    }
                } else {
                    dp[edge.to] = candidate
                }
            }
        }
        return dp[n]
    }

    /// 把全拼切成音节（简拼首字母用）：DP 求最少
    /// 音节数，同数偏好长音节在前。
    private func segmentSyllables(_ code: String)
        -> [String]? {
        let chars = Array(code)
        let n = chars.count
        var dp: [[String]?] = Array(repeating: nil, count: n + 1)
        dp[0] = []
        for i in 0..<n {
            guard let base = dp[i] else { continue }
            let maxLen = min(6, n - i)
            for len in stride(from: maxLen, through: 1, by: -1) {
                let sub = String(chars[i..<(i + len)])
                guard syllables[sub] != nil else { continue }
                let candidate = base + [sub]
                if let existing = dp[i + len] {
                    if candidate.count < existing.count {
                        dp[i + len] = candidate
                    }
                } else {
                    dp[i + len] = candidate
                }
            }
        }
        return dp[n]
    }

    /// 前缀范围二分：在已排序数组里找 hasPrefix 的段。
    private func prefixRange(
        _ sorted: [String], prefix: String
    ) -> ArraySlice<String> {
        var lo = 0
        var hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] < prefix { lo = mid + 1 }
            else { hi = mid }
        }
        var end = lo
        while end < sorted.count,
              sorted[end].hasPrefix(prefix) {
            end += 1
        }
        return sorted[lo..<end]
    }

    static func t9Encode(_ pinyin: String) -> String {
        var out = ""
        for ch in pinyin {
            switch ch {
            case "a", "b", "c": out += "2"
            case "d", "e", "f": out += "3"
            case "g", "h", "i": out += "4"
            case "j", "k", "l": out += "5"
            case "m", "n", "o": out += "6"
            case "p", "q", "r", "s": out += "7"
            case "t", "u", "v": out += "8"
            case "w", "x", "y", "z": out += "9"
            default: break
            }
        }
        return out
    }

    // MARK: 拼音候选

    func pinyinCandidates(for rawInput: String) -> ImeResult {
        let input = rawInput.lowercased()
            .filter { $0.isLetter }
        guard !input.isEmpty else { return ImeResult() }
        let chars = Array(input)
        let n = chars.count
        var pool: [ImeCandidate] = []

        func add(_ text: String, consumed: Int, code: String,
                 kind: ImeCandidate.Kind, score: Double) {
            guard !text.isEmpty, consumed > 0 else { return }
            pool.append(ImeCandidate(
                text: text, consumed: consumed, code: code,
                kind: kind,
                score: score + learnBonus(code: code, text: text)))
        }

        // 1) 整句最佳路径（DP 切分）。
        // 两遍 DP：先只用精确边（词/音节），有整句
        // 路径就不用简拼/尾音节边抢切分；没有才放开
        // 简拼与尾音节（nhma、nihaom）。
        let path = bestPath(length: n) { i in
            pinyinEdges(chars: chars, from: i)
                .filter { $0.quality == 2 }
        } ?? bestPath(length: n) { i in
            pinyinEdges(chars: chars, from: i)
        }
        if let path {
            // 多段整句置首；单段/短串不给加成，避免
            // 64→哦个 这类拼凑抢单字候选。
            let bonus: Double = path.edges > 1 && n >= 4
                ? (path.quality == 2 ? 1000
                   : path.quality == 1 ? 420 : 200)
                : 0
            add(path.text, consumed: n, code: path.code,
                kind: path.edges > 1 ? .sentence : .word,
                score: bonus + path.score)
            // 尾部联想：你好→你好吗/呀、谢谢→谢谢你。
            if path.quality == 2,
               let tails = Self.associations[path.text] {
                for (i, tail) in tails.enumerated() {
                    add(path.text + tail, consumed: n,
                        code: path.code, kind: .prediction,
                        score: 380 - Double(i) * 10)
                }
            }
        }

        // 2) 前缀段精确候选：先选前面一段，剩余组字
        //    继续出候选（长句分段上屏的核心）。
        for j in stride(from: n, through: 1, by: -1) {
            let sub = String(chars[0..<j])
            if let entries = wordDict[sub] {
                for e in entries.prefix(4) {
                    add(e.text, consumed: j, code: sub,
                        kind: .word,
                        score: 300 + Double(j) * 12
                            + Double(e.freq))
                }
            }
            if let syllableChars = syllables[sub] {
                let limit = j == n ? 10 : 3
                for (rank, ch) in syllableChars
                    .prefix(limit).enumerated() {
                    add(String(ch), consumed: j, code: sub,
                        kind: .char,
                        score: 210 + Double(j) * 10
                            - Double(rank) * 6
                            - Double(charRank(ch)) * 0.05)
                }
            }
        }

        // 3) 词组前缀联想（还没打完：rongy→荣耀）。
        if n >= 3 {
            for code in prefixRange(sortedWordCodes,
                                    prefix: input)
            where code != input {
                for e in (wordDict[code] ?? []).prefix(2) {
                    add(e.text, consumed: n, code: code,
                        kind: .prediction,
                        score: 400 - Double(code.count - n) * 10
                            + Double(e.freq) * 0.3)
                }
            }
        }

        // 4) 简拼（nh→你好、rysj→荣耀手机）+ 简拼联想。
        if n >= 2 {
            for item in (initialsIndex[input] ?? []).prefix(6) {
                add(item.text, consumed: n, code: item.code,
                    kind: .initials,
                    score: 340 + Double(item.freq) * 0.3)
            }
            if initialsIndex[input] == nil {
                for key in prefixRange(sortedInitials,
                                       prefix: input)
                where key != input {
                    for item in (initialsIndex[key] ?? [])
                        .prefix(2) {
                        add(item.text, consumed: n,
                            code: item.code, kind: .initials,
                            score: 320
                                - Double(key.count - n) * 12
                                + Double(item.freq) * 0.3)
                    }
                }
            }
        }

        // 5) 整串是未打完音节（hon→红、zh→这/中）：
        //    给该音节族的常用字。
        if syllables[input] == nil, n >= 2 {
            var seen = Set<Character>()
            let matches = syllables.keys
                .filter { $0.hasPrefix(input) }
                .sorted {
                    charRank(firstChar(of: $0))
                        < charRank(firstChar(of: $1))
                }
            for syllable in matches.prefix(8) {
                for ch in (syllables[syllable] ?? "")
                    .prefix(2) where seen.insert(ch).inserted {
                    add(String(ch), consumed: n, code: syllable,
                        kind: .char,
                        score: 380 - Double(charRank(ch)) * 0.1)
                }
            }
        }

        // 6) 兜底：组字串本身，永远能上屏。
        add(input, consumed: n, code: input,
            kind: .raw, score: -100)

        return ImeResult(
            candidates: finalize(pool),
            segmented: segmentedDisplay(input: input,
                                        path: path))
    }

    private func pinyinEdges(chars: [Character], from i: Int)
        -> [Edge] {
        let n = chars.count
        var edges: [Edge] = []
        let maxLen = min(14, n - i)
        for len in 1...maxLen {
            let sub = String(chars[i..<(i + len)])
            if let entries = wordDict[sub] {
                for e in entries.prefix(3) {
                    edges.append(Edge(
                        to: i + len, text: e.text, code: sub,
                        score: 40 + Double(len) * 10
                            + Double(e.freq) * 0.6
                            + learnBonus(code: sub, text: e.text),
                        quality: 2))
                }
            }
            if let syllableChars = syllables[sub] {
                for (rank, ch) in syllableChars
                    .prefix(3).enumerated() {
                    edges.append(Edge(
                        to: i + len, text: String(ch), code: sub,
                        score: 10 + Double(len) * 10
                            - Double(rank) * 9
                            - Double(charRank(ch)) * 0.15
                            + learnBonus(code: sub,
                                         text: String(ch)),
                        quality: 2))
                }
            }
            // 简拼边：nh 这类首字母段也能进整句路径
            // （nhma→你好吗）。
            if len >= 2, len <= 6,
               let items = initialsIndex[sub] {
                for item in items.prefix(2) {
                    edges.append(Edge(
                        to: i + len, text: item.text,
                        code: item.code,
                        score: Double(len) * 10
                            + Double(item.freq) * 0.4
                            + learnBonus(code: item.code,
                                         text: item.text),
                        quality: 0))
                }
            }
        }
        // 尾音节边：剩余串是某音节前缀（nihaom 的 m、
        // rongy 的 y），用该音节族最常用字补位，
        // 整句路径不断。
        let rest = String(chars[i..<n])
        if syllables[rest] == nil, rest.count <= 5 {
            // 单字母尾巴用口语续接字（m→吗、b→吧、
            // l→了）；多字母选最短匹配音节的常用字
            // （hon→红、zhon→中）。
            var tailChar: Character?
            if rest.count == 1,
               let mapped = Self.tailChars[chars[i]] {
                tailChar = mapped
            } else {
                let matches = syllables.keys
                    .filter { $0.hasPrefix(rest) }
                    .sorted {
                        if $0.count != $1.count {
                            return $0.count < $1.count
                        }
                        return charRank(firstChar(of: $0))
                            < charRank(firstChar(of: $1))
                    }
                if let best = matches.first {
                    tailChar = firstChar(of: best)
                }
            }
            if let ch = tailChar {
                edges.append(Edge(
                    to: n, text: String(ch), code: rest,
                    score: -10 - Double(charRank(ch)) * 0.05,
                    quality: 1))
            }
        }
        // 单字母首字母字边（w→我、n→你）：简拼长句
        // 兜底，权重最低，不抢正常切分。
        if let ch = Self.initialChars[chars[i]] {
            edges.append(Edge(
                to: i + 1, text: String(ch),
                code: String(chars[i]), score: -25, quality: 0))
        }
        return edges
    }

    private func segmentedDisplay(input: String, path: Path?)
        -> String {
        // zh 这类未打完音节：显示原串，不显示简拼
        // 路径的拼音（zui'hou 会误导）。
        if let path, path.quality == 0,
           syllables.keys.contains(where: {
               $0.hasPrefix(input)
           }) {
            return input
        }
        if let path {
            let expanded = expandSegments(path.segments)
            if expanded.count > 1 {
                return expanded.joined(separator: "'")
            }
        }
        if let parts = segmentSyllables(input), parts.count > 1 {
            return parts.joined(separator: "'")
        }
        return input
    }

    /// 词段再展开成音节显示（nihao→ni'hao）。
    private func expandSegments(_ segments: [String])
        -> [String] {
        segments.flatMap { segment in
            segmentSyllables(segment) ?? [segment]
        }
    }

    // MARK: T9 候选（数字编码 DP 切分）

    func t9Candidates(for rawDigits: String,
                      syllableFilter: String? = nil)
        -> ImeResult {
        let digits = rawDigits.filter { ("2"..."9").contains($0) }
        guard !digits.isEmpty else { return ImeResult() }
        let chars = Array(digits)
        let n = chars.count
        var pool: [ImeCandidate] = []

        func add(_ text: String, consumed: Int, code: String,
                 kind: ImeCandidate.Kind, score: Double) {
            guard !text.isEmpty, consumed > 0 else { return }
            pool.append(ImeCandidate(
                text: text, consumed: consumed, code: code,
                kind: kind,
                score: score + learnBonus(code: code, text: text)))
        }

        // 1) 整句最佳路径：6442662→你好吗。
        let path = bestPath(length: n) { i in
            t9Edges(chars: chars, from: i)
                .filter { $0.quality == 2 }
        } ?? bestPath(length: n) { i in
            t9Edges(chars: chars, from: i)
        }
        if let path {
            let bonus: Double = path.edges > 1 && n >= 4
                ? (path.quality == 2 ? 1000 : 420) : 0
            add(path.text, consumed: n, code: path.code,
                kind: path.edges > 1 ? .sentence : .word,
                score: bonus + path.score)
            if path.quality == 2,
               let tails = Self.associations[path.text] {
                for (i, tail) in tails.enumerated() {
                    add(path.text + tail, consumed: n,
                        code: path.code, kind: .prediction,
                        score: 380 - Double(i) * 10)
                }
            }
        }

        // 2) 前缀段精确候选（分段上屏）。
        for j in stride(from: n, through: 1, by: -1) {
            let sub = String(chars[0..<j])
            for item in (t9WordIndex[sub] ?? []).prefix(5) {
                add(item.text, consumed: j, code: item.code,
                    kind: .word,
                    score: 300 + Double(j) * 12
                        + Double(item.freq))
            }
            for syllable in (t9SyllableIndex[sub] ?? [])
                .prefix(4) {
                for (rank, ch) in (syllables[syllable] ?? "")
                    .prefix(j == n ? 6 : 2).enumerated() {
                    add(String(ch), consumed: j, code: syllable,
                        kind: .char,
                        score: 210 + Double(j) * 10
                            - Double(rank) * 6
                            - Double(charRank(ch)) * 0.05)
                }
            }
        }

        // 3) 词组前缀联想（数字还没打完）。
        if n >= 3 {
            for digitsCode in prefixRange(sortedT9Codes,
                                          prefix: digits)
            where digitsCode != digits {
                for item in (t9WordIndex[digitsCode] ?? [])
                    .prefix(2) {
                    add(item.text, consumed: n, code: item.code,
                        kind: .prediction,
                        score: 400
                            - Double(digitsCode.count - n) * 10
                            + Double(item.freq) * 0.3)
                }
            }
        }

        // 4) 兜底数字串本身。
        add(digits, consumed: n, code: digits,
            kind: .raw, score: -100)

        var candidates = finalize(pool)
        // 拼音筛选：只留首段音节匹配的候选（兜底保留）。
        if let filter = syllableFilter, !filter.isEmpty {
            let filtered = candidates.filter {
                $0.kind == .raw || $0.code.hasPrefix(filter)
            }
            if filtered.count > 1 { candidates = filtered }
        }

        return ImeResult(
            candidates: candidates,
            segmented: path.map {
                expandSegments($0.segments)
                    .joined(separator: "'")
            } ?? digits,
            syllableOptions: t9SyllableOptions(digits: digits))
    }

    private func t9Edges(chars: [Character], from i: Int)
        -> [Edge] {
        let n = chars.count
        var edges: [Edge] = []
        let maxLen = min(16, n - i)
        for len in 1...maxLen {
            let sub = String(chars[i..<(i + len)])
            for item in (t9WordIndex[sub] ?? []).prefix(3) {
                edges.append(Edge(
                    to: i + len, text: item.text, code: item.code,
                    score: 40 + Double(len) * 10
                        + Double(item.freq) * 0.6
                        + learnBonus(code: item.code,
                                     text: item.text),
                    quality: 2))
            }
            for syllable in (t9SyllableIndex[sub] ?? [])
                .prefix(3) {
                if let ch = firstChar(of: syllable) {
                    edges.append(Edge(
                        to: i + len, text: String(ch),
                        code: syllable,
                        score: 10 + Double(len) * 10
                            - Double(charRank(ch)) * 0.15
                            + learnBonus(code: syllable,
                                         text: String(ch)),
                        quality: 2))
                }
            }
        }
        // 尾段边：剩余数字是某音节编码前缀。
        let rest = String(chars[i..<n])
        if t9SyllableIndex[rest] == nil, rest.count <= 5 {
            var bestSyllable: String?
            var bestRank = Int.max
            for (code, syllableList) in t9SyllableIndex
            where code.hasPrefix(rest) {
                for syllable in syllableList {
                    let rank = charRank(firstChar(of: syllable))
                    if rank < bestRank {
                        bestRank = rank
                        bestSyllable = syllable
                    }
                }
            }
            if let syllable = bestSyllable,
               let ch = firstChar(of: syllable) {
                edges.append(Edge(
                    to: n, text: String(ch), code: syllable,
                    score: -10 - Double(bestRank) * 0.05,
                    quality: 1))
            }
        }
        return edges
    }

    /// T9 首段拼音筛选选项：编码是数字串前缀的音节
    /// （64426 → ni / mi），按常用度排。
    private func t9SyllableOptions(digits: String) -> [String] {
        guard digits.count >= 3 else { return [] }
        var options: [String] = []
        for (code, syllableList) in t9SyllableIndex
        where code.count >= 2 && code.count < digits.count
            && digits.hasPrefix(code) {
            options.append(contentsOf: syllableList)
        }
        options.sort {
            charRank(firstChar(of: $0))
                < charRank(firstChar(of: $1))
        }
        return Array(options.prefix(8))
    }

    // MARK: 英文候选

    func englishCandidates(for word: String) -> [ImeCandidate] {
        PinyinLexicon.englishCandidates(for: word).map {
            ImeCandidate(text: $0, consumed: word.count,
                         code: $0, kind: .english, score: 100)
        }
    }

    // MARK: 候选收尾（去重 + 排序 + 截断）

    private func finalize(_ pool: [ImeCandidate])
        -> [ImeCandidate] {
        var best: [String: ImeCandidate] = [:]
        for cand in pool {
            let key = "\(cand.text)|\(cand.consumed)"
            if let existing = best[key] {
                if cand.score > existing.score {
                    best[key] = cand
                }
            } else {
                best[key] = cand
            }
        }
        let sorted = best.values.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.consumed != $1.consumed {
                return $0.consumed > $1.consumed
            }
            return $0.text < $1.text
        }
        return Array(sorted.prefix(40))
    }
}

extension ImeEngine {
    /// 补的音节（原表缺的口语/儿化音）。
    static let extraSyllables: [String: String] = [
        "o": "哦噢", "lo": "咯", "zhei": "这", "dia": "嗲",
        "kei": "刻",
        "fiao": "瞟", "tei": "忒", "rua": "挼", "shuan": "栓",
    ]

    /// 单字母简拼最常用字。
    static let initialChars: [Character: Character] = [
        "b": "不", "c": "吃", "d": "的", "f": "发",
        "g": "个", "h": "好", "j": "就", "k": "看",
        "l": "了", "m": "吗", "n": "你", "p": "怕",
        "q": "去", "r": "人", "s": "是", "t": "他",
        "w": "我", "x": "想", "y": "有", "z": "在",
    ]

    /// 未打完单字母尾巴的口语续接字。
    static let tailChars: [Character: Character] = [
        "b": "吧", "d": "的", "l": "了", "m": "吗",
        "n": "呢", "y": "呀", "h": "好", "w": "我",
        "g": "个", "s": "是", "z": "在", "r": "人",
        "t": "他", "j": "就", "q": "去", "x": "想",
        "c": "吃", "f": "发", "k": "看", "p": "怕",
    ]

    /// 尾部联想：整句/词后最常见的续接。
    static let associations: [String: [String]] = [
        "你好": ["吗", "呀"], "谢谢": ["你", "您"],
        "在吗": ["？"], "好的": ["，收到"],
        "我": ["们", "想", "是"], "你": ["好", "们", "是"],
        "荣耀": ["手机", "平板"], "手机": ["壳", "膜"],
        "多少": ["钱"], "什么": ["时候", "意思"],
        "怎么": ["样", "办"], "可以": ["吗", "的"],
        "没问题": ["，包在我身上"], "稍等": ["一下"],
        "马上": ["到", "来"], "今天": ["晚上", "下午"],
        "明天": ["见", "早上"], "生日": ["快乐"],
        "恭喜": ["发财"], "注意": ["安全"],
        "辛苦": ["了"], "麻烦": ["你", "了"],
        "不好意思": ["，打扰了"], "对不起": ["，我错了"],
        "优惠": ["价", "券"], "价格": ["多少"],
        "库存": ["还有吗"], "现货": ["吗"],
        "国补": ["后多少"], "分期": ["免息"],
        "微信": ["号", "支付"], "电话": ["号码"],
        "地址": ["在哪里"], "时间": ["到了"],
        "工作": ["顺利"], "身体": ["健康"],
        "一路": ["平安"], "万事": ["如意"],
    ]

    /// 常用字序（手工整理的高频字表，仅用于排序）。
    static let commonChars =
        "的一是了不在有个人这上中大为来我到出要以时和地们得可下对生也子就道他会多发于自之用年过家学对可她里后小么心多天而能好都然没日于起还发成事只作当想看文无开手十用主行方又如前所本见经头面公同三已老从动两长知民样现分将外但身些与高意进把法此好回二理起小物现实加量都两体制机当使点从业本去把性好应开它合还因由其些然前外天政四日那社义事平形相全表间样与关各重新线内数正心反你明看原又么利比或但质气第向道命此变条只没结解问意建月公无系军很情者最立代想已通并提直题党程展五果料象员革位入常文总次品式活设及管特件长求老头基资边流路级少图山统接知较将组见计别她手角期根论运农指几九区强放决西被干做必战先回则任取据处队南给色光门即保治北造百规热领七海口东导器压志世金增争济阶油思术极交受联什认六共权收证改清己美再采转更单风切打白教速花带安场身车例真务具万每目至达走积示议声报斗完类八离华名确才科张信马节话米整空元况今集温传土许步群广石记需段研界拉林律叫且究观越织装影算低持音众书布复容儿须际商非验连断深难近矿千周委素技备半办青省列习响约支般史感劳便团往酸历市克何除消构府称太准精值号率族维划选标写存候毛亲快效斯院查江型眼王按格养易置派层片始却专状育厂京识适属圆包火住调满县局照参红细引听该铁价严龙飞"

    /// 扩充词库（手工整理：日常 + 门店 + 数码）。
    /// 格式：全拼=词1/词2，空格分隔。
    static let extraWords: [(String, String)] = {
        let raw = """
        rongyaoshouji=荣耀手机 nihaoma=你好吗 xiexieni=谢谢你 \
        zaoshanghao=早上好 wanshanghao=晚上好 wanan=晚安 \
        zaoan=早安 shengrikuaile=生日快乐 xinniankuaile=新年快乐 \
        gongxifacai=恭喜发财 yilupingan=一路平安 wanshiruyi=万事如意 \
        dianzhang=店长 dianyuan=店员 guke=顾客 shoujia=售价 \
        youhuijia=优惠价 daoshoujia=到手价 butie=补贴 \
        guojiabutie=国家补贴 yunshanfu=云闪付 huabei=花呗 \
        baitiao=白条 mianxi=免息 shoufu=首付 yuegong=月供 \
        jiuji=旧机 huishou=回收 gujia=估价 tiemo=贴膜 \
        shoujike=手机壳 ganghuamo=钢化膜 chongdianqi=充电器 \
        chongdianbao=充电宝 kuaichongtou=快充头 lanya=蓝牙 \
        zhinengshoubiao=智能手表 pingbandiannao=平板电脑 \
        bijiben=笔记本 xianshiqi=显示器 jianpan=键盘 \
        shubiao=鼠标 luyouqi=路由器 yunxingneicun=运行内存 \
        jishenneicun=机身内存 shexiangtou=摄像头 zhushe=主摄 \
        qianzhi=前置 houzhi=后置 yejing=夜景 fangdou=防抖 \
        shuaxinlv=刷新率 fenbianlv=分辨率 liangdu=亮度 \
        huyan=护眼 dianchirongliang=电池容量 chuliqi=处理器 \
        xinpian=芯片 xitong=系统 shengji=升级 gengxin=更新 \
        beifen=备份 huifu=恢复 shuaji=刷机 jiesuo=解锁 \
        mima=密码 zhiwen=指纹 mianbushibie=面部识别 \
        renlianshibie=人脸识别 baoxiuqi=保修期 suipingxian=碎屏险 \
        yanbao=延保 weixiu=维修 huanping=换屏 \
        huandianchi=换电池 jiance=检测 guzhang=故障 \
        heiping=黑屏 siji=死机 kadun=卡顿 fare=发热 \
        haodian=耗电 xinhao=信号 wangluo=网络 liuliang=流量 \
        taocan=套餐 kuandai=宽带 yingyeting=营业厅 \
        dingdan=订单 yuding=预订 yuyue=预约 daohuo=到货 \
        quehuo=缺货 buhuo=补货 pandian=盘点 xiaoliang=销量 \
        yeji=业绩 ticheng=提成 paiban=排班 jiaoban=交班 \
        zaoban=早班 wanban=晚班 xiuxi=休息 qingjia=请假 \
        jiaban=加班 kaihui=开会 peixun=培训 huodong=活动 \
        cuxiao=促销 zengpin=赠品 lipin=礼品 choujiang=抽奖 \
        zajindan=砸金蛋 zhibo=直播 tuangou=团购 miaosha=秒杀 \
        pindan=拼单 baojia=报价 dijia=底价 chengben=成本 \
        lirun=利润 cangku=仓库 jinhuo=进货 chuhuo=出货 \
        tuihuo=退货 huanhuo=换货 kefu=客服 tousu=投诉 \
        pingjia=评价 haoping=好评 chaping=差评 huifang=回访 \
        genjin=跟进 yixiang=意向 chengjiao=成交 qiandan=签单 \
        kaidan=开单 shouyin=收银 saoma=扫码 fukuanma=付款码 \
        erweima=二维码 tiaoxingma=条形码 chuanhao=串号 \
        jihuo=激活 kaiji=开机 guanji=关机 chongqi=重启 \
        shezhi=设置 zhuomian=桌面 tubiao=图标 yingyong=应用 \
        ruanjian=软件 yingjian=硬件 zhanghao=账号 denglu=登录 \
        zhuce=注册 yanzhengma=验证码 duanxin=短信 \
        tongzhi=通知 xiaoxi=消息 pengyouquan=朋友圈 \
        gongzhonghao=公众号 xiaochengxu=小程序 \
        qiyeweixin=企业微信 dingding=钉钉 feishu=飞书 \
        juede=觉得 renwei=认为 dasuan=打算 jueding=决定 \
        xuanze=选择 bijiao=比较 kaolu=考虑 shangliang=商量 \
        taolun=讨论 jieshi=解释 shuoming=说明 jieshao=介绍 \
        tuijian=推荐 jianyi=建议 yijian=意见 xiangfa=想法 \
        wenti=问题 daan=答案 fangfa=方法 banfa=办法 \
        yuanyin=原因 jieguo=结果 qingkuang=情况 shiqing=事情 \
        dongxi=东西 difang=地方 shihou=时候 like=立刻 \
        ganjin=赶紧 manman=慢慢 kuaidian=快点 dengdeng=等等 \
        yiqi=一起 yigong=一共 quanbu=全部 bufen=部分 \
        dabufen=大部分 chabuduo=差不多 tebie=特别 \
        feichang=非常 shifen=十分 xiangdang=相当 gengjia=更加 \
        yuelaiyue=越来越 yijing=已经 cengjing=曾经 \
        ganggang=刚刚 zhengzai=正在 jiangyao=将要 kuaiyao=快要 \
        yizhi=一直 jingchang=经常 youshihou=有时候 ouer=偶尔 \
        conglai=从来 yongyuan=永远 zanshi=暂时 linshi=临时 \
        tiqian=提前 zhunshi=准时 chidao=迟到 zaodao=早到 \
        wandian=晚点 baba=爸爸 mama=妈妈 gege=哥哥 \
        jiejie=姐姐 didi=弟弟 meimei=妹妹 erzi=儿子 \
        nver=女儿 haizi=孩子 baobao=宝宝/包包 laogong=老公 \
        laopo=老婆 zhangfu=丈夫 qizi=妻子 fumu=父母 \
        yeye=爷爷 nainai=奶奶 waigong=外公 waipo=外婆 \
        shushu=叔叔 ayi=阿姨 linju=邻居 tongxue=同学 \
        nanpengyou=男朋友 nvpengyou=女朋友 keren=客人 \
        zhuren=主人 siji=司机 kuaidiyuan=快递员 \
        waimaiyuan=外卖员 fuwuyuan=服务员 shouhuoyuan=售货员 \
        daogou=导购 jingli=经理 zhuguan=主管 yuangong=员工 \
        xinren=新人 shifu=师傅 xiaojie=小姐 dage=大哥 \
        dajie=大姐 zaofan=早饭 wufan=午饭 wanfan=晚饭 \
        yexiao=夜宵 waimai=外卖 kuaidi=快递 baoguo=包裹 \
        maicai=买菜 zuofan=做饭 xiwan=洗碗 xizao=洗澡 \
        shuaya=刷牙 xilian=洗脸 shutou=梳头 huazhuang=化妆 \
        chuanyi=穿衣 yifu=衣服 kuzi=裤子 xiezi=鞋子 \
        wazi=袜子 maozi=帽子 yanjing=眼镜 yaoshi=钥匙 \
        qianbao=钱包 xianjin=现金 lingqian=零钱 \
        yinhangka=银行卡 xinyongka=信用卡 xingshizheng=行驶证 \
        chepai=车牌 jiayou=加油 tingche=停车 duche=堵车 \
        honglvdeng=红绿灯 lukou=路口 xiaoqu=小区 louxia=楼下 \
        loushang=楼上 dianti=电梯 louti=楼梯 fangjian=房间 \
        keting=客厅 woshi=卧室 chufang=厨房 \
        weishengjian=卫生间 yangtai=阳台 chuanghu=窗户 \
        kongtiao=空调 bingxiang=冰箱 xiyiji=洗衣机 \
        shafa=沙发 zhuozi=桌子 yizi=椅子 chuangshang=床上 \
        beizi=被子 zhentou=枕头 shangwu=上午 zhongwu=中午 \
        xiawu=下午 wanshang=晚上 zaoshang=早上 yeli=夜里 \
        lingchen=凌晨 zhoumo=周末 xingqi=星期 xingqiji=星期几 \
        yuefen=月份 jinnian=今年 mingnian=明年 qunian=去年 \
        benyue=本月 shanggeyue=上个月 xiageyue=下个月 \
        shengri=生日 jieri=节日 chunjie=春节 zhongqiu=中秋 \
        guoqing=国庆 yuandan=元旦 zhounian=周年 \
        jinianri=纪念日 jiaqi=假期 fangjia=放假 chuchai=出差 \
        lvyou=旅游 daojia=到家 chufa=出发 daoda=到达 \
        fanhui=返回 likai=离开 huilai=回来 guoqu=过去 \
        guolai=过来 jinqu=进去 chulai=出来 shangqu=上去 \
        xialai=下来 nanguo=难过 shangxin=伤心 zhaoji=着急 \
        danxin=担心 leile=累了 ele=饿了 kele=渴了 \
        kunle=困了 touteng=头疼 duziteng=肚子疼 ganmao=感冒 \
        fashao=发烧 kesou=咳嗽 chiyao=吃药 dazhen=打针 \
        zhuyuan=住院 chuyuan=出院 yundong=运动 paobu=跑步 \
        youyong=游泳 daqiu=打球 jianshen=健身 jianfei=减肥 \
        buhaoyisi=不好意思 duibuqi=对不起 meiguanxi=没关系 \
        bukeqi=不客气 mafanni=麻烦你 xinkule=辛苦了 \
        gongxi=恭喜 zhuni=祝你 xiwangni=希望你 \
        zhuyianquan=注意安全 zaodianxiuxi=早点休息 \
        mingtianjian=明天见 huitoujian=回头见 zaijian=再见 \
        baibai=拜拜 wuan=午安 nuli=努力 jianchi=坚持 \
        chenggong=成功 shibai=失败 shunli=顺利 pingan=平安 \
        kuaile=快乐 xingfu=幸福 meihao=美好 piaoliang=漂亮 \
        haokan=好看 haochi=好吃 haoting=好听 haowan=好玩 \
        youyisi=有意思 meiyisi=没意思 wuliao=无聊 youqu=有趣 \
        lihai=厉害 youxiu=优秀 congming=聪明 renzhen=认真 \
        zixi=仔细 fangbian=方便 mafan=麻烦 jiandan=简单 \
        fuza=复杂 rongyi=容易 kunnan=困难 zhongyao=重要 \
        biyao=必要 zhuyao=主要 jiben=基本 yiban=一般/一半 \
        putong=普通 teshu=特殊 zhengchang=正常 qiguai=奇怪 \
        youming=有名 chuming=出名 liuxing=流行 shimao=时髦 \
        pianyi=便宜 guile=贵了 huasuan=划算 shihui=实惠 \
        mianfei=免费 dazhe=打折 youhuiquan=优惠券 \
        manjian=满减 jifen=积分 huiyuan=会员 huiyuanka=会员卡 \
        yige=一个 liangge=两个 sange=三个 zhege=这个 \
        nage=那个/哪个 meige=每个 jige=几个 yici=一次 \
        yibian=一遍 diyige=第一个 zuihao=最好 zuida=最大 \
        zuixiao=最小 zuigao=最高 zuidi=最低 zuiduo=最多 \
        zuishao=最少 zuikuai=最快 zuiman=最慢 zuiyuan=最远 \
        genghao=更好 gengda=更大 gengduo=更多 gengshao=更少 \
        gengkuai=更快 qingtian=晴天 yintian=阴天 \
        guafeng=刮风 dalei=打雷 shandian=闪电 caihong=彩虹 \
        wendu=温度 jiangwen=降温 shengwen=升温 lengle=冷了 \
        rele=热了 liangkuai=凉快 nuanhuo=暖和 ganzao=干燥 \
        chaoshi=潮湿 kongqi=空气 wumai=雾霾 beijing=北京 \
        shanghai=上海 guangzhou=广州 shenzhen=深圳 \
        hangzhou=杭州 nanjing=南京 chengdu=成都 \
        chongqing=重庆 wuhan=武汉 xian=西安 suzhou=苏州 \
        tianjin=天津 zhengzhou=郑州 changsha=长沙 \
        hefei=合肥 fuzhou=福州 xiamen=厦门 qingdao=青岛 \
        dalian=大连 shenyang=沈阳 haerbin=哈尔滨 \
        kunming=昆明 guiyang=贵阳 nanning=南宁 haikou=海口 \
        sanya=三亚 lasa=拉萨 wulumuqi=乌鲁木齐 zhongguo=中国 \
        meiguo=美国 riben=日本 hanguo=韩国 yingguo=英国 \
        faguo=法国 deguo=德国 taiguo=泰国 yuenan=越南 \
        xinjiapo=新加坡 malaixiya=马来西亚 \
        wohaole=我好了 wohuilaile=我回来了 \
        nizaiganma=你在干嘛 chilesama=吃了吗 \
        shuilema=睡了吗 daolema=到了吗 \
        zenmeyang=怎么样 haomeihao=好没好 \
        youkongma=有空吗 fangbianma=方便吗 \
        kanyixia=看一下 dengyixia=等一下 \
        shaohoubangni=稍后帮你 \
        meiyou=没有 bushi=不是 \
        shide=是的 duide=对的 haoya=好呀 xingde=行的 \
        buxing=不行 buyao=不要 buneng=不能 buhui=不会 \
        buxiang=不想 buzhi=不知 bucuo=不错 buhao=不好 \
        henhao=很好 zhende=真的 jiade=假的 kenengshi=可能是 \
        yinggaishi=应该是 jiushi=就是 haiyou=还有 \
        yehao=也好 doushi=都是 douhao=都好 \
        quanbuhao=全部好 zhuyidian=注意点 \
        xiaoxindian=小心点 manmanlai=慢慢来 \
        buyongxie=不用谢 buxie=不谢 weishenmene=为什么呢 \
        zenmeban=怎么办 zenmeshuo=怎么说 \
        shenmeyisi=什么意思 shenmeshihou=什么时候 \
        duoshaoqian=多少钱 guiyidian=贵一点 \
        pianyidian=便宜一点 zaipianyi=再便宜 \
        zuidiyouhui=最低优惠 huodongjia=活动价 \
        tesong=特送 zengsong=赠送 maizeng=买赠 \
        \
        yuanzhuang=原装 zhengpin=正品 quanxin=全新 \
        erjishou=二手 jiuwu=九五 xinji=新机 \
        yangji=样机 tiyanji=体验机 zhanji=展机 \
        kucunliang=库存量 buhuozhong=补货中 \
        yudingzhong=预订中 daohuole=到货了 \
        meihuo=没货 youhuo=有货 \
        mingtiandao=明天到 houtiandao=后天到 \
        jintianfa=今天发 mingtianda=明天达 \
        kuaisong=快送 tongcheng=同城 ziti=自提 \
        songhuoshangmen=送货上门 anzhuan=安装 \
        tiaoshi=调试 jiaoni=教你 caozuo=操作 \
        shiyong=使用 jiaocheng=教程 shuoming=说明 \
        wendang=文档 ziliao=资料 \
        faxinxia=发信息 fageini=发给你 faguolai=发过来 \
        fatu=发图 shipintonghua=视频通话 yuyintonghua=语音通话 \
        dakai=打开 guanbi=关闭 dianji=点击 \
        huadong=滑动 shanghua=上滑 xiahua=下滑 \
        zuohua=左滑 youhua=右滑 dianan=点按 \
        changan=长按 shuangji=双击 shoushi=手势 \
        zhendong=震动 tishi=提示 tanchuang=弹窗 \
        dingbu=顶部 dibu=底部 zuobian=左边 \
        youbian=右边 zhongjian=中间 zuoshang=左上 \
        youshang=右上 zuoxia=左下 youxia=右下 duoshaoqian=多少钱 zenmemai=怎么卖 youmeiyou=有没有 shibushi=是不是 haobuhao=好不好 xingbuxing=行不行 kebukeyi=可不可以 nengbuneng=能不能 yaobuyao=要不要 qubuqu=去不去 laibulai=来不来 maibumai=买不买 guibugui=贵不贵 yuanbuyuan=远不远 dabuda=大不大 xiaobuxiao=小不小 duobuduo=多不多
        """
        var out: [(String, String)] = []
        for token in raw.split(whereSeparator: {
            $0 == " " || $0 == "\n"
        }) {
            let parts = token.split(separator: "=",
                                    maxSplits: 1)
            guard parts.count == 2 else { continue }
            for text in parts[1].split(separator: "/") {
                out.append((String(parts[0]), String(text)))
            }
        }
        return out
    }()
}
