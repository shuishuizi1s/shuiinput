#include "shuishui/SmartPunctuation.h"

namespace shuishui {

namespace {

bool IsSmartAsciiPunct(char c) {
    return c == ',' || c == '.' || c == '?' || c == '!' || c == ';' || c == ':';
}

std::string EncodeUtf8CodePoint(char32_t cp) {
    std::string out;
    if (cp <= 0x7F) {
        out.push_back(static_cast<char>(cp));
    } else if (cp <= 0x7FF) {
        out.push_back(static_cast<char>(0xC0 | ((cp >> 6) & 0x1F)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp <= 0xFFFF) {
        out.push_back(static_cast<char>(0xE0 | ((cp >> 12) & 0x0F)));
        out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else {
        out.push_back(static_cast<char>(0xF0 | ((cp >> 18) & 0x07)));
        out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
        out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
    return out;
}

std::optional<std::string> ChinesePunctuationFor(char c) {
    switch (c) {
        case ',': return "\xEF\xBC\x8C";  // ，
        case '.': return "\xE3\x80\x82";  // 。
        case '?': return "\xEF\xBC\x9F";  // ？
        case '!': return "\xEF\xBC\x81";  // ！
        case ';': return "\xEF\xBC\x9B";  // ；
        case ':': return "\xEF\xBC\x9A";  // ：
        case '(': return "\xEF\xBC\x88";  // （
        case ')': return "\xEF\xBC\x89";  // ）
        case '[': return "\xE3\x80\x90";  // 【
        case ']': return "\xE3\x80\x91";  // 】
        case '<': return "\xE3\x80\x8A";  // 《
        case '>': return "\xE3\x80\x8B";  // 》
        case '\\': return "\xE3\x80\x81"; // 、
        case '^': return "\xE2\x80\xA6\xE2\x80\xA6"; // ……
        case '_': return "\xE2\x80\x94\xE2\x80\x94"; // ——
        default: return std::nullopt;
    }
}

}  // namespace

std::string SmartPunctuation::ToFullWidthAscii(char ascii_key) {
    if (ascii_key == ' ') {
        return EncodeUtf8CodePoint(0x3000);  // 全角空格
    }
    if (ascii_key >= 0x21 && ascii_key <= 0x7E) {
        return EncodeUtf8CodePoint(static_cast<char32_t>(ascii_key) + 0xFEE0);
    }
    return std::string(1, ascii_key);
}

std::optional<std::string> SmartPunctuation::MapPunctuation(
    char ascii_key,
    bool is_chinese_mode,
    bool full_width,
    bool smart_punctuation,
    bool after_ascii_alnum) {
    // 手动全角优先于智能标点；中文模式保留句号“。”等中文标点。
    if (full_width) {
        if (is_chinese_mode) {
            if (auto cn = ChinesePunctuationFor(ascii_key)) {
                return cn;
            }
        }
        if (ascii_key >= 0x20 && ascii_key <= 0x7E) {
            return ToFullWidthAscii(ascii_key);
        }
        return std::nullopt;
    }

    if (!is_chinese_mode) {
        return std::nullopt;
    }

    if (smart_punctuation && after_ascii_alnum && IsSmartAsciiPunct(ascii_key)) {
        return std::string(1, ascii_key);
    }

    return ChinesePunctuationFor(ascii_key);
}

LastCharClass SmartPunctuation::ClassifyTrailingChar(const std::string& utf8_text) {
    if (utf8_text.empty()) return LastCharClass::None;
    unsigned char last = static_cast<unsigned char>(utf8_text.back());
    if ((last >= 'a' && last <= 'z') ||
        (last >= 'A' && last <= 'Z') ||
        (last >= '0' && last <= '9')) {
        return LastCharClass::AsciiAlphaNum;
    }
    return LastCharClass::Other;
}

}  // namespace shuishui
