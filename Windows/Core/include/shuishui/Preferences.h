#pragma once

#include "shuishui/Types.h"

#include <string>

namespace shuishui {

struct WinPreferences {
    InputMode mode = InputMode::Pinyin26;
    InputMode last_chinese_mode = InputMode::Pinyin26;
    CandidateStyle candidate_style = CandidateStyle::FloatingCapsule;
    CandidateSource candidate_source = CandidateSource::Local;
    PredictionMode prediction_mode = PredictionMode::Off;

    bool full_width = false;
    bool smart_punctuation = true;
    bool wubi_four_code_auto_commit = true;
    bool mixed_english_input = true;
    bool local_correction = false;
    bool shift_toggle_english = true;
    bool per_app_mode_memory = true;
    int32_t page_size = 5;

    std::string SerializeJson() const;
    static WinPreferences DeserializeJson(const std::string& json);
};

}  // namespace shuishui
