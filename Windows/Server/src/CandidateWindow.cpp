#include "CandidateWindow.h"

#include <dwmapi.h>
#include <windowsx.h>
#include <algorithm>
#include <cmath>
#include <string>

#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif
#ifndef DWMWA_SYSTEMBACKDROP_TYPE
#define DWMWA_SYSTEMBACKDROP_TYPE 38
#endif
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

namespace shuishui::server {

namespace {

constexpr wchar_t kCandidateClassName[] = L"ShuiShuiCandidateWindow";

std::wstring Utf8ToWide(const std::string& utf8) {
    if (utf8.empty()) return {};
    int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    if (len <= 0) return {};
    std::wstring out(static_cast<size_t>(len), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), out.data(), len);
    return out;
}

template <typename T>
void SafeRelease(T*& p) {
    if (p) {
        p->Release();
        p = nullptr;
    }
}

}  // namespace

CandidateWindow::CandidateWindow(std::function<void(int32_t)> on_select_candidate)
    : on_select_(std::move(on_select_candidate)) {}

CandidateWindow::~CandidateWindow() {
    Destroy();
}

bool CandidateWindow::IsSystemDarkMode() {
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

bool CandidateWindow::Create(HINSTANCE hinst) {
    D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, &d2d_factory_);
    DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory), reinterpret_cast<IUnknown**>(&dwrite_factory_));

    if (dwrite_factory_) {
        dwrite_factory_->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_SEMI_BOLD,
                                          DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                          13.0f, L"zh-cn", &preedit_format_);
        dwrite_factory_->CreateTextFormat(L"Microsoft YaHei UI", nullptr, DWRITE_FONT_WEIGHT_REGULAR,
                                          DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                          15.5f, L"zh-cn", &candidate_format_);
        dwrite_factory_->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_MEDIUM,
                                          DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                          12.0f, L"zh-cn", &index_format_);
    }

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = &CandidateWindow::WndProc;
    wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = kCandidateClassName;
    RegisterClassExW(&wc);

    hwnd_ = CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        kCandidateClassName,
        L"",
        WS_POPUP,
        0, 0, 280, 68,
        nullptr,
        nullptr,
        hinst,
        this);

    return hwnd_ != nullptr;
}

void CandidateWindow::Destroy() {
    DiscardRenderResources();
    if (hwnd_) {
        DestroyWindow(hwnd_);
        hwnd_ = nullptr;
    }
    SafeRelease(index_format_);
    SafeRelease(candidate_format_);
    SafeRelease(preedit_format_);
    SafeRelease(dwrite_factory_);
    SafeRelease(d2d_factory_);
}

void CandidateWindow::EnsureRenderResources() {
    if (!render_target_ && d2d_factory_ && hwnd_) {
        RECT rc{};
        GetClientRect(hwnd_, &rc);
        D2D1_SIZE_U size = D2D1::SizeU(
            static_cast<UINT32>(std::max<LONG>(1, rc.right - rc.left)),
            static_cast<UINT32>(std::max<LONG>(1, rc.bottom - rc.top)));
        d2d_factory_->CreateHwndRenderTarget(
            D2D1::RenderTargetProperties(
                D2D1_RENDER_TARGET_TYPE_DEFAULT,
                D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED)),
            D2D1::HwndRenderTargetProperties(hwnd_, size),
            &render_target_);
    }
}

void CandidateWindow::DiscardRenderResources() {
    SafeRelease(render_target_);
}

void CandidateWindow::ApplyWindowBackdrop(CandidateStyle style, bool is_dark) {
    if (!hwnd_) return;
    DWORD corner = 2;  // DWMWCP_ROUND
    DwmSetWindowAttribute(hwnd_, DWMWA_WINDOW_CORNER_PREFERENCE, &corner, sizeof(corner));

    BOOL dark_attr = (style == CandidateStyle::FloatingCapsule) ? (is_dark ? TRUE : FALSE) : TRUE;
    DwmSetWindowAttribute(hwnd_, DWMWA_USE_IMMERSIVE_DARK_MODE, &dark_attr, sizeof(dark_attr));

    // Windows 11 22H2+ Acrylic 瞬态悬浮材质（DWMSBT_TRANSIENTWINDOW = 3）
    DWORD backdrop = 3;
    DwmSetWindowAttribute(hwnd_, DWMWA_SYSTEMBACKDROP_TYPE, &backdrop, sizeof(backdrop));
}

void CandidateWindow::ShowState(const CompositionState& state, CandidateStyle style, const CaretRect& caret, bool has_caret) {
    if (!hwnd_ || !state.is_composing) {
        Hide();
        return;
    }
    state_ = state;
    style_ = style;
    hovered_index_ = -1;

    UINT dpi = GetDpiForWindow(hwnd_);
    dpi_scale_ = dpi > 0 ? (static_cast<float>(dpi) / 96.0f) : 1.0f;
    ApplyWindowBackdrop(style_, IsSystemDarkMode());
    ComputeLayoutAndResize(caret, has_caret);

    ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
    InvalidateRect(hwnd_, nullptr, FALSE);
}

void CandidateWindow::Hide() {
    if (hwnd_ && IsWindowVisible(hwnd_)) {
        ShowWindow(hwnd_, SW_HIDE);
    }
}

void CandidateWindow::ComputeLayoutAndResize(const CaretRect& caret, bool has_caret) {
    int32_t start = std::clamp(state_.page_start, 0, static_cast<int32_t>(state_.candidates.size()));
    int32_t count = std::min(state_.page_size, static_cast<int32_t>(state_.candidates.size()) - start);
    if (count < 0) count = 0;

    item_rects_.clear();
    const float pad = 10.0f;
    const float header_h = 26.0f;

    if (style_ == CandidateStyle::VerticalSeamless) {
        float row_h = 30.0f;
        width_dip_ = 220.0f;
        height_dip_ = pad * 2.0f + header_h + static_cast<float>(std::max(1, count)) * row_h;
        for (int32_t i = 0; i < count; ++i) {
            float top = pad + header_h + static_cast<float>(i) * row_h;
            item_rects_.push_back(D2D1::RectF(pad, top, width_dip_ - pad, top + row_h - 2.0f));
        }
    } else {
        float x = pad;
        float row_y = pad + header_h + 4.0f;
        float row_h = 30.0f;
        for (int32_t i = 0; i < count; ++i) {
            const auto& cand = state_.candidates[static_cast<size_t>(start + i)];
            float est_w = 34.0f + static_cast<float>(std::max<size_t>(2, cand.text.size())) * 7.2f;
            est_w = std::clamp(est_w, 56.0f, 180.0f);
            item_rects_.push_back(D2D1::RectF(x, row_y, x + est_w, row_y + row_h));
            x += est_w + (style_ == CandidateStyle::SeamlessGrid ? 0.0f : 6.0f);
        }
        width_dip_ = std::max(200.0f, x + pad);
        height_dip_ = row_y + row_h + pad;
    }

    int px_w = static_cast<int>(std::ceil(width_dip_ * dpi_scale_));
    int px_h = static_cast<int>(std::ceil(height_dip_ * dpi_scale_));

    int pos_x = has_caret ? caret.left : 200;
    int pos_y = has_caret ? (caret.bottom + 6) : 200;

    POINT anchor{pos_x, pos_y};
    HMONITOR mon = MonitorFromPoint(anchor, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (GetMonitorInfoW(mon, &mi)) {
        const RECT& work = mi.rcWork;
        if (pos_x + px_w > work.right) pos_x = work.right - px_w - 4;
        if (pos_x < work.left) pos_x = work.left + 4;
        if (pos_y + px_h > work.bottom) {
            // 底部空间不足时自动翻转到光标上方
            pos_y = has_caret ? (caret.top - px_h - 6) : (work.bottom - px_h - 4);
        }
        if (pos_y < work.top) pos_y = work.top + 4;
    }

    SetWindowPos(hwnd_, HWND_TOPMOST, pos_x, pos_y, px_w, px_h, SWP_NOACTIVATE);
    if (render_target_) {
        render_target_->Resize(D2D1::SizeU(static_cast<UINT32>(px_w), static_cast<UINT32>(px_h)));
    }
}

void CandidateWindow::Paint() {
    EnsureRenderResources();
    if (!render_target_) return;

    bool dark = (style_ != CandidateStyle::FloatingCapsule) || IsSystemDarkMode();

    render_target_->BeginDraw();
    render_target_->SetDpi(96.0f * dpi_scale_, 96.0f * dpi_scale_);

    D2D1_COLOR_F bg = dark
        ? (style_ == CandidateStyle::FloatingCapsule
               ? D2D1::ColorF(0.14f, 0.14f, 0.155f, 0.94f)
               : D2D1::ColorF(0.06f, 0.06f, 0.07f, 0.92f))
        : D2D1::ColorF(0.965f, 0.965f, 0.975f, 0.96f);

    D2D1_COLOR_F primary_text = dark
        ? D2D1::ColorF(0.96f, 0.96f, 0.97f, 1.0f)
        : D2D1::ColorF(0.11f, 0.11f, 0.12f, 1.0f);

    D2D1_COLOR_F secondary_text = dark
        ? D2D1::ColorF(0.88f, 0.90f, 0.95f, 0.60f)
        : D2D1::ColorF(0.24f, 0.24f, 0.28f, 0.60f);

    D2D1_COLOR_F accent_fill = dark
        ? D2D1::ColorF(0.04f, 0.518f, 1.0f, 0.95f)
        : D2D1::ColorF(0.0f, 0.478f, 1.0f, 0.95f);

    D2D1_COLOR_F hover_fill = dark
        ? D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.10f)
        : D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.07f);

    D2D1_COLOR_F divider_color = dark
        ? D2D1::ColorF(1.0f, 1.0f, 1.0f, 0.14f)
        : D2D1::ColorF(0.0f, 0.0f, 0.0f, 0.10f);

    render_target_->Clear(bg);

    ID2D1SolidColorBrush* text_brush = nullptr;
    ID2D1SolidColorBrush* sub_brush = nullptr;
    ID2D1SolidColorBrush* accent_brush = nullptr;
    ID2D1SolidColorBrush* hover_brush = nullptr;
    ID2D1SolidColorBrush* white_brush = nullptr;
    ID2D1SolidColorBrush* div_brush = nullptr;

    render_target_->CreateSolidColorBrush(primary_text, &text_brush);
    render_target_->CreateSolidColorBrush(secondary_text, &sub_brush);
    render_target_->CreateSolidColorBrush(accent_fill, &accent_brush);
    render_target_->CreateSolidColorBrush(hover_fill, &hover_brush);
    render_target_->CreateSolidColorBrush(D2D1::ColorF(1.0f, 1.0f, 1.0f, 1.0f), &white_brush);
    render_target_->CreateSolidColorBrush(divider_color, &div_brush);

    // 顶部编码栏 + 模式角标
    std::wstring header = Utf8ToWide(state_.preedit);
    if (!state_.mode_badge.empty()) {
        header += L"  [" + Utf8ToWide(state_.mode_badge) + L"]";
    }
    if (preedit_format_ && text_brush) {
        D2D1_RECT_F hdr_rect = D2D1::RectF(12.0f, 8.0f, width_dip_ - 12.0f, 30.0f);
        render_target_->DrawTextW(header.c_str(), static_cast<UINT32>(header.size()),
                                  preedit_format_, hdr_rect, text_brush);
    }

    if (style_ != CandidateStyle::FloatingCapsule && div_brush) {
        render_target_->DrawLine(D2D1::Point2F(10.0f, 34.0f), D2D1::Point2F(width_dip_ - 10.0f, 34.0f), div_brush, 1.0f);
    }

    // 候选列表
    int32_t start = std::clamp(state_.page_start, 0, static_cast<int32_t>(state_.candidates.size()));
    for (size_t i = 0; i < item_rects_.size(); ++i) {
        size_t abs_i = static_cast<size_t>(start) + i;
        if (abs_i >= state_.candidates.size()) break;

        bool selected = (static_cast<int32_t>(abs_i) == state_.highlighted_index);
        bool hovered = (static_cast<int32_t>(i) == hovered_index_);
        const D2D1_RECT_F& r = item_rects_[i];
        float radius = (style_ == CandidateStyle::FloatingCapsule) ? 8.0f : 6.0f;

        if (selected && accent_brush) {
            render_target_->FillRoundedRectangle(D2D1::RoundedRect(r, radius, radius), accent_brush);
        } else if (hovered && hover_brush) {
            render_target_->FillRoundedRectangle(D2D1::RoundedRect(r, radius, radius), hover_brush);
        }

        if (style_ == CandidateStyle::SeamlessGrid && i > 0 && div_brush) {
            render_target_->DrawLine(D2D1::Point2F(r.left, r.top + 4.0f), D2D1::Point2F(r.left, r.bottom - 4.0f), div_brush, 1.0f);
        }

        std::wstring idx_text = std::to_wstring(i + 1) + L".";
        std::wstring word = Utf8ToWide(state_.candidates[abs_i].text);
        if (state_.show_wubi_codes && !state_.candidates[abs_i].comment.empty()) {
            word += L" " + Utf8ToWide(state_.candidates[abs_i].comment);
        }

        if (index_format_) {
            D2D1_RECT_F idx_rect = D2D1::RectF(r.left + 8.0f, r.top + 6.0f, r.left + 24.0f, r.bottom);
            render_target_->DrawTextW(idx_text.c_str(), static_cast<UINT32>(idx_text.size()),
                                      index_format_, idx_rect, selected ? white_brush : sub_brush);
        }
        if (candidate_format_) {
            D2D1_RECT_F word_rect = D2D1::RectF(r.left + 24.0f, r.top + 4.0f, r.right - 6.0f, r.bottom);
            render_target_->DrawTextW(word.c_str(), static_cast<UINT32>(word.size()),
                                      candidate_format_, word_rect, selected ? white_brush : text_brush);
        }
    }

    SafeRelease(div_brush);
    SafeRelease(white_brush);
    SafeRelease(hover_brush);
    SafeRelease(accent_brush);
    SafeRelease(sub_brush);
    SafeRelease(text_brush);

    HRESULT hr = render_target_->EndDraw();
    if (hr == D2DERR_RECREATE_TARGET) {
        DiscardRenderResources();
    }
}

int32_t CandidateWindow::HitTestCandidate(float dip_x, float dip_y) const {
    for (size_t i = 0; i < item_rects_.size(); ++i) {
        const auto& r = item_rects_[i];
        if (dip_x >= r.left && dip_x <= r.right && dip_y >= r.top && dip_y <= r.bottom) {
            return static_cast<int32_t>(i);
        }
    }
    return -1;
}

LRESULT CALLBACK CandidateWindow::WndProc(HWND hwnd, UINT msg, WPARAM w_param, LPARAM l_param) {
    CandidateWindow* self = nullptr;
    if (msg == WM_NCCREATE) {
        auto* cs = reinterpret_cast<CREATESTRUCTW*>(l_param);
        self = static_cast<CandidateWindow*>(cs->lpCreateParams);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
        self->hwnd_ = hwnd;
    } else {
        self = reinterpret_cast<CandidateWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    }
    return self ? self->HandleMessage(msg, w_param, l_param) : DefWindowProcW(hwnd, msg, w_param, l_param);
}

LRESULT CandidateWindow::HandleMessage(UINT msg, WPARAM w_param, LPARAM l_param) {
    switch (msg) {
        case WM_MOUSEACTIVATE:
            return MA_NOACTIVATE;
        case WM_PAINT: {
            PAINTSTRUCT ps{};
            BeginPaint(hwnd_, &ps);
            Paint();
            EndPaint(hwnd_, &ps);
            return 0;
        }
        case WM_MOUSEMOVE: {
            float dip_x = static_cast<float>(GET_X_LPARAM(l_param)) / dpi_scale_;
            float dip_y = static_cast<float>(GET_Y_LPARAM(l_param)) / dpi_scale_;
            int32_t hit = HitTestCandidate(dip_x, dip_y);
            if (hit != hovered_index_) {
                hovered_index_ = hit;
                InvalidateRect(hwnd_, nullptr, FALSE);
            }
            return 0;
        }
        case WM_LBUTTONUP: {
            float dip_x = static_cast<float>(GET_X_LPARAM(l_param)) / dpi_scale_;
            float dip_y = static_cast<float>(GET_Y_LPARAM(l_param)) / dpi_scale_;
            int32_t hit = HitTestCandidate(dip_x, dip_y);
            if (hit >= 0 && on_select_) {
                on_select_(hit);
            }
            return 0;
        }
        default:
            return DefWindowProcW(hwnd_, msg, w_param, l_param);
    }
}

}  // namespace shuishui::server
