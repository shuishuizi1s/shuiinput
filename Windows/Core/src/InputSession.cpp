#include "shuishui/InputSession.h"

#include "shuishui/MixedEnglishMatcher.h"
#include "shuishui/URLInputMatcher.h"

#include <algorithm>
#include <cctype>

namespace shuishui {

namespace {

bool IsShiftVk(uint32_t key) {
    return key == vk::kShift || key == vk::kLShift || key == vk::kRShift;
}

bool IsModifierVk(uint32_t key) {
    return IsShiftVk(key) || key == vk::kControl || key == vk::kAlt || key == vk::kCapital;
}

}  // namespace

InputSession::InputSession(std::shared_ptr<IInputEngine> engine, WinPreferences prefs)
    : engine_(std::move(engine)), prefs_(std::move(prefs)) {
    SyncSchemaToEngine();
}

void InputSession::UpdatePreferences(const WinPreferences& prefs) {
    bool schema_changed =
        prefs_.mode != prefs.mode ||
        prefs_.local_correction != prefs.local_correction;
    prefs_ = prefs;
    if (schema_changed) {
        Reset();
        SyncSchemaToEngine();
    }
}

void InputSession::SetMode(InputMode mode) {
    if (prefs_.mode == mode) return;
    prefs_.mode = mode;
    if (IsChineseMode(mode)) {
        prefs_.last_chinese_mode = mode;
    }
    Reset();
    SyncSchemaToEngine();
}

void InputSession::ToggleChineseEnglish() {
    if (prefs_.mode == InputMode::English) {
        SetMode(IsChineseMode(prefs_.last_chinese_mode) ? prefs_.last_chinese_mode : InputMode::Pinyin26);
    } else {
        prefs_.last_chinese_mode = prefs_.mode;
        SetMode(InputMode::English);
    }
}

void InputSession::SyncSchemaToEngine() {
    if (!engine_ || !IsChineseMode(prefs_.mode)) return;
    const char* schema = SchemaIdForMode(prefs_.mode, prefs_.local_correction);
    if (schema && schema[0] != '\0') {
        engine_->SelectSchema(schema);
    }
}

void InputSession::ExitURLMode() {
    url_mode_ = false;
    url_buffer_.clear();
}

void InputSession::Reset() {
    shift_pressed_alone_ = false;
    ExitURLMode();
    wubi_reverse_lookup_ = false;
    page_start_ = 0;
    highlighted_in_page_ = 0;
    last_state_ = {};
    if (engine_) {
        engine_->ClearComposition();
    }
}

void InputSession::RecordExternalCommit(const std::string& text) {
    last_char_class_ = SmartPunctuation::ClassifyTrailingChar(text);
}

KeyAction InputSession::HandleShiftKey(const KeyEvent& ev) {
    KeyAction action;
    action.current_mode = prefs_.mode;
    if (!prefs_.shift_toggle_english) return action;

    if (!ev.key_up) {
        if (!ev.is_repeat && !ev.ctrl_down && !ev.alt_down) {
            shift_pressed_alone_ = true;
        }
        return action;
    }

    if (shift_pressed_alone_) {
        shift_pressed_alone_ = false;
        // 若正在组词，先上屏当前编码再切英文（贴合 Windows 中文输入法习惯）
        if (url_mode_ && !url_buffer_.empty()) {
            action.commit_text = url_buffer_;
            action.clear_composition = true;
            ExitURLMode();
        } else if (last_state_.is_composing && !last_state_.preedit.empty()) {
            action.commit_text = last_state_.preedit;
            action.clear_composition = true;
            if (engine_) engine_->ClearComposition();
            last_state_ = {};
        }
        ToggleChineseEnglish();
        action.handled = true;
        action.mode_changed = true;
        action.current_mode = prefs_.mode;
    }
    return action;
}

KeyAction InputSession::HandleURLModeKey(const KeyEvent& ev) {
    KeyAction action;
    action.current_mode = prefs_.mode;

    auto rebuild_url_ui = [&]() {
        CompositionState st;
        st.is_composing = !url_buffer_.empty();
        st.preedit = url_buffer_;
        st.caret_pos = static_cast<int32_t>(url_buffer_.size());
        st.page_size = prefs_.page_size;
        st.candidates = URLInputMatcher::Match(url_buffer_, static_cast<size_t>(prefs_.page_size));
        st.highlighted_index = std::clamp(highlighted_in_page_, 0, std::max(0, static_cast<int32_t>(st.candidates.size()) - 1));
        st.mode_badge = "URL";
        last_state_ = st;
        action.handled = true;
        action.update_composition = st.is_composing;
        action.clear_composition = !st.is_composing;
        action.preedit_text = st.preedit;
        action.ui_state = st;
    };

    if (ev.vk_code == vk::kEscape) {
        ExitURLMode();
        last_state_ = {};
        action.handled = true;
        action.clear_composition = true;
        return action;
    }

    if (ev.vk_code == vk::kReturn) {
        action.commit_text = url_buffer_;
        RecordExternalCommit(url_buffer_);
        ExitURLMode();
        last_state_ = {};
        action.handled = true;
        action.clear_composition = true;
        return action;
    }

    if (ev.vk_code == vk::kSpace) {
        std::string chosen = url_buffer_;
        if (!last_state_.candidates.empty()) {
            size_t idx = static_cast<size_t>(std::clamp(highlighted_in_page_, 0, static_cast<int32_t>(last_state_.candidates.size()) - 1));
            chosen = last_state_.candidates[idx].text;
        }
        action.commit_text = chosen;
        RecordExternalCommit(chosen);
        ExitURLMode();
        last_state_ = {};
        action.handled = true;
        action.clear_composition = true;
        return action;
    }

    if (ev.vk_code == vk::kBackspace) {
        if (!url_buffer_.empty()) {
            url_buffer_.pop_back();
        }
        highlighted_in_page_ = 0;
        if (url_buffer_.empty()) {
            ExitURLMode();
            last_state_ = {};
            action.handled = true;
            action.clear_composition = true;
            return action;
        }
        // 退格至纯字母时自动回到拼音模式（与 Mac 版一致）
        if (!URLInputMatcher::IsURLBuffer(url_buffer_) && engine_) {
            std::string replay = url_buffer_;
            ExitURLMode();
            engine_->ClearComposition();
            for (char ch : replay) {
                engine_->ProcessKey(static_cast<int32_t>(ch), 0);
            }
            return BuildStateAction(engine_->QueryState(), true);
        }
        rebuild_url_ui();
        return action;
    }

    if (ev.vk_code == vk::kUp || ev.vk_code == vk::kLeft) {
        if (highlighted_in_page_ > 0) --highlighted_in_page_;
        rebuild_url_ui();
        return action;
    }

    if (ev.vk_code == vk::kDown || ev.vk_code == vk::kRight) {
        if (highlighted_in_page_ + 1 < static_cast<int32_t>(last_state_.candidates.size())) {
            ++highlighted_in_page_;
        }
        rebuild_url_ui();
        return action;
    }

    if (ev.unicode_char >= '1' && ev.unicode_char <= '5' && !ev.shift_down) {
        int32_t pick = static_cast<int32_t>(ev.unicode_char - '1');
        if (pick < static_cast<int32_t>(last_state_.candidates.size())) {
            std::string chosen = last_state_.candidates[static_cast<size_t>(pick)].text;
            action.commit_text = chosen;
            RecordExternalCommit(chosen);
            ExitURLMode();
            last_state_ = {};
            action.handled = true;
            action.clear_composition = true;
            return action;
        }
    }

    if (ev.unicode_char >= 0x21 && ev.unicode_char <= 0x7E) {
        url_buffer_.push_back(static_cast<char>(ev.unicode_char));
        highlighted_in_page_ = 0;
        rebuild_url_ui();
        return action;
    }

    return action;
}

KeyAction InputSession::HandleEnglishModeKey(const KeyEvent& ev) {
    KeyAction action;
    action.current_mode = prefs_.mode;
    if (ev.unicode_char >= 0x20 && ev.unicode_char <= 0x7E) {
        char ch = static_cast<char>(ev.unicode_char);
        if (prefs_.full_width) {
            action.handled = true;
            action.commit_text = SmartPunctuation::ToFullWidthAscii(ch);
            RecordExternalCommit(*action.commit_text);
            return action;
        }
        RecordExternalCommit(std::string(1, ch));
    }
    return action;
}

KeyAction InputSession::BuildStateAction(const CompositionState& raw_state, bool handled) {
    KeyAction action;
    action.handled = handled;
    action.current_mode = prefs_.mode;

    if (raw_state.committed_text.has_value()) {
        action.commit_text = raw_state.committed_text;
        RecordExternalCommit(*raw_state.committed_text);
        wubi_reverse_lookup_ = false;
        page_start_ = 0;
        highlighted_in_page_ = 0;
        last_state_ = {};
        action.clear_composition = true;
        return action;
    }

    CompositionState st = raw_state;
    if (IsPinyinFamily(prefs_.mode) && prefs_.mixed_english_input) {
        st = MixedEnglishMatcher::MergeIntoComposition(st, true);
    }

    // 五笔四码唯一自动上屏（反查模式除外）
    if (prefs_.mode == InputMode::Wubi86 &&
        !wubi_reverse_lookup_ &&
        prefs_.wubi_four_code_auto_commit &&
        st.is_composing &&
        st.preedit.size() == 4 &&
        st.candidates.size() == 1) {
        action.commit_text = st.candidates[0].text;
        RecordExternalCommit(*action.commit_text);
        if (engine_) engine_->ClearComposition();
        page_start_ = 0;
        highlighted_in_page_ = 0;
        last_state_ = {};
        action.clear_composition = true;
        return action;
    }

    st.page_size = prefs_.page_size;
    if (page_start_ >= static_cast<int32_t>(st.candidates.size())) {
        page_start_ = 0;
    }
    st.page_start = page_start_;
    int32_t visible_count = std::min(prefs_.page_size, static_cast<int32_t>(st.candidates.size()) - page_start_);
    if (visible_count <= 0) {
        highlighted_in_page_ = 0;
    } else {
        highlighted_in_page_ = std::clamp(highlighted_in_page_, 0, visible_count - 1);
    }
    st.highlighted_index = page_start_ + highlighted_in_page_;
    st.has_more_pages = (page_start_ + prefs_.page_size) < static_cast<int32_t>(st.candidates.size());
    st.mode_badge = wubi_reverse_lookup_ ? "反查" : ModeShortBadge(prefs_.mode);
    st.show_wubi_codes = wubi_reverse_lookup_;

    last_state_ = st;
    if (st.is_composing) {
        action.update_composition = true;
        action.preedit_text = st.preedit;
        action.ui_state = st;
    } else {
        wubi_reverse_lookup_ = false;
        page_start_ = 0;
        highlighted_in_page_ = 0;
        action.clear_composition = true;
    }
    return action;
}

KeyAction InputSession::SelectVisibleCandidate(int32_t index_in_page) {
    KeyAction action;
    action.current_mode = prefs_.mode;
    if (url_mode_) {
        if (index_in_page >= 0 && index_in_page < static_cast<int32_t>(last_state_.candidates.size())) {
            action.commit_text = last_state_.candidates[static_cast<size_t>(index_in_page)].text;
            RecordExternalCommit(*action.commit_text);
            ExitURLMode();
            last_state_ = {};
            action.handled = true;
            action.clear_composition = true;
        }
        return action;
    }

    int32_t abs_index = page_start_ + index_in_page;
    if (abs_index < 0 || abs_index >= static_cast<int32_t>(last_state_.candidates.size())) {
        return action;
    }

    const Candidate& chosen = last_state_.candidates[static_cast<size_t>(abs_index)];
    if (chosen.IsMixedEnglish() || chosen.IsURLCandidate()) {
        action.handled = true;
        action.commit_text = chosen.text;
        RecordExternalCommit(chosen.text);
        if (engine_) engine_->ClearComposition();
        page_start_ = 0;
        highlighted_in_page_ = 0;
        last_state_ = {};
        action.clear_composition = true;
        return action;
    }

    if (engine_ && engine_->SelectCandidate(chosen.index)) {
        page_start_ = 0;
        highlighted_in_page_ = 0;
        return BuildStateAction(engine_->QueryState(), true);
    }
    return action;
}

KeyAction InputSession::ChangePage(bool next_page) {
    KeyAction action;
    action.current_mode = prefs_.mode;
    if (!last_state_.is_composing || last_state_.candidates.empty()) return action;

    if (next_page) {
        if (page_start_ + prefs_.page_size < static_cast<int32_t>(last_state_.candidates.size())) {
            page_start_ += prefs_.page_size;
            highlighted_in_page_ = 0;
        }
    } else {
        if (page_start_ >= prefs_.page_size) {
            page_start_ -= prefs_.page_size;
            highlighted_in_page_ = 0;
        }
    }
    return BuildStateAction(last_state_, true);
}

KeyAction InputSession::HandleChineseModeKey(const KeyEvent& ev) {
    KeyAction action;
    action.current_mode = prefs_.mode;
    if (!engine_) return action;

    // 1. 组合态内的导航、选词、翻页、回车、Esc
    if (last_state_.is_composing) {
        if (ev.vk_code == vk::kEscape) {
            Reset();
            action.handled = true;
            action.clear_composition = true;
            return action;
        }
        if (ev.vk_code == vk::kReturn) {
            action.commit_text = last_state_.preedit;
            RecordExternalCommit(last_state_.preedit);
            Reset();
            action.handled = true;
            action.clear_composition = true;
            return action;
        }
        if (ev.vk_code == vk::kSpace) {
            return SelectVisibleCandidate(highlighted_in_page_);
        }
        if (ev.vk_code == vk::kPageDown || ev.vk_code == vk::kOemPlus) {
            return ChangePage(true);
        }
        if (ev.vk_code == vk::kPageUp || ev.vk_code == vk::kOemMinus) {
            return ChangePage(false);
        }
        if (ev.vk_code == vk::kLeft || ev.vk_code == vk::kUp) {
            if (highlighted_in_page_ > 0) {
                --highlighted_in_page_;
                return BuildStateAction(last_state_, true);
            }
            if (page_start_ >= prefs_.page_size) {
                page_start_ -= prefs_.page_size;
                highlighted_in_page_ = prefs_.page_size - 1;
                return BuildStateAction(last_state_, true);
            }
            action.handled = true;
            return action;
        }
        if (ev.vk_code == vk::kRight || ev.vk_code == vk::kDown) {
            int32_t visible = std::min(prefs_.page_size, static_cast<int32_t>(last_state_.candidates.size()) - page_start_);
            if (highlighted_in_page_ + 1 < visible) {
                ++highlighted_in_page_;
                return BuildStateAction(last_state_, true);
            }
            if (page_start_ + prefs_.page_size < static_cast<int32_t>(last_state_.candidates.size())) {
                page_start_ += prefs_.page_size;
                highlighted_in_page_ = 0;
                return BuildStateAction(last_state_, true);
            }
            action.handled = true;
            return action;
        }
        if (ev.unicode_char >= '1' && ev.unicode_char <= '9' && !ev.shift_down) {
            int32_t idx = static_cast<int32_t>(ev.unicode_char - '1');
            if (idx < prefs_.page_size) {
                return SelectVisibleCandidate(idx);
            }
        }
        // 全拼编码中间输入 . @ : / 自动切入 URL/邮箱模式（不上屏）
        if (prefs_.mode == InputMode::Pinyin26 &&
            ev.unicode_char >= 0x20 && ev.unicode_char <= 0x7E &&
            URLInputMatcher::ShouldEnterURLMode(last_state_.preedit, static_cast<char>(ev.unicode_char))) {
            std::string raw;
            for (char c : last_state_.preedit) {
                if (c != ' ' && c != '\'') raw.push_back(c);
            }
            url_mode_ = true;
            url_buffer_ = raw + static_cast<char>(ev.unicode_char);
            highlighted_in_page_ = 0;
            engine_->ClearComposition();
            CompositionState st;
            st.is_composing = true;
            st.preedit = url_buffer_;
            st.caret_pos = static_cast<int32_t>(url_buffer_.size());
            st.page_size = prefs_.page_size;
            st.candidates = URLInputMatcher::Match(url_buffer_, static_cast<size_t>(prefs_.page_size));
            st.mode_badge = "URL";
            last_state_ = st;
            action.handled = true;
            action.update_composition = true;
            action.preedit_text = st.preedit;
            action.ui_state = st;
            return action;
        }
    }

    // 2. 非组合态：智能标点与全角符号
    if (!last_state_.is_composing && ev.unicode_char >= 0x20 && ev.unicode_char <= 0x7E) {
        char ch = static_cast<char>(ev.unicode_char);
        bool is_lower_letter = (ch >= 'a' && ch <= 'z');
        if (!is_lower_letter) {
            if (auto mapped = SmartPunctuation::MapPunctuation(
                    ch,
                    true,
                    prefs_.full_width,
                    prefs_.smart_punctuation,
                    last_char_class_ == LastCharClass::AsciiAlphaNum)) {
                action.handled = true;
                action.commit_text = *mapped;
                RecordExternalCommit(*mapped);
                return action;
            }
            RecordExternalCommit(std::string(1, ch));
            return action;
        }

        // 五笔 86 下首码按 z 进入拼音反查
        if (prefs_.mode == InputMode::Wubi86 && ch == 'z') {
            wubi_reverse_lookup_ = true;
        }
    }

    // 3. 转发给底层 Rime 引擎
    int32_t rime_key = 0;
    if (ev.vk_code == vk::kBackspace) {
        rime_key = 0xFF08;  // XK_BackSpace
    } else if (ev.unicode_char >= 0x20 && ev.unicode_char <= 0x7E) {
        rime_key = static_cast<int32_t>(ev.unicode_char);
    } else {
        return action;
    }

    page_start_ = 0;
    highlighted_in_page_ = 0;
    bool handled = engine_->ProcessKey(rime_key, 0);
    if (!handled && !last_state_.is_composing) {
        return action;
    }
    return BuildStateAction(engine_->QueryState(), handled || last_state_.is_composing);
}

KeyAction InputSession::HandleKey(const KeyEvent& ev) {
    KeyAction action;
    action.current_mode = prefs_.mode;

    // 1. Shift 单独按下抬起切中英
    if (IsShiftVk(ev.vk_code)) {
        return HandleShiftKey(ev);
    }

    // 任何其他按键都会取消“单按 Shift”判定
    if (!ev.key_up) {
        shift_pressed_alone_ = false;
    }

    // 除 Shift 外的 KeyUp 一律放行
    if (ev.key_up) {
        return action;
    }

    // Ctrl / Alt 快捷键直接放行给宿主应用（不吞快捷键）
    if (ev.ctrl_down || ev.alt_down) {
        return action;
    }

    if (IsModifierVk(ev.vk_code)) {
        return action;
    }

    // Caps Lock 开启时自动临时英文（与 Mac 版一致）
    if (ev.caps_lock && !last_state_.is_composing && !url_mode_) {
        return HandleEnglishModeKey(ev);
    }

    if (url_mode_) {
        return HandleURLModeKey(ev);
    }

    if (!IsChineseMode(prefs_.mode)) {
        return HandleEnglishModeKey(ev);
    }

    return HandleChineseModeKey(ev);
}

}  // namespace shuishui
