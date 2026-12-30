import Foundation

/// Predicts valid next QWERTY letters for an in-progress Mandarin full-pinyin syllable
/// so `HitTestBiasEngine` can gently expand invisible hit targets for likely next keys.
public enum PinyinNextKeyPredictor {
    /// Complete set of standard Mandarin pinyin syllables (plus `v` aliases for `ü`).
    private static let validSyllables: [String] = [
        "a", "ai", "an", "ang", "ao",
        "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biao", "bie", "bin", "bing", "bo", "bu",
        "ca", "cai", "can", "cang", "cao", "ce", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo", "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo",
        "da", "dai", "dan", "dang", "dao", "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding", "diu", "dong", "dou", "du", "duan", "dui", "dun", "duo",
        "e", "ei", "en", "eng", "er",
        "fa", "fan", "fang", "fei", "fen", "feng", "fiao", "fo", "fou", "fu",
        "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo",
        "ha", "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hm", "hng", "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui", "hun", "huo",
        "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun",
        "ka", "kai", "kan", "kang", "kao", "ke", "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo",
        "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao", "lie", "lin", "ling", "liu", "lo", "long", "lou", "lu", "luan", "lue", "lun", "luo", "lv", "lve",
        "m", "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian", "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu",
        "n", "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen", "neng", "ng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu", "nong", "nou", "nu", "nuan", "nue", "nun", "nuo", "nv", "nve",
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

    private static let syllableSet: Set<String> = Set(validSyllables)

    /// Precomputed map from every strict syllable prefix (length 1...5) to its valid next characters.
    private static let nextLettersByPrefix: [String: Set<Character>] = {
        var table: [String: Set<Character>] = [:]
        for syllable in validSyllables {
            let chars = Array(syllable)
            guard chars.count >= 2 else { continue }
            var prefix = ""
            for i in 0..<(chars.count - 1) {
                prefix.append(chars[i])
                table[prefix, default: []].insert(chars[i + 1])
            }
        }
        return table
    }()

    /// Returns QWERTY key IDs (`qwerty.<letter>`) that should receive a hit-test bias
    /// given the current composing pinyin string (preedit or raw ASCII buffer).
    ///
    /// Bias is only applied when the trailing unfinished syllable constrains the next letter
    /// to a small set (1...10 letters). When a syllable is already complete (e.g. `ni`, `zhong`),
    /// the user may start any new syllable, so no bias is returned.
    public static func preferredKeyIDs(for composingText: String) -> Set<String> {
        let letters = extractTrailingSegment(from: composingText)
        guard !letters.isEmpty else { return [] }

        // If the trailing segment is already a complete syllable, the user may either extend it
        // (e.g. `an` -> `ang`) or begin any new initial, so avoid biasing against new initials.
        if syllableSet.contains(letters) {
            return []
        }

        // First try the exact trailing segment (e.g. `zh`, `zho`, `zhon`, `q`, `chua`).
        if let next = nextLettersByPrefix[letters], !next.isEmpty, next.count <= 10 {
            return Set(next.map { "qwerty.\($0)" })
        }

        // If the buffer has no delimiter (e.g. raw `nihaozh`), find the longest unfinished suffix
        // that is a strict prefix of a valid syllable (not already a complete syllable).
        let chars = Array(letters)
        let maxLen = min(5, chars.count - 1)
        if maxLen >= 1 {
            for len in stride(from: maxLen, through: 1, by: -1) {
                let suffix = String(chars[(chars.count - len)...])
                if syllableSet.contains(suffix) {
                    return []
                }
                if let next = nextLettersByPrefix[suffix], !next.isEmpty, next.count <= 10 {
                    return Set(next.map { "qwerty.\($0)" })
                }
            }
        }

        return []
    }

    private static func extractTrailingSegment(from text: String) -> String {
        let trimmed = text.lowercased()
        var reversed: [Character] = []
        for ch in trimmed.reversed() {
            if ch >= "a" && ch <= "z" {
                reversed.append(ch)
            } else if !reversed.isEmpty {
                break
            }
        }
        return String(reversed.reversed())
    }
}

/// Predicts high-probability next QWERTY letters for English typing based on
/// strong phonetic/orthographic clusters so `HitTestBiasEngine` can expand their hit targets.
public enum EnglishNextKeyPredictor {
    private static let clusterNext: [String: [Character]] = [
        "q": ["u"],
        "qu": ["a", "e", "i", "o"],
        "th": ["e", "a", "i", "o", "r", "u"],
        "sh": ["a", "e", "i", "o", "u"],
        "ch": ["a", "e", "i", "o", "u", "r"],
        "wh": ["a", "e", "i", "o", "y"],
        "ph": ["o", "a", "e", "i", "y"],
        "kn": ["o", "e", "i"],
        "wr": ["i", "o", "a"],
        "gh": ["t", "o"],
        "ck": ["e", "i", "s", "y"],
        "ng": ["s", "e", "i", "l"],
        "ti": ["o", "n", "m", "v", "c", "e"],
        "tio": ["n"],
        "sio": ["n"],
        "oug": ["h"],
        "igh": ["t"],
        "str": ["a", "e", "i", "o", "u"],
        "sch": ["o", "e", "a"],
    ]

    public static func preferredKeyIDs(for composingText: String) -> Set<String> {
        let trimmed = composingText.lowercased()
        var reversed: [Character] = []
        for ch in trimmed.reversed() {
            if ch >= "a" && ch <= "z" {
                reversed.append(ch)
                if reversed.count >= 3 { break }
            } else {
                break
            }
        }
        guard !reversed.isEmpty else { return [] }
        let tail = String(reversed.reversed())
        let chars = Array(tail)

        for len in stride(from: min(3, chars.count), through: 1, by: -1) {
            let suffix = String(chars[(chars.count - len)...])
            if let next = clusterNext[suffix] {
                return Set(next.map { "qwerty.\($0)" })
            }
        }
        return []
    }
}
