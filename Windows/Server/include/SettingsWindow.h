#pragma once

#include "shuishui/Preferences.h"

#include <windows.h>
#include <functional>

namespace shuishui::server {

class SettingsWindow {
public:
    using OnSaveCallback = std::function<void(const WinPreferences&)>;

    explicit SettingsWindow(OnSaveCallback on_save);
    ~SettingsWindow();

    void Show(HINSTANCE hinst, const WinPreferences& current);

private:
    static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM w_param, LPARAM l_param);
    LRESULT HandleMessage(UINT msg, WPARAM w_param, LPARAM l_param);
    void CreateControls();
    void SyncFromPreferences();
    void ApplyAndSave();

    HWND hwnd_ = nullptr;
    WinPreferences prefs_;
    OnSaveCallback on_save_;

    HWND combo_mode_ = nullptr;
    HWND combo_style_ = nullptr;
    HWND chk_smart_punct_ = nullptr;
    HWND chk_wubi_auto_ = nullptr;
    HWND chk_mixed_en_ = nullptr;
    HWND chk_full_width_ = nullptr;
    HWND chk_shift_toggle_ = nullptr;
    HWND chk_per_app_ = nullptr;
};

}  // namespace shuishui::server
