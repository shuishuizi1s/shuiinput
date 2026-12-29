#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace shuishui {

enum class InputMode : uint8_t {
    Pinyin26 = 0,
    DoubleFlypy = 1,
    DoubleZrm = 2,
    DoubleMspy = 3,
    DoubleSogou = 4,
    Wubi86 = 5,
    English = 6,
};

inline bool IsChineseMode(InputMode mode) {
    return mode != InputMode::English;
}

inline bool IsPinyinFamily(InputMode mode) {
    return mode == InputMode::Pinyin26 ||
           mode == InputMode::DoubleFlypy ||
           mode == InputMode::DoubleZrm ||
           mode == InputMode::DoubleMspy ||
           mode == InputMode::DoubleSogou;
}

inline const char* SchemaIdForMode(InputMode mode, bool localCorrection) {
    switch (mode) {
        case InputMode::Pinyin26:
            return localCorrection ? "shuishui_pinyin_smart" : "shuishui_pinyin";
        case InputMode::DoubleFlypy:
            return "shuishui_double_flypy";
        case InputMode::DoubleZrm:
            return "shuishui_double_zrm";
        case InputMode::DoubleMspy:
            return "shuishui_double_mspy";
        case InputMode::DoubleSogou:
            return "shuishui_double_sogou";
        case InputMode::Wubi86:
            return "wubi86";
        case InputMode::English:
            return "";
    }
    return "shuishui_pinyin";
}

inline const char* ModeShortBadge(InputMode mode) {
    switch (mode) {
        case InputMode::Pinyin26: return "拼";
        case InputMode::DoubleFlypy: return "鹤";
        case InputMode::DoubleZrm: return "自";
        case InputMode::DoubleMspy: return "微";
        case InputMode::DoubleSogou: return "搜";
        case InputMode::Wubi86: return "五";
        case InputMode::English: return "英";
    }
    return "拼";
}

enum class CandidateStyle : uint8_t {
    FloatingCapsule = 0,   // 悬浮胶囊（默认，跟随系统深浅色）
    FrostedSeamless = 1,   // 无界浮光
    SeamlessGrid = 2,      // 无界栅格
    VerticalSeamless = 3,  // 无界纵列
};

enum class CandidateSource : uint8_t {
    Local = 0,
    OnDevice = 1,  // Phase 2: ONNX Runtime
    Online = 2,    // 可选云拼音（需用户二次确认）
};

enum class PredictionMode : uint8_t {
    Off = 0,
    Local = 1,
    OnDevice = 2,
    Online = 3,
};

struct Candidate {
    int32_t index = 0;         // >= 0 为 Rime 索引；< 0 为扩展候选（-500..-509 中英混输，-600..-699 URL/邮箱）
    std::string text;          // UTF-8
    std::string comment;       // UTF-8（如五笔反查编码）

    bool IsMixedEnglish() const { return index <= -500 && index >= -509; }
    bool IsURLCandidate() const { return index <= -600 && index >= -699; }
};

struct CompositionState {
    bool is_composing = false;
    std::string preedit;       // UTF-8 编码显示串
    int32_t caret_pos = 0;
    int32_t highlighted_index = 0;
    int32_t page_start = 0;
    int32_t page_size = 5;
    bool has_more_pages = false;
    std::vector<Candidate> candidates;
    std::optional<std::string> committed_text;
    std::string mode_badge;
    bool show_wubi_codes = false;
};

struct KeyEvent {
    uint32_t vk_code = 0;      // Win32 Virtual-Key code
    uint32_t scan_code = 0;
    char32_t unicode_char = 0; // 翻译后的可见字符（0 表示功能键）
    bool key_up = false;
    bool shift_down = false;
    bool ctrl_down = false;
    bool alt_down = false;
    bool caps_lock = false;
    bool is_repeat = false;
};

struct CaretRect {
    int32_t left = 0;
    int32_t top = 0;
    int32_t right = 0;
    int32_t bottom = 0;
};

struct KeyAction {
    bool handled = false;
    bool update_composition = false;
    bool clear_composition = false;
    bool mode_changed = false;
    InputMode current_mode = InputMode::Pinyin26;
    std::optional<std::string> commit_text;
    std::string preedit_text;
    CompositionState ui_state;
};

// 平台无关虚拟键常量（与 Win32 VK_* 数值完全一致，方便跨平台单测）
namespace vk {
inline constexpr uint32_t kBackspace = 0x08;
inline constexpr uint32_t kTab       = 0x09;
inline constexpr uint32_t kReturn    = 0x0D;
inline constexpr uint32_t kShift     = 0x10;
inline constexpr uint32_t kControl   = 0x11;
inline constexpr uint32_t kAlt       = 0x12;
inline constexpr uint32_t kCapital   = 0x14;
inline constexpr uint32_t kEscape    = 0x1B;
inline constexpr uint32_t kSpace     = 0x20;
inline constexpr uint32_t kPageUp    = 0x21;
inline constexpr uint32_t kPageDown  = 0x22;
inline constexpr uint32_t kLeft      = 0x25;
inline constexpr uint32_t kUp        = 0x26;
inline constexpr uint32_t kRight     = 0x27;
inline constexpr uint32_t kDown      = 0x28;
inline constexpr uint32_t kLShift    = 0xA0;
inline constexpr uint32_t kRShift    = 0xA1;
inline constexpr uint32_t kOemMinus  = 0xBD;
inline constexpr uint32_t kOemPlus   = 0xBB;
}  // namespace vk

}  // namespace shuishui
