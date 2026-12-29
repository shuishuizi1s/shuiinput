#pragma once

#include "shuishui/Preferences.h"

#include <d2d1.h>
#include <dwrite.h>
#include <windows.h>
#include <functional>
#include <string>
#include <vector>

namespace shuishui::server {

class SettingsWindow {
public:
    using OnSaveCallback = std::function<void(const WinPreferences&)>;

    explicit SettingsWindow(OnSaveCallback on_save);
    ~SettingsWindow();

    void Show(HINSTANCE hinst, const WinPreferences& current);
    void SyncExternalPreferences(const WinPreferences& current);

private:
    enum class Tab : uint8_t {
        Input = 0,
        Appearance = 1,
    };

    enum class ControlKind : uint8_t {
        TabInput,
        TabAppearance,
        Scheme,
        SwitchShiftToggle,
        SwitchSmartPunct,
        SwitchMixedEn,
        SwitchWubiAuto,
        SwitchFullWidth,
        SwitchPerApp,
        PageSize,
        CandidateStyleCard,
        PreviewCandidate,
    };

    struct HitRegion {
        D2D1_RECT_F rect{};
        ControlKind kind = ControlKind::TabInput;
        int32_t value = 0;
    };

    static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM w_param, LPARAM l_param);
    LRESULT HandleMessage(UINT msg, WPARAM w_param, LPARAM l_param);

    void EnsureRenderResources();
    void DiscardRenderResources();
    void ApplyWindowChrome(bool is_dark);
    void Paint();
    void PaintInputTab(bool dark);
    void PaintAppearanceTab(bool dark);
    void DrawToggleRow(float y, const wchar_t* label, bool on, ControlKind kind, bool dark, bool draw_divider);
    void NotifyChanged();
    int32_t HitTest(float dip_x, float dip_y) const;
    static bool IsSystemDarkMode();

    HWND hwnd_ = nullptr;
    WinPreferences prefs_;
    OnSaveCallback on_save_;
    Tab active_tab_ = Tab::Input;
    int32_t hovered_region_ = -1;
    int32_t preview_selected_ = 0;
    float dpi_scale_ = 1.0f;

    ID2D1Factory* d2d_factory_ = nullptr;
    ID2D1HwndRenderTarget* render_target_ = nullptr;
    IDWriteFactory* dwrite_factory_ = nullptr;
    IDWriteTextFormat* title_format_ = nullptr;
    IDWriteTextFormat* body_format_ = nullptr;
    IDWriteTextFormat* small_format_ = nullptr;
    IDWriteTextFormat* center_format_ = nullptr;

    std::vector<HitRegion> hit_regions_;
};

}  // namespace shuishui::server
