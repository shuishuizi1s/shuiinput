#include "SettingsWindow.h"

#include <dwmapi.h>
#include <windowsx.h>
#include <algorithm>
#include <cmath>

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif
#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif
#ifndef DWMWA_SYSTEMBACKDROP_TYPE
#define DWMWA_SYSTEMBACKDROP_TYPE 38
#endif

namespace shuishui::server {

namespace {

constexpr wchar_t kSettingsClass[] = L"ShuiShuiSettingsWindowV2";
constexpr float kWindowWidthDip = 480.0f;
constexpr float kWindowHeightDip = 456.0f;

template <typename T>
void SafeRelease(T*& p) {
    if (p) {
        p->Release();
        p = nullptr;
    }
}

struct SchemeItem {
    InputMode mode;
    const wchar_t* label;
};

constexpr SchemeItem kSchemes[] = {
    {InputMode::Pinyin26, L"\u5168\u62FC"},           // 全拼
    {InputMode::DoubleFlypy, L"\u5C0F\u9E64\u53CC\u62FC"}, // 小鹤双拼
    {InputMode::DoubleZrm, L"\u81EA\u7136\u7801"},     // 自然码
    {InputMode::DoubleMspy, L"\u5FAE\u8F6F\u53CC\u62FC"}, // 微软双拼
    {InputMode::DoubleSogou, L"\u641C\u72D7\u53CC\u62FC"}, // 搜狗双拼
    {InputMode::Wubi86, L"\u4E94\u7B14 86"},           // 五笔 86
    {InputMode::English, L"\u82F1\u6587"},             // 英文
};

struct StyleItem {
    CandidateStyle style;
    const wchar_t* label;
};

constexpr StyleItem kStyles[] = {
    {CandidateStyle::FloatingCapsule, L"\u60AC\u6D6E\u80F6\u56CA"},   // 悬浮胶囊
    {CandidateStyle::FrostedSeamless, L"\u65E0\u754C\u6D6E\u5149"},   // 无界浮光
    {CandidateStyle::SeamlessGrid, L"\u65E0\u754C\u6805\u683C"},      // 无界栅格
    {CandidateStyle::VerticalSeamless, L"\u65E0\u754C\u7EB5\u5217"},  // 无界纵列
};

const wchar_t* ModeDisplayLabel(InputMode mode) {
    for (const auto& s : kSchemes) {
        if (s.mode == mode) return s.label;
    }
    return L"\u5168\u62FC";
}

}  // namespace

SettingsWindow::SettingsWindow(OnSaveCallback on_save)
    : on_save_(std::move(on_save)) {}

SettingsWindow::~SettingsWindow() {
    DiscardRenderResources();
    if (hwnd_) {
        DestroyWindow(hwnd_);
        hwnd_ = nullptr;
    }
    SafeRelease(center_format_);
    SafeRelease(small_format_);
    SafeRelease(body_format_);
    SafeRelease(title_format_);
    SafeRelease(dwrite_factory_);
    SafeRelease(d2d_factory_);
}

bool SettingsWindow::IsSystemDarkMode() {
    DWORD value = 1;
    DWORD size = sizeof(value);
    if (RegGetValueW(HKEY_CURRENT_USER,
                     L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                     L"AppsUseLightTheme",
                     RRF_RT_REG_DWORD,
                     nullptr,
                     &value,
                     &size) == ERROR_SUCCESS) {
        return value == 0;
    }
    return false;
}

void SettingsWindow::Show(HINSTANCE hinst, const WinPreferences& current) {
    prefs_ = current;
    if (hwnd_ && IsWindow(hwnd_)) {
        ShowWindow(hwnd_, SW_RESTORE);
        SetForegroundWindow(hwnd_);
        InvalidateRect(hwnd_, nullptr, FALSE);
        return;
    }

    if (!d2d_factory_) {
        D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, &d2d_factory_);
    }
    if (!dwrite_factory_) {
        DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
                            reinterpret_cast<IUnknown**>(&dwrite_factory_));
        if (dwrite_factory_) {
            dwrite_factory_->CreateTextFormat(L"Microsoft YaHei UI", nullptr, DWRITE_FONT_WEIGHT_SEMI_BOLD,
                                              DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                              13.5f, L"zh-cn", &title_format_);
            dwrite_factory_->CreateTextFormat(L"Microsoft YaHei UI", nullptr, DWRITE_FONT_WEIGHT_REGULAR,
                                              DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                              13.0f, L"zh-cn", &body_format_);
            dwrite_factory_->CreateTextFormat(L"Microsoft YaHei UI", nullptr, DWRITE_FONT_WEIGHT_REGULAR,
                                              DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                              11.5f, L"zh-cn", &small_format_);
            dwrite_factory_->CreateTextFormat(L"Microsoft YaHei UI", nullptr, DWRITE_FONT_WEIGHT_MEDIUM,
                                              DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                              12.5f, L"zh-cn", &center_format_);
            if (body_format_) body_format_->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
            if (title_format_) title_format_->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
            if (small_format_) small_format_->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
            if (center_format_) {
                center_format_->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
                center_format_->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
            }
        }
    }

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = &SettingsWindow::WndProc;
    wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = kSettingsClass;
    RegisterClassExW(&wc);

    UINT sys_dpi = GetDpiForSystem();
    dpi_scale_ = sys_dpi > 0 ? (static_cast<float>(sys_dpi) / 96.0f) : 1.0f;

    RECT rc = {0, 0,
               static_cast<LONG>(std::ceil(kWindowWidthDip * dpi_scale_)),
               static_cast<LONG>(std::ceil(kWindowHeightDip * dpi_scale_))};
    DWORD style = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX;
    AdjustWindowRectExForDpi(&rc, style, FALSE, 0, sys_dpi);

    int win_w = rc.right - rc.left;
    int win_h = rc.bottom - rc.top;
    int screen_w = GetSystemMetrics(SM_CXSCREEN);
    int screen_h = GetSystemMetrics(SM_CYSCREEN);
    int pos_x = std::max(0, (screen_w - win_w) / 2);
    int pos_y = std::max(0, (screen_h - win_h) / 2);

    hwnd_ = CreateWindowExW(
        0,
        kSettingsClass,
        L"\u7761\u7761\u8F93\u5165\u6CD5 \u00B7 \u8BBE\u7F6E",
        style,
        pos_x, pos_y, win_w, win_h,
        nullptr, nullptr, hinst, this);

    if (hwnd_) {
        UINT dpi = GetDpiForWindow(hwnd_);
        dpi_scale_ = dpi > 0 ? (static_cast<float>(dpi) / 96.0f) : dpi_scale_;
        ApplyWindowChrome(IsSystemDarkMode());
        ShowWindow(hwnd_, SW_SHOW);
        SetForegroundWindow(hwnd_);
        UpdateWindow(hwnd_);
    }
}

void SettingsWindow::SyncExternalPreferences(const WinPreferences& current) {
    prefs_ = current;
    if (hwnd_ && IsWindowVisible(hwnd_)) {
        InvalidateRect(hwnd_, nullptr, FALSE);
    }
}

void SettingsWindow::EnsureRenderResources() {
    if (!render_target_ && d2d_factory_ && hwnd_) {
        RECT rc{};
        GetClientRect(hwnd_, &rc);
        D2D1_SIZE_U size = D2D1::SizeU(
            static_cast<UINT32>(std::max<LONG>(1, rc.right - rc.left)),
            static_cast<UINT32>(std::max<LONG>(1, rc.bottom - rc.top)));
        d2d_factory_->CreateHwndRenderTarget(
            D2D1::RenderTargetProperties(),
            D2D1::HwndRenderTargetProperties(hwnd_, size),
            &render_target_);
    }
}

void SettingsWindow::DiscardRenderResources() {
    SafeRelease(render_target_);
}

void SettingsWindow::ApplyWindowChrome(bool is_dark) {
    if (!hwnd_) return;
    BOOL dark_attr = is_dark ? TRUE : FALSE;
    DwmSetWindowAttribute(hwnd_, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark_attr, sizeof(dark_attr));
    DWORD corner = 2;  // DWMWCP_ROUND
    DwmSetWindowAttribute(hwnd_, DWMWA_WINDOW_CORNER_PREFERENCE, &corner, sizeof(corner));
    DWORD backdrop = 2;  // DWMSBT_MAINWINDOW (Mica on Windows 11)
    DwmSetWindowAttribute(hwnd_, DWMWA_SYSTEMBACKDROP_TYPE, &backdrop, sizeof(backdrop));
}

void SettingsWindow::NotifyChanged() {
    if (on_save_) {
        on_save_(prefs_);
    }
    if (hwnd_) {
        InvalidateRect(hwnd_, nullptr, FALSE);
    }
}

void SettingsWindow::DrawToggleRow(float y, const wchar_t* label, bool on, ControlKind kind, bool dark, bool draw_divider) {
    const float row_h = 38.0f;
    const float left = 20.0f;
    const float right = kWindowWidthDip - 20.0f;

    ID2D1SolidColorBrush* text_brush = nullptr;
    ID2D1SolidColorBrush* track_brush = nullptr;
    ID2D1SolidColorBrush* knob_brush = nullptr;
    ID2D1SolidColorBrush* div_brush = nullptr;

    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.95f, 0.96f, 0.98f, 1.0f) : D2D1::ColorF(0.11f, 0.12f, 0.14f, 1.0f),
        &text_brush);
    render_target_->CreateSolidColorBrush(
        on ? D2D1::ColorF(0.04f, 0.50f, 1.0f, 1.0f)
           : (dark ? D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.18f) : D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.16f)),
        &track_brush);
    render_target_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f), &knob_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.08f) : D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.07f),
        &div_brush);

    if (body_format_ && text_brush) {
        D2D1_RECT_F tr = D2D1::RectF(left + 14.0f, y, right - 64.0f, y + row_h);
        render_target_->DrawTextW(label, static_cast<UINT32>(wcslen(label)), body_format_, tr, text_brush);
    }

    D2D1_RECT_F sw_rect = D2D1::RectF(right - 50.0f, y + 9.0f, right - 14.0f, y + 29.0f);
    if (track_brush) {
        render_target_->FillRoundedRectangle(D2D1::RoundedRect(sw_rect, 10.0f, 10.0f), track_brush);
    }
    if (knob_brush) {
        float cx = on ? (sw_rect.right - 10.0f) : (sw_rect.left + 10.0f);
        float cy = (sw_rect.top + sw_rect.bottom) * 0.5f;
        render_target_->FillEllipse(D2D1::Ellipse(D2D1::Point2F(cx, cy), 7.0f, 7.0f), knob_brush);
    }

    if (draw_divider && div_brush) {
        render_target_->DrawLine(D2D1::Point2F(left + 12.0f, y + row_h),
                                 D2D1::Point2F(right - 12.0f, y + row_h), div_brush, 1.0f);
    }

    hit_regions_.push_back({D2D1::RectF(left, y, right, y + row_h), kind, 0});

    SafeRelease(div_brush);
    SafeRelease(knob_brush);
    SafeRelease(track_brush);
    SafeRelease(text_brush);
}

void SettingsWindow::PaintInputTab(bool dark) {
    ID2D1SolidColorBrush* card_brush = nullptr;
    ID2D1SolidColorBrush* border_brush = nullptr;
    ID2D1SolidColorBrush* accent_brush = nullptr;
    ID2D1SolidColorBrush* hover_brush = nullptr;
    ID2D1SolidColorBrush* text_brush = nullptr;
    ID2D1SolidColorBrush* muted_brush = nullptr;
    ID2D1SolidColorBrush* white_brush = nullptr;

    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.14f, 0.145f, 0.16f, 1.0f) : D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f), &card_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.10f) : D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.09f), &border_brush);
    render_target_->CreateSolidColorBrush(D2D1::ColorF(0.04f, 0.50f, 1.0f, 1.0f), &accent_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.07f) : D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.04f), &hover_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.95f, 0.96f, 0.98f, 1.0f) : D2D1::ColorF(0.11f, 0.12f, 0.14f, 1.0f), &text_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.75f, 0.78f, 0.84f, 0.72f) : D2D1::ColorF(0.35f, 0.37f, 0.42f, 0.82f), &muted_brush);
    render_target_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f), &white_brush);

    // 1. 方案直选网格（4 列 × 2 行）
    const wchar_t* sec1 = L"\u8F93\u5165\u65B9\u6848";
    if (small_format_ && muted_brush) {
        render_target_->DrawTextW(sec1, static_cast<UINT32>(wcslen(sec1)), small_format_,
                                  D2D1::RectF(22.0f, 64.0f, 200.0f, 82.0f), muted_brush);
    }

    const float grid_left = 20.0f;
    const float gap = 8.0f;
    const float cell_w = (kWindowWidthDip - 40.0f - gap * 3.0f) / 4.0f;
    const float cell_h = 34.0f;

    for (size_t i = 0; i < std::size(kSchemes); ++i) {
        int col = static_cast<int>(i % 4);
        int row = static_cast<int>(i / 4);
        float x = grid_left + static_cast<float>(col) * (cell_w + gap);
        float y = 86.0f + static_cast<float>(row) * (cell_h + gap);
        D2D1_RECT_F r = D2D1::RectF(x, y, x + cell_w, y + cell_h);

        bool active = (prefs_.mode == kSchemes[i].mode);
        int32_t reg_idx = static_cast<int32_t>(hit_regions_.size());
        bool hovered = (hovered_region_ == reg_idx);

        if (active) {
            render_target_->FillRoundedRectangle(D2D1::RoundedRect(r, 8.0f, 8.0f), accent_brush);
        } else {
            render_target_->FillRoundedRectangle(D2D1::RoundedRect(r, 8.0f, 8.0f), hovered ? hover_brush : card_brush);
            render_target_->DrawRoundedRectangle(D2D1::RoundedRect(r, 8.0f, 8.0f), border_brush, 1.0f);
        }

        if (center_format_) {
            render_target_->DrawTextW(kSchemes[i].label, static_cast<UINT32>(wcslen(kSchemes[i].label)),
                                      center_format_, r, active ? white_brush : text_brush);
        }
        hit_regions_.push_back({r, ControlKind::Scheme, static_cast<int32_t>(kSchemes[i].mode)});
    }

    // 2. 开关卡片
    const float card_top = 176.0f;
    const float row_h = 38.0f;
    const float card_h = row_h * 7.0f;
    D2D1_RECT_F card_rect = D2D1::RectF(20.0f, card_top, kWindowWidthDip - 20.0f, card_top + card_h);
    render_target_->FillRoundedRectangle(D2D1::RoundedRect(card_rect, 10.0f, 10.0f), card_brush);
    render_target_->DrawRoundedRectangle(D2D1::RoundedRect(card_rect, 10.0f, 10.0f), border_brush, 1.0f);

    DrawToggleRow(card_top + row_h * 0.0f, L"\u5355\u6309 Shift \u5207\u6362\u4E2D\u82F1\u6587",
                  prefs_.shift_toggle_english, ControlKind::SwitchShiftToggle, dark, true);
    DrawToggleRow(card_top + row_h * 1.0f, L"\u5B57\u6BCD / \u6570\u5B57\u540E\u7528\u82F1\u6587\u6807\u70B9",
                  prefs_.smart_punctuation, ControlKind::SwitchSmartPunct, dark, true);
    DrawToggleRow(card_top + row_h * 2.0f, L"\u5168\u62FC\u4E2D\u82F1\u6DF7\u8F93",
                  prefs_.mixed_english_input, ControlKind::SwitchMixedEn, dark, true);
    DrawToggleRow(card_top + row_h * 3.0f, L"\u4E94\u7B14\u56DB\u7801\u552F\u4E00\u81EA\u52A8\u4E0A\u5C4F",
                  prefs_.wubi_four_code_auto_commit, ControlKind::SwitchWubiAuto, dark, true);
    DrawToggleRow(card_top + row_h * 4.0f, L"\u5168\u89D2\u5B57\u7B26\u6A21\u5F0F",
                  prefs_.full_width, ControlKind::SwitchFullWidth, dark, true);
    DrawToggleRow(card_top + row_h * 5.0f, L"\u6309\u5E94\u7528\u8BB0\u5FC6\u4E2D\u82F1\u6587",
                  prefs_.per_app_mode_memory, ControlKind::SwitchPerApp, dark, true);

    // 第 7 行：每页候选数（5 / 6 / 7）
    float ps_y = card_top + row_h * 6.0f;
    const wchar_t* ps_label = L"\u6BCF\u9875\u5019\u9009\u6570";
    if (body_format_ && text_brush) {
        render_target_->DrawTextW(ps_label, static_cast<UINT32>(wcslen(ps_label)), body_format_,
                                  D2D1::RectF(34.0f, ps_y, 260.0f, ps_y + row_h), text_brush);
    }
    const int32_t sizes[] = {5, 6, 7};
    for (int i = 0; i < 3; ++i) {
        float bx = kWindowWidthDip - 20.0f - 14.0f - static_cast<float>(3 - i) * 32.0f + 4.0f;
        D2D1_RECT_F br = D2D1::RectF(bx, ps_y + 7.0f, bx + 26.0f, ps_y + 31.0f);
        bool active = (prefs_.page_size == sizes[i]);
        render_target_->FillRoundedRectangle(D2D1::RoundedRect(br, 6.0f, 6.0f), active ? accent_brush : hover_brush);
        std::wstring num = std::to_wstring(sizes[i]);
        if (center_format_) {
            render_target_->DrawTextW(num.c_str(), static_cast<UINT32>(num.size()),
                                      center_format_, br, active ? white_brush : text_brush);
        }
        hit_regions_.push_back({br, ControlKind::PageSize, sizes[i]});
    }

    SafeRelease(white_brush);
    SafeRelease(muted_brush);
    SafeRelease(text_brush);
    SafeRelease(hover_brush);
    SafeRelease(accent_brush);
    SafeRelease(border_brush);
    SafeRelease(card_brush);
}

void SettingsWindow::PaintAppearanceTab(bool dark) {
    ID2D1SolidColorBrush* stage_brush = nullptr;
    ID2D1SolidColorBrush* card_brush = nullptr;
    ID2D1SolidColorBrush* border_brush = nullptr;
    ID2D1SolidColorBrush* accent_brush = nullptr;
    ID2D1SolidColorBrush* text_brush = nullptr;
    ID2D1SolidColorBrush* muted_brush = nullptr;
    ID2D1SolidColorBrush* white_brush = nullptr;
    ID2D1SolidColorBrush* dark_shell_brush = nullptr;
    ID2D1SolidColorBrush* dark_div_brush = nullptr;

    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.10f, 0.105f, 0.12f, 1.0f) : D2D1::ColorF(0.92f, 0.93f, 0.95f, 1.0f), &stage_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.14f, 0.145f, 0.16f, 1.0f) : D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f), &card_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.10f) : D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.09f), &border_brush);
    render_target_->CreateSolidColorBrush(D2D1::ColorF(0.04f, 0.50f, 1.0f, 1.0f), &accent_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.95f, 0.96f, 0.98f, 1.0f) : D2D1::ColorF(0.11f, 0.12f, 0.14f, 1.0f), &text_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.75f, 0.78f, 0.84f, 0.72f) : D2D1::ColorF(0.35f, 0.37f, 0.42f, 0.82f), &muted_brush);
    render_target_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f), &white_brush);
    render_target_->CreateSolidColorBrush(D2D1::ColorF(0.08f, 0.085f, 0.10f, 0.96f), &dark_shell_brush);
    render_target_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.15f), &dark_div_brush);

    // 1. 实时候选栏预览舞台
    D2D1_RECT_F stage = D2D1::RectF(20.0f, 70.0f, kWindowWidthDip - 20.0f, 250.0f);
    render_target_->FillRoundedRectangle(D2D1::RoundedRect(stage, 12.0f, 12.0f), stage_brush);
    render_target_->DrawRoundedRectangle(D2D1::RoundedRect(stage, 12.0f, 12.0f), border_brush, 1.0f);

    const wchar_t* sample_words[] = {L"\u7761\u7761", L"\u6C34\u7761", L"\u8C01\u8BF4", L"\u7A0E\u7387", L"\u6C34\u5229"};
    bool is_capsule = (prefs_.candidate_style == CandidateStyle::FloatingCapsule);
    bool is_vertical = (prefs_.candidate_style == CandidateStyle::VerticalSeamless);
    bool is_grid = (prefs_.candidate_style == CandidateStyle::SeamlessGrid);
    bool shell_dark = !is_capsule || dark;

    float box_w = is_vertical ? 190.0f : 340.0f;
    float box_h = is_vertical ? 156.0f : 68.0f;
    float bx = (kWindowWidthDip - box_w) * 0.5f;
    float by = 70.0f + (180.0f - box_h) * 0.5f;
    D2D1_RECT_F shell = D2D1::RectF(bx, by, bx + box_w, by + box_h);

    render_target_->FillRoundedRectangle(
        D2D1::RoundedRect(shell, is_capsule ? 12.0f : 8.0f, is_capsule ? 12.0f : 8.0f),
        shell_dark ? dark_shell_brush : card_brush);
    render_target_->DrawRoundedRectangle(
        D2D1::RoundedRect(shell, is_capsule ? 12.0f : 8.0f, is_capsule ? 12.0f : 8.0f),
        shell_dark ? dark_div_brush : border_brush, 1.0f);

    const wchar_t* preedit = L"shui'shui";
    if (small_format_) {
        render_target_->DrawTextW(preedit, static_cast<UINT32>(wcslen(preedit)), small_format_,
                                  D2D1::RectF(bx + 12.0f, by + 6.0f, bx + box_w - 12.0f, by + 24.0f),
                                  shell_dark ? white_brush : text_brush);
    }
    if (!is_capsule) {
        render_target_->DrawLine(D2D1::Point2F(bx + 10.0f, by + 28.0f),
                                 D2D1::Point2F(bx + box_w - 10.0f, by + 28.0f), dark_div_brush, 1.0f);
    }

    int count = is_vertical ? 4 : 5;
    for (int i = 0; i < count; ++i) {
        D2D1_RECT_F ir{};
        if (is_vertical) {
            float ry = by + 32.0f + static_cast<float>(i) * 29.0f;
            ir = D2D1::RectF(bx + 8.0f, ry, bx + box_w - 8.0f, ry + 26.0f);
        } else {
            float cw = (box_w - 16.0f) / static_cast<float>(count);
            float rx = bx + 8.0f + static_cast<float>(i) * cw;
            ir = D2D1::RectF(rx, by + 32.0f, rx + cw - (is_grid ? 0.0f : 4.0f), by + 60.0f);
        }
        bool chosen = (preview_selected_ % count == i);
        if (chosen) {
            render_target_->FillRoundedRectangle(D2D1::RoundedRect(ir, 6.0f, 6.0f), accent_brush);
        }
        if (is_grid && i > 0) {
            render_target_->DrawLine(D2D1::Point2F(ir.left, ir.top + 4.0f),
                                     D2D1::Point2F(ir.left, ir.bottom - 4.0f), dark_div_brush, 1.0f);
        }
        std::wstring item_txt = std::to_wstring(i + 1) + L". " + sample_words[i];
        if (center_format_) {
            render_target_->DrawTextW(item_txt.c_str(), static_cast<UINT32>(item_txt.size()),
                                      center_format_, ir,
                                      chosen ? white_brush : (shell_dark ? white_brush : text_brush));
        }
        hit_regions_.push_back({ir, ControlKind::PreviewCandidate, i});
    }

    // 2. 四套外观选择卡（2×2）
    const float gap = 10.0f;
    const float cw = (kWindowWidthDip - 40.0f - gap) * 0.5f;
    const float ch = 46.0f;
    for (size_t i = 0; i < std::size(kStyles); ++i) {
        int col = static_cast<int>(i % 2);
        int row = static_cast<int>(i / 2);
        float x = 20.0f + static_cast<float>(col) * (cw + gap);
        float y = 272.0f + static_cast<float>(row) * (ch + gap);
        D2D1_RECT_F r = D2D1::RectF(x, y, x + cw, y + ch);

        bool active = (prefs_.candidate_style == kStyles[i].style);
        if (active) {
            render_target_->FillRoundedRectangle(D2D1::RoundedRect(r, 10.0f, 10.0f), accent_brush);
        } else {
            render_target_->FillRoundedRectangle(D2D1::RoundedRect(r, 10.0f, 10.0f), card_brush);
            render_target_->DrawRoundedRectangle(D2D1::RoundedRect(r, 10.0f, 10.0f), border_brush, 1.0f);
        }
        if (center_format_) {
            render_target_->DrawTextW(kStyles[i].label, static_cast<UINT32>(wcslen(kStyles[i].label)),
                                      center_format_, r, active ? white_brush : text_brush);
        }
        hit_regions_.push_back({r, ControlKind::CandidateStyleCard, static_cast<int32_t>(kStyles[i].style)});
    }

    SafeRelease(dark_div_brush);
    SafeRelease(dark_shell_brush);
    SafeRelease(white_brush);
    SafeRelease(muted_brush);
    SafeRelease(text_brush);
    SafeRelease(accent_brush);
    SafeRelease(border_brush);
    SafeRelease(card_brush);
    SafeRelease(stage_brush);
}

void SettingsWindow::Paint() {
    EnsureRenderResources();
    if (!render_target_) return;

    bool dark = IsSystemDarkMode();
    hit_regions_.clear();

    render_target_->BeginDraw();
    render_target_->SetDpi(96.0f * dpi_scale_, 96.0f * dpi_scale_);
    render_target_->Clear(dark ? D2D1::ColorF(0.11f, 0.115f, 0.13f, 1.0f)
                               : D2D1::ColorF(0.955f, 0.96f, 0.97f, 1.0f));

    ID2D1SolidColorBrush* bar_bg = nullptr;
    ID2D1SolidColorBrush* border_brush = nullptr;
    ID2D1SolidColorBrush* accent_brush = nullptr;
    ID2D1SolidColorBrush* text_brush = nullptr;
    ID2D1SolidColorBrush* muted_brush = nullptr;
    ID2D1SolidColorBrush* white_brush = nullptr;

    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.16f, 0.165f, 0.18f, 1.0f) : D2D1::ColorF(0.90f, 0.91f, 0.93f, 1.0f), &bar_bg);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.10f) : D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.09f), &border_brush);
    render_target_->CreateSolidColorBrush(D2D1::ColorF(0.04f, 0.50f, 1.0f, 1.0f), &accent_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.95f, 0.96f, 0.98f, 1.0f) : D2D1::ColorF(0.11f, 0.12f, 0.14f, 1.0f), &text_brush);
    render_target_->CreateSolidColorBrush(
        dark ? D2D1::ColorF(0.75f, 0.78f, 0.84f, 0.75f) : D2D1::ColorF(0.35f, 0.37f, 0.42f, 0.85f), &muted_brush);
    render_target_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f), &white_brush);

    // 顶部栏：应用标志 + 胶囊分段导航 + 当前方案状态胶囊
    D2D1_RECT_F badge = D2D1::RectF(20.0f, 16.0f, 42.0f, 38.0f);
    render_target_->FillRoundedRectangle(D2D1::RoundedRect(badge, 6.0f, 6.0f), accent_brush);
    if (center_format_) {
        render_target_->DrawTextW(L"\u7761", 1, center_format_, badge, white_brush);
    }
    if (title_format_) {
        const wchar_t* app_title = L"\u7761\u7761\u8BBE\u7F6E";
        render_target_->DrawTextW(app_title, static_cast<UINT32>(wcslen(app_title)), title_format_,
                                  D2D1::RectF(50.0f, 14.0f, 150.0f, 40.0f), text_brush);
    }

    D2D1_RECT_F pill_bg = D2D1::RectF(176.0f, 13.0f, 304.0f, 41.0f);
    render_target_->FillRoundedRectangle(D2D1::RoundedRect(pill_bg, 14.0f, 14.0f), bar_bg);

    D2D1_RECT_F tab_in = D2D1::RectF(179.0f, 16.0f, 240.0f, 38.0f);
    D2D1_RECT_F tab_ap = D2D1::RectF(240.0f, 16.0f, 301.0f, 38.0f);
    if (active_tab_ == Tab::Input) {
        render_target_->FillRoundedRectangle(D2D1::RoundedRect(tab_in, 11.0f, 11.0f), accent_brush);
    } else {
        render_target_->FillRoundedRectangle(D2D1::RoundedRect(tab_ap, 11.0f, 11.0f), accent_brush);
    }
    if (center_format_) {
        render_target_->DrawTextW(L"\u8F93\u5165", 2, center_format_, tab_in,
                                  active_tab_ == Tab::Input ? white_brush : muted_brush);
        render_target_->DrawTextW(L"\u5916\u89C2", 2, center_format_, tab_ap,
                                  active_tab_ == Tab::Appearance ? white_brush : muted_brush);
    }
    hit_regions_.push_back({tab_in, ControlKind::TabInput, 0});
    hit_regions_.push_back({tab_ap, ControlKind::TabAppearance, 1});

    // 右侧当前方案胶囊
    D2D1_RECT_F status_pill = D2D1::RectF(kWindowWidthDip - 96.0f, 16.0f, kWindowWidthDip - 20.0f, 38.0f);
    render_target_->FillRoundedRectangle(D2D1::RoundedRect(status_pill, 11.0f, 11.0f), bar_bg);
    const wchar_t* cur_mode_label = ModeDisplayLabel(prefs_.mode);
    if (center_format_) {
        render_target_->DrawTextW(cur_mode_label, static_cast<UINT32>(wcslen(cur_mode_label)),
                                  center_format_, status_pill, muted_brush);
    }

    render_target_->DrawLine(D2D1::Point2F(0.0f, 54.0f), D2D1::Point2F(kWindowWidthDip, 54.0f), border_brush, 1.0f);

    if (active_tab_ == Tab::Input) {
        PaintInputTab(dark);
    } else {
        PaintAppearanceTab(dark);
    }

    SafeRelease(white_brush);
    SafeRelease(muted_brush);
    SafeRelease(text_brush);
    SafeRelease(accent_brush);
    SafeRelease(border_brush);
    SafeRelease(bar_bg);

    HRESULT hr = render_target_->EndDraw();
    if (hr == D2DERR_RECREATE_TARGET) {
        DiscardRenderResources();
    }
}

int32_t SettingsWindow::HitTest(float dip_x, float dip_y) const {
    for (size_t i = 0; i < hit_regions_.size(); ++i) {
        const auto& r = hit_regions_[i].rect;
        if (dip_x >= r.left && dip_x <= r.right && dip_y >= r.top && dip_y <= r.bottom) {
            return static_cast<int32_t>(i);
        }
    }
    return -1;
}

LRESULT CALLBACK SettingsWindow::WndProc(HWND hwnd, UINT msg, WPARAM w_param, LPARAM l_param) {
    SettingsWindow* self = nullptr;
    if (msg == WM_NCCREATE) {
        auto* cs = reinterpret_cast<CREATESTRUCTW*>(l_param);
        self = static_cast<SettingsWindow*>(cs->lpCreateParams);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
        self->hwnd_ = hwnd;
    } else {
        self = reinterpret_cast<SettingsWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    }
    return self ? self->HandleMessage(msg, w_param, l_param) : DefWindowProcW(hwnd, msg, w_param, l_param);
}

LRESULT SettingsWindow::HandleMessage(UINT msg, WPARAM w_param, LPARAM l_param) {
    switch (msg) {
        case WM_PAINT: {
            PAINTSTRUCT ps{};
            BeginPaint(hwnd_, &ps);
            Paint();
            EndPaint(hwnd_, &ps);
            return 0;
        }
        case WM_SIZE:
            if (render_target_) {
                render_target_->Resize(D2D1::SizeU(LOWORD(l_param), HIWORD(l_param)));
            }
            return 0;
        case WM_DPICHANGED: {
            UINT dpi = HIWORD(w_param);
            dpi_scale_ = dpi > 0 ? (static_cast<float>(dpi) / 96.0f) : 1.0f;
            auto* suggested = reinterpret_cast<const RECT*>(l_param);
            if (suggested) {
                SetWindowPos(hwnd_, nullptr, suggested->left, suggested->top,
                             suggested->right - suggested->left, suggested->bottom - suggested->top,
                             SWP_NOZORDER | SWP_NOACTIVATE);
            }
            InvalidateRect(hwnd_, nullptr, FALSE);
            return 0;
        }
        case WM_MOUSEMOVE: {
            float x = static_cast<float>(GET_X_LPARAM(l_param)) / dpi_scale_;
            float y = static_cast<float>(GET_Y_LPARAM(l_param)) / dpi_scale_;
            int32_t hit = HitTest(x, y);
            if (hit != hovered_region_) {
                hovered_region_ = hit;
                InvalidateRect(hwnd_, nullptr, FALSE);
            }
            return 0;
        }
        case WM_LBUTTONUP: {
            float x = static_cast<float>(GET_X_LPARAM(l_param)) / dpi_scale_;
            float y = static_cast<float>(GET_Y_LPARAM(l_param)) / dpi_scale_;
            int32_t hit = HitTest(x, y);
            if (hit >= 0 && hit < static_cast<int32_t>(hit_regions_.size())) {
                const auto& reg = hit_regions_[static_cast<size_t>(hit)];
                switch (reg.kind) {
                    case ControlKind::TabInput:
                        active_tab_ = Tab::Input;
                        InvalidateRect(hwnd_, nullptr, FALSE);
                        break;
                    case ControlKind::TabAppearance:
                        active_tab_ = Tab::Appearance;
                        InvalidateRect(hwnd_, nullptr, FALSE);
                        break;
                    case ControlKind::Scheme:
                        prefs_.mode = static_cast<InputMode>(reg.value);
                        if (IsChineseMode(prefs_.mode)) prefs_.last_chinese_mode = prefs_.mode;
                        NotifyChanged();
                        break;
                    case ControlKind::SwitchShiftToggle:
                        prefs_.shift_toggle_english = !prefs_.shift_toggle_english;
                        NotifyChanged();
                        break;
                    case ControlKind::SwitchSmartPunct:
                        prefs_.smart_punctuation = !prefs_.smart_punctuation;
                        NotifyChanged();
                        break;
                    case ControlKind::SwitchMixedEn:
                        prefs_.mixed_english_input = !prefs_.mixed_english_input;
                        NotifyChanged();
                        break;
                    case ControlKind::SwitchWubiAuto:
                        prefs_.wubi_four_code_auto_commit = !prefs_.wubi_four_code_auto_commit;
                        NotifyChanged();
                        break;
                    case ControlKind::SwitchFullWidth:
                        prefs_.full_width = !prefs_.full_width;
                        NotifyChanged();
                        break;
                    case ControlKind::SwitchPerApp:
                        prefs_.per_app_mode_memory = !prefs_.per_app_mode_memory;
                        NotifyChanged();
                        break;
                    case ControlKind::PageSize:
                        prefs_.page_size = reg.value;
                        NotifyChanged();
                        break;
                    case ControlKind::CandidateStyleCard:
                        prefs_.candidate_style = static_cast<CandidateStyle>(reg.value);
                        NotifyChanged();
                        break;
                    case ControlKind::PreviewCandidate:
                        preview_selected_ = reg.value;
                        InvalidateRect(hwnd_, nullptr, FALSE);
                        break;
                }
            }
            return 0;
        }
        case WM_SETTINGCHANGE:
            ApplyWindowChrome(IsSystemDarkMode());
            InvalidateRect(hwnd_, nullptr, FALSE);
            return 0;
        case WM_CLOSE:
            ShowWindow(hwnd_, SW_HIDE);
            return 0;
        default:
            return DefWindowProcW(hwnd_, msg, w_param, l_param);
    }
}

}  // namespace shuishui::server
