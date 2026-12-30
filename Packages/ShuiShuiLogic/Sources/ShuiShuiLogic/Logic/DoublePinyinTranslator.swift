import Foundation

/// Pure-Swift translator for the four mainstream Double Pinyin schemes:
/// - `flypy` (小鹤双拼 / `shuishui_double_flypy`)
/// - `zrm`   (自然码双拼 / `shuishui_double_zrm`)
/// - `mspy`  (微软双拼 / `shuishui_double_mspy`, supports `;` and `y` for `ing`)
/// - `sogou` (搜狗双拼 / `shuishui_double_sogou`, supports `;` and `y` for `ing`)
///
/// Builds exact reverse lookup tables `(2-key double code -> [valid Mandarin full syllables])`
/// from the canonical Mandarin syllable inventory using the exact algebra rules of each scheme.
public enum DoublePinyinTranslator {
    public enum Scheme: String, CaseIterable, Sendable {
        case flypy = "shuishui_double_flypy"
        case zrm = "shuishui_double_zrm"
        case mspy = "shuishui_double_mspy"
        case sogou = "shuishui_double_sogou"

        public init?(schemaID: String) {
            self.init(rawValue: schemaID)
        }

        public init?(pinyinScheme: PinyinScheme) {
            switch pinyinScheme {
            case .full: return nil
            case .flypy: self = .flypy
            case .zrm: self = .zrm
            case .mspy: self = .mspy
            case .sogou: self = .sogou
            }
        }

        public var allowsSemicolon: Bool {
            self == .mspy || self == .sogou
        }
    }

    private struct SchemeTables: Sendable {
        let pairToSyllables: [String: [String]]
        let initialKeyToPrefixes: [Character: [String]]
    }

    private static let allMandarinSyllables: [String] = [
        "a", "ai", "an", "ang", "ao",
        "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biao", "bie", "bin", "bing", "bo", "bu",
        "ca", "cai", "can", "cang", "cao", "ce", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo", "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo",
        "da", "dai", "dan", "dang", "dao", "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding", "diu", "dong", "dou", "du", "duan", "dui", "dun", "duo",
        "e", "ei", "en", "eng", "er",
        "fa", "fan", "fang", "fei", "fen", "feng", "fiao", "fo", "fou", "fu",
        "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo",
        "ha", "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui", "hun", "huo",
        "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun",
        "ka", "kai", "kan", "kang", "kao", "ke", "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo",
        "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao", "lie", "lin", "ling", "liu", "lo", "long", "lou", "lu", "luan", "lun", "luo", "lv", "lve",
        "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian", "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu",
        "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen", "neng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu", "nong", "nou", "nu", "nuan", "nun", "nuo", "nv", "nve",
        "o", "ou",
        "pa", "pai", "pan", "pang", "pao", "pei", "pen", "peng", "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu",
        "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong", "qiu", "qu", "quan", "que", "qun",
        "ran", "rang", "rao", "re", "ren", "reng", "ri", "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo",
        "sa", "sai", "san", "sang", "sao", "se", "sen", "seng", "sha", "shai", "shan", "shang", "shao", "she", "shei", "shen", "sheng", "shi", "shou", "shu", "shua", "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si", "song", "sou", "su", "suan", "sui", "sun", "suo",
        "ta", "tai", "tan", "tang", "tao", "te", "tei", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou", "tu", "tuan", "tui", "tun", "tuo",
        "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu",
        "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan", "xue", "xun",
        "ya", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you", "yu", "yuan", "yue", "yun",
        "za", "zai", "zan", "zang", "zao", "ze", "zei", "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng", "zhi", "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo", "zi", "zong", "zou", "zu", "zuan", "zui", "zun", "zuo",
    ]

    private static let tablesByScheme: [Scheme: SchemeTables] = {
        var result: [Scheme: SchemeTables] = [:]
        for scheme in Scheme.allCases {
            result[scheme] = buildTables(for: scheme)
        }
        return result
    }()

    /// Returns all valid full Mandarin syllables that map to the given 2-key double-pinyin `pair`.
    public static func syllables(forPair pair: String, scheme: Scheme) -> [String] {
        guard pair.count == 2 else { return [] }
        return tablesByScheme[scheme]?.pairToSyllables[pair.lowercased()] ?? []
    }

    /// Returns valid full-pinyin prefixes (initials/zero-initials) corresponding to a single leading key.
    public static func initialPrefixes(for key: Character, scheme: Scheme) -> [String] {
        let lower = Character(String(key).lowercased())
        return tablesByScheme[scheme]?.initialKeyToPrefixes[lower] ?? []
    }

    /// Translates a double-pinyin key sequence into its canonical sequence of full-pinyin syllable sets
    /// (one `[String]` per 2-key syllable). Trailing unpaired key (if odd length) is returned in `trailingInitial`.
    public static func segment(_ rawCode: String, scheme: Scheme) -> (syllableChoices: [[String]], trailingInitial: Character?) {
        let cleaned = rawCode.lowercased().filter { ch in
            (ch >= "a" && ch <= "z") || (scheme.allowsSemicolon && ch == ";")
        }
        let chars = Array(cleaned)
        var choices: [[String]] = []
        choices.reserveCapacity(chars.count / 2)
        var idx = 0
        while idx + 1 < chars.count {
            let pair = String([chars[idx], chars[idx + 1]])
            choices.append(syllables(forPair: pair, scheme: scheme))
            idx += 2
        }
        let trailing: Character? = idx < chars.count ? chars[idx] : nil
        return (choices, trailing)
    }

    /// Convenience helper returning the primary full-pinyin string for an unambiguous double-pinyin input,
    /// or `nil` if any 2-key pair is invalid.
    public static func primaryFullPinyin(for rawCode: String, scheme: Scheme) -> String? {
        let (choices, trailing) = segment(rawCode, scheme: scheme)
        guard trailing == nil, !choices.isEmpty else { return nil }
        var parts: [String] = []
        parts.reserveCapacity(choices.count)
        for options in choices {
            guard let first = options.first else { return nil }
            parts.append(first)
        }
        return parts.joined(separator: " ")
    }

    /// Encodes a single valid full Mandarin syllable into all accepted 2-key double-pinyin codes for `scheme`.
    public static func encodeSyllable(_ syllable: String, scheme: Scheme) -> [String] {
        let s = syllable.lowercased()
        let initial: String
        let finalPart: String
        if s.hasPrefix("zh") || s.hasPrefix("ch") || s.hasPrefix("sh") {
            initial = String(s.prefix(2))
            finalPart = String(s.dropFirst(2))
        } else if let first = s.first, !"aoe".contains(first) {
            initial = String(first)
            finalPart = String(s.dropFirst())
        } else {
            initial = ""
            finalPart = s
        }

        // Zero-initial syllables (a, ai, an, ang, ao, e, ei, en, eng, er, o, ou)
        if initial.isEmpty {
            return encodeZeroInitial(finalPart, scheme: scheme)
        }

        let initKey: String
        switch initial {
        case "zh": initKey = "v"
        case "ch": initKey = "i"
        case "sh": initKey = "u"
        default: initKey = initial
        }

        var finalKeys = encodeFinal(finalPart, initial: initial, scheme: scheme)
        // Standard Rime rule: derive/^([jqxy])u$/$1v/
        if (initial == "j" || initial == "q" || initial == "x" || initial == "y") && finalPart == "u" {
            finalKeys.append("v")
        }

        var out: [String] = []
        for fk in finalKeys {
            let pair = initKey + fk
            if pair.count == 2 && !out.contains(pair) {
                out.append(pair)
            }
        }
        return out
    }

    // MARK: - Scheme Algebra Rules

    private static func encodeZeroInitial(_ full: String, scheme: Scheme) -> [String] {
        switch scheme {
        case .mspy, .sogou:
            // xform/^([aoe].*)$/O$1/
            if full.count == 1 {
                return ["o" + full]
            }
            let fKeys = encodeFinal(full, initial: "", scheme: scheme)
            return fKeys.map { "o" + $0 }.filter { $0.count == 2 }

        case .flypy, .zrm:
            // Single-letter: a->aa, e->ee, o->oo
            if full.count == 1 {
                return [full + full]
            }
            // 2-letter zero-initial (ai, an, ao, ei, en, er, ou): direct form + first-letter + final-key
            var results: [String] = []
            if full.count == 2 {
                results.append(full)
            }
            if let lead = full.first {
                for fk in encodeFinal(full, initial: "", scheme: scheme) {
                    let pair = String(lead) + fk
                    if pair.count == 2 && !results.contains(pair) {
                        results.append(pair)
                    }
                }
            }
            return results
        }
    }

    private static func encodeFinal(_ fin: String, initial: String, scheme: Scheme) -> [String] {
        if fin.count == 1 {
            // Single vowel finals: a, e, i, o, u, v
            return [fin]
        }
        switch scheme {
        case .flypy:
            switch fin {
            case "iu": return ["q"]
            case "ei": return ["w"]
            case "uan": return ["r"]
            case "ue", "ve": return ["t"]
            case "un": return ["y"]
            case "uo": return ["o"]
            case "ie": return ["p"]
            case "ong", "iong": return ["s"]
            case "ing", "uai": return ["k"]
            case "ai": return ["d"]
            case "en": return ["f"]
            case "eng": return ["g"]
            case "iang", "uang": return ["l"]
            case "ang": return ["h"]
            case "ian": return ["m"]
            case "an": return ["j"]
            case "ou": return ["z"]
            case "ia", "ua": return ["x"]
            case "iao": return ["n"]
            case "ao": return ["c"]
            case "ui": return ["v"]
            case "in": return ["b"]
            case "er": return ["r"]
            default: return []
            }

        case .zrm:
            switch fin {
            case "iu": return ["q"]
            case "ia", "ua": return ["w"]
            case "uan", "van": return ["r"]
            case "ue", "ve": return ["t"]
            case "ing", "uai": return ["y"]
            case "uo": return ["o"]
            case "un", "vn": return ["p"]
            case "ong", "iong": return ["s"]
            case "iang", "uang": return ["d"]
            case "en": return ["f"]
            case "eng": return ["g"]
            case "ang": return ["h"]
            case "ian": return ["m"]
            case "an": return ["j"]
            case "iao": return ["c"]
            case "ao": return ["k"]
            case "ai": return ["l"]
            case "ei": return ["z"]
            case "ie": return ["x"]
            case "ui": return ["v"]
            case "ou": return ["b"]
            case "in": return ["n"]
            case "er": return ["r"]
            default: return []
            }

        case .mspy:
            switch fin {
            case "iu": return ["q"]
            case "ia", "ua": return ["w"]
            case "uan", "er": return ["r"]
            case "ue": return ["t"]
            case "ve": return ["v"]
            case "ing": return [";", "y"]
            case "uai": return ["y"]
            case "uo": return ["o"]
            case "un", "vn": return ["p"]
            case "ong", "iong": return ["s"]
            case "iang", "uang": return ["d"]
            case "en": return ["f"]
            case "eng": return ["g"]
            case "ang": return ["h"]
            case "ian": return ["m"]
            case "an": return ["j"]
            case "iao": return ["c"]
            case "ao": return ["k"]
            case "ai": return ["l"]
            case "ei": return ["z"]
            case "ie": return ["x"]
            case "ui": return ["v"]
            case "ou": return ["b"]
            case "in": return ["n"]
            default: return []
            }

        case .sogou:
            switch fin {
            case "iu": return ["q"]
            case "ia", "ua": return ["w"]
            case "uan", "er": return ["r"]
            case "ue", "ve": return ["t"]
            case "ing": return [";", "y"]
            case "uai": return ["y"]
            case "uo": return ["o"]
            case "un", "vn": return ["p"]
            case "ong", "iong": return ["s"]
            case "iang", "uang": return ["d"]
            case "en": return ["f"]
            case "eng": return ["g"]
            case "ang": return ["h"]
            case "ian": return ["m"]
            case "an": return ["j"]
            case "iao": return ["c"]
            case "ao": return ["k"]
            case "ai": return ["l"]
            case "ei": return ["z"]
            case "ie": return ["x"]
            case "ui": return ["v"]
            case "ou": return ["b"]
            case "in": return ["n"]
            default: return []
            }
        }
    }

    private static func buildTables(for scheme: Scheme) -> SchemeTables {
        var map: [String: [String]] = [:]
        var initials: [Character: Set<String>] = [:]
        for syl in allMandarinSyllables {
            let pairs = encodeSyllable(syl, scheme: scheme)
            for pair in pairs {
                if var list = map[pair] {
                    if !list.contains(syl) {
                        list.append(syl)
                        map[pair] = list
                    }
                } else {
                    map[pair] = [syl]
                }
                if let first = pair.first {
                    initials[first, default: []].insert(syl)
                }
            }
        }
        let sortedInitials = initials.mapValues { Array($0).sorted() }
        return SchemeTables(pairToSyllables: map, initialKeyToPrefixes: sortedInitials)
    }
}
