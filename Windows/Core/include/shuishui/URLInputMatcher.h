#pragma once

#include "shuishui/Types.h"

#include <string>
#include <vector>

namespace shuishui {

// 离线全拼网址 / 邮箱补全引擎（与 Mac/iOS URLInputMatcher 行为对齐）
class URLInputMatcher {
public:
    static bool IsTriggerPunctuation(char c);
    static bool ShouldEnterURLMode(const std::string& current_raw, char next_char);
    static bool IsURLBuffer(const std::string& raw);
    static std::vector<Candidate> Match(const std::string& raw, size_t limit = 5);
};

}  // namespace shuishui
