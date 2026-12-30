import Foundation

public struct SMSVerificationCode: Equatable, Sendable {
    public let code: String
    public let source: String?

    public init(code: String, source: String? = nil) {
        self.code = code
        self.source = source
    }
}

public enum SMSCodeExtractor {
    private static let maxTextLength = 600

    private static let pureDigitsRegex = try! NSRegularExpression(
        pattern: #"^(?:(\d{4,8})|(\d{3})[-\s](\d{3}))$"#
    )

    private static let keywordRegex = try! NSRegularExpression(
        pattern: #"(?:验证码|校验码|动态码|动态密码|确认码|安全码|激活码|随机码|登录码|短信码|认证码|一次性密码|一次性代码|\b(?:verification\s+code|security\s+code|login\s+code|auth\s+code|one-time\s+(?:code|password)|passcode|otp|code|pin)\b)"#,
        options: [.caseInsensitive]
    )

    // Match 4-8 standalone digits or 3-3 grouped digits (e.g. 519-832 / 519 832).
    private static let candidateRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])(?:(\d{3})[-\s](\d{3})|(\d{4,8}))(?![A-Za-z0-9])"#
    )

    private static let badPrefixRegex = try! NSRegularExpression(
        pattern: #"(?:尾号|卡号|账号|订单号|单号|编号|热线|客服|电话|致电|拨打|满|减|金额|¥|￥|\$|RMB|USD)\s*[:：]?\s*$"#,
        options: [.caseInsensitive]
    )

    private static let badSuffixRegex = try! NSRegularExpression(
        pattern: #"^\s*(?:元|块|折|分钟|分|小时|天|年|月|日|秒|%|万|千|角)"#
    )

    private static let bracketSourceRegex = try! NSRegularExpression(
        pattern: #"(?:【([^【】\n]{2,14})】|\[([^\[\]\n]{2,14})\])"#
    )

    /// Extracts a pure numeric verification code (4-8 digits) from either a standalone numeric
    /// string or a full SMS message.
    public static func extract(from rawText: String) -> SMSVerificationCode? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxTextLength else { return nil }

        let nsText = trimmed as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)

        // 1. Standalone pure numeric code (e.g. user tapped "Copy 482910" on iOS banner).
        if let pureMatch = pureDigitsRegex.firstMatch(in: trimmed, range: fullRange) {
            if let digits = normalizedDigits(from: pureMatch, in: nsText) {
                return SMSVerificationCode(code: digits, source: nil)
            }
        }

        // 2. Full SMS message: must contain a verification code keyword.
        let keywordMatches = keywordRegex.matches(in: trimmed, range: fullRange)
        guard !keywordMatches.isEmpty else { return nil }

        let rawCandidates = candidateRegex.matches(in: trimmed, range: fullRange)
        guard !rawCandidates.isEmpty else { return nil }

        struct ScoredCandidate {
            let digits: String
            let range: NSRange
            let tier: Int      // 0: right after keyword, 1: right before keyword, 2: elsewhere
            let distance: Int
            let lengthRank: Int // 0: 6-digit, 1: 4-digit, 2: others
        }

        var scored: [ScoredCandidate] = []
        scored.reserveCapacity(rawCandidates.count)

        for match in rawCandidates {
            guard let digits = normalizedDigits(from: match, in: nsText) else { continue }
            guard isValidCandidate(match.range, in: nsText) else { continue }

            var bestTier = 2
            var bestDistance = Int.max

            for kw in keywordMatches {
                let kwEnd = kw.range.location + kw.range.length
                let candStart = match.range.location
                let candEnd = match.range.location + match.range.length

                if candStart >= kwEnd {
                    let dist = candStart - kwEnd
                    let tier = dist <= 24 ? 0 : 2
                    if tier < bestTier || (tier == bestTier && dist < bestDistance) {
                        bestTier = tier
                        bestDistance = dist
                    }
                } else if kw.range.location >= candEnd {
                    let dist = kw.range.location - candEnd
                    let tier = dist <= 16 ? 1 : 2
                    if tier < bestTier || (tier == bestTier && dist < bestDistance) {
                        bestTier = tier
                        bestDistance = dist
                    }
                }
            }

            let lengthRank: Int = switch digits.count {
            case 6: 0
            case 4: 1
            default: 2
            }

            scored.append(ScoredCandidate(
                digits: digits,
                range: match.range,
                tier: bestTier,
                distance: bestDistance,
                lengthRank: lengthRank
            ))
        }

        guard let winner = scored.min(by: { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            return lhs.lengthRank < rhs.lengthRank
        }) else {
            return nil
        }

        let source = extractSource(from: trimmed, nsText: nsText, code: winner.digits)
        return SMSVerificationCode(code: winner.digits, source: source)
    }

    private static func normalizedDigits(from match: NSTextCheckingResult, in nsText: NSString) -> String? {
        // Grouped 3-3 digits (capture groups 1 & 2 in candidateRegex, or 2 & 3 in pureDigitsRegex)
        if match.numberOfRanges >= 4 {
            let r1 = match.range(at: 1)
            let r2 = match.range(at: 2)
            let r3 = match.range(at: 3)
            if r1.location != NSNotFound, r2.location != NSNotFound {
                return nsText.substring(with: r1) + nsText.substring(with: r2)
            }
            if r2.location != NSNotFound, r3.location != NSNotFound {
                return nsText.substring(with: r2) + nsText.substring(with: r3)
            }
            if r1.location != NSNotFound {
                return nsText.substring(with: r1)
            }
            if r3.location != NSNotFound {
                return nsText.substring(with: r3)
            }
        }
        let raw = nsText.substring(with: match.range)
        let digits = raw.filter(\.isASCII).filter(\.isNumber)
        return (4...8).contains(digits.count) ? digits : nil
    }

    private static func isValidCandidate(_ range: NSRange, in nsText: NSString) -> Bool {
        let start = range.location
        let end = range.location + range.length

        // Reject decimal numbers (e.g. 12.3456 or 1234.56)
        if start >= 2 {
            let prev = nsText.substring(with: NSRange(location: start - 2, length: 2))
            if prev.last == ".", let first = prev.first, first.isNumber {
                return false
            }
        }
        if end + 2 <= nsText.length {
            let next = nsText.substring(with: NSRange(location: end, length: 2))
            if next.first == ".", let second = next.last, second.isNumber {
                return false
            }
        }

        // Check prefix context (up to 10 UTF-16 units before candidate)
        let prefixStart = max(0, start - 10)
        let prefix = nsText.substring(with: NSRange(location: prefixStart, length: start - prefixStart))
        if badPrefixRegex.firstMatch(in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)) != nil {
            return false
        }

        // Check suffix context (up to 6 UTF-16 units after candidate)
        let suffixLen = min(6, nsText.length - end)
        if suffixLen > 0 {
            let suffix = nsText.substring(with: NSRange(location: end, length: suffixLen))
            if badSuffixRegex.firstMatch(in: suffix, range: NSRange(location: 0, length: (suffix as NSString).length)) != nil {
                return false
            }
        }

        return true
    }

    private static func extractSource(from text: String, nsText: NSString, code: String) -> String? {
        let fullRange = NSRange(location: 0, length: nsText.length)
        let matches = bracketSourceRegex.matches(in: text, range: fullRange)
        for match in matches {
            let r1 = match.range(at: 1)
            let r2 = match.range(at: 2)
            let target = r1.location != NSNotFound ? r1 : r2
            guard target.location != NSNotFound else { continue }
            let candidate = nsText.substring(with: target).trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.isEmpty || candidate.contains(code) || candidate == "验证码" {
                continue
            }
            return candidate
        }
        return nil
    }
}
