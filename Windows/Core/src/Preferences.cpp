#include "shuishui/Preferences.h"

#include <charconv>
#include <sstream>
#include <string_view>

namespace shuishui {

namespace {

std::string ModeToString(InputMode mode) {
    switch (mode) {
        case InputMode::Pinyin26: return "pinyin26";
        case InputMode::DoubleFlypy: return "double_flypy";
        case InputMode::DoubleZrm: return "double_zrm";
        case InputMode::DoubleMspy: return "double_mspy";
        case InputMode::DoubleSogou: return "double_sogou";
        case InputMode::Wubi86: return "wubi86";
        case InputMode::English: return "english";
    }
    return "pinyin26";
}

InputMode StringToMode(std::string_view s, InputMode fallback) {
    if (s == "pinyin26") return InputMode::Pinyin26;
    if (s == "double_flypy") return InputMode::DoubleFlypy;
    if (s == "double_zrm") return InputMode::DoubleZrm;
    if (s == "double_mspy") return InputMode::DoubleMspy;
    if (s == "double_sogou") return InputMode::DoubleSogou;
    if (s == "wubi86") return InputMode::Wubi86;
    if (s == "english") return InputMode::English;
    return fallback;
}

std::string StyleToString(CandidateStyle style) {
    switch (style) {
        case CandidateStyle::FloatingCapsule: return "floatingCapsule";
        case CandidateStyle::FrostedSeamless: return "frostedSeamless";
        case CandidateStyle::SeamlessGrid: return "seamlessGrid";
        case CandidateStyle::VerticalSeamless: return "verticalSeamless";
    }
    return "floatingCapsule";
}

CandidateStyle StringToStyle(std::string_view s) {
    if (s == "frostedSeamless") return CandidateStyle::FrostedSeamless;
    if (s == "seamlessGrid") return CandidateStyle::SeamlessGrid;
    if (s == "verticalSeamless") return CandidateStyle::VerticalSeamless;
    return CandidateStyle::FloatingCapsule;
}

std::optional<std::string> ExtractJsonString(const std::string& json, std::string_view key) {
    std::string needle = "\"" + std::string(key) + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return std::nullopt;
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return std::nullopt;
    auto q1 = json.find('"', pos + 1);
    if (q1 == std::string::npos) return std::nullopt;
    auto q2 = json.find('"', q1 + 1);
    if (q2 == std::string::npos) return std::nullopt;
    return json.substr(q1 + 1, q2 - q1 - 1);
}

std::optional<bool> ExtractJsonBool(const std::string& json, std::string_view key) {
    std::string needle = "\"" + std::string(key) + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return std::nullopt;
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return std::nullopt;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) ++pos;
    if (json.compare(pos, 4, "true") == 0) return true;
    if (json.compare(pos, 5, "false") == 0) return false;
    return std::nullopt;
}

std::optional<int32_t> ExtractJsonInt(const std::string& json, std::string_view key) {
    std::string needle = "\"" + std::string(key) + "\"";
    auto pos = json.find(needle);
    if (pos == std::string::npos) return std::nullopt;
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return std::nullopt;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t')) ++pos;
    int32_t value = 0;
    auto [ptr, ec] = std::from_chars(json.data() + pos, json.data() + json.size(), value);
    if (ec != std::errc()) return std::nullopt;
    return value;
}

}  // namespace

std::string WinPreferences::SerializeJson() const {
    std::ostringstream oss;
    oss << "{\n"
        << "  \"mode\": \"" << ModeToString(mode) << "\",\n"
        << "  \"lastChineseMode\": \"" << ModeToString(last_chinese_mode) << "\",\n"
        << "  \"candidateStyle\": \"" << StyleToString(candidate_style) << "\",\n"
        << "  \"fullWidth\": " << (full_width ? "true" : "false") << ",\n"
        << "  \"smartPunctuation\": " << (smart_punctuation ? "true" : "false") << ",\n"
        << "  \"wubiFourCodeAutoCommit\": " << (wubi_four_code_auto_commit ? "true" : "false") << ",\n"
        << "  \"mixedEnglishInput\": " << (mixed_english_input ? "true" : "false") << ",\n"
        << "  \"localCorrection\": " << (local_correction ? "true" : "false") << ",\n"
        << "  \"shiftToggleEnglish\": " << (shift_toggle_english ? "true" : "false") << ",\n"
        << "  \"perAppModeMemory\": " << (per_app_mode_memory ? "true" : "false") << ",\n"
        << "  \"pageSize\": " << page_size << "\n"
        << "}\n";
    return oss.str();
}

WinPreferences WinPreferences::DeserializeJson(const std::string& json) {
    WinPreferences p;
    if (auto v = ExtractJsonString(json, "mode")) p.mode = StringToMode(*v, p.mode);
    if (auto v = ExtractJsonString(json, "lastChineseMode")) {
        auto parsed = StringToMode(*v, InputMode::Pinyin26);
        if (IsChineseMode(parsed)) p.last_chinese_mode = parsed;
    }
    if (auto v = ExtractJsonString(json, "candidateStyle")) p.candidate_style = StringToStyle(*v);
    if (auto v = ExtractJsonBool(json, "fullWidth")) p.full_width = *v;
    if (auto v = ExtractJsonBool(json, "smartPunctuation")) p.smart_punctuation = *v;
    if (auto v = ExtractJsonBool(json, "wubiFourCodeAutoCommit")) p.wubi_four_code_auto_commit = *v;
    if (auto v = ExtractJsonBool(json, "mixedEnglishInput")) p.mixed_english_input = *v;
    if (auto v = ExtractJsonBool(json, "localCorrection")) p.local_correction = *v;
    if (auto v = ExtractJsonBool(json, "shiftToggleEnglish")) p.shift_toggle_english = *v;
    if (auto v = ExtractJsonBool(json, "perAppModeMemory")) p.per_app_mode_memory = *v;
    if (auto v = ExtractJsonInt(json, "pageSize")) {
        if (*v >= 3 && *v <= 9) p.page_size = *v;
    }
    return p;
}

}  // namespace shuishui
