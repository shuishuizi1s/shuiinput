#pragma once

#include "shuishui/Types.h"

#include <string>
#include <vector>

namespace shuishui {

// 离线中英混输匹配器（与 Mac/iOS MixedEnglishMatcher 行为对齐）
class MixedEnglishMatcher {
public:
    struct MatchItem {
        std::string text;
        bool is_exact = false;
    };

    static std::vector<MatchItem> MatchPinyin(const std::string& raw_ascii, size_t limit = 3);
    static CompositionState MergeIntoComposition(const CompositionState& base, bool enabled);
};

}  // namespace shuishui
