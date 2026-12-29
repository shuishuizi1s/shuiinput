#pragma once

#include "shuishui/Preferences.h"
#include "shuishui/SmartPunctuation.h"
#include "shuishui/Types.h"

#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace shuishui {

// 抽象底层引擎接口（真实运行时由 RimeEngine 实现，单元测试可注入 MockEngine）
class IInputEngine {
public:
    virtual ~IInputEngine() = default;

    virtual bool SelectSchema(const std::string& schema_id) = 0;
    virtual bool ProcessKey(int32_t keycode, int32_t mask) = 0;
    virtual bool SelectCandidate(int32_t index) = 0;
    virtual void ClearComposition() = 0;
    virtual CompositionState QueryState() = 0;
};

// 单个上下文/客户端的桌面输入状态机
class InputSession {
public:
    InputSession(std::shared_ptr<IInputEngine> engine, WinPreferences prefs);

    void UpdatePreferences(const WinPreferences& prefs);
    const WinPreferences& Preferences() const { return prefs_; }

    InputMode Mode() const { return prefs_.mode; }
    void SetMode(InputMode mode);
    void ToggleChineseEnglish();

    void Reset();
    void RecordExternalCommit(const std::string& text);

    KeyAction HandleKey(const KeyEvent& ev);
    KeyAction SelectVisibleCandidate(int32_t index_in_page);
    KeyAction ChangePage(bool next_page);

private:
    KeyAction HandleShiftKey(const KeyEvent& ev);
    KeyAction HandleURLModeKey(const KeyEvent& ev);
    KeyAction HandleEnglishModeKey(const KeyEvent& ev);
    KeyAction HandleChineseModeKey(const KeyEvent& ev);

    KeyAction BuildStateAction(const CompositionState& raw_state, bool handled);
    void SyncSchemaToEngine();
    void ExitURLMode();

    std::shared_ptr<IInputEngine> engine_;
    WinPreferences prefs_;

    bool shift_pressed_alone_ = false;
    bool url_mode_ = false;
    std::string url_buffer_;
    bool wubi_reverse_lookup_ = false;

    int32_t page_start_ = 0;
    int32_t highlighted_in_page_ = 0;
    CompositionState last_state_;
    LastCharClass last_char_class_ = LastCharClass::None;
};

}  // namespace shuishui
