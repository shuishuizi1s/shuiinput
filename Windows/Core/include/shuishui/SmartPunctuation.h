#pragma once

#include <optional>
#include <string>

namespace shuishui {

enum class LastCharClass : uint8_t {
    None = 0,
    AsciiAlphaNum = 1,
    Other = 2,
};

class SmartPunctuation {
public:
    // 半角模式下：在英文字母或数字后输入 , . ? ! ; : 时返回英文标点；否则返回中文标点。
    static std::optional<std::string> MapPunctuation(
        char ascii_key,
        bool is_chinese_mode,
        bool full_width,
        bool smart_punctuation,
        bool after_ascii_alnum);

    // 全角转换（ASCII 0x21..0x7E -> FF01..FF5E，空格 0x20 -> U+3000）
    static std::string ToFullWidthAscii(char ascii_key);

    // 判断 UTF-8 字符串最后一个字符是否为 ASCII 字母或数字
    static LastCharClass ClassifyTrailingChar(const std::string& utf8_text);
};

}  // namespace shuishui
