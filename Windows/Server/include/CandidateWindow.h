#pragma once

#include "shuishui/Types.h"

#include <d2d1.h>
#include <dwrite.h>
#include <windows.h>
#include <functional>
#include <vector>

namespace shuishui::server {

class CandidateWindow {
public:
    explicit CandidateWindow(std::function<void(int32_t)> on_select_candidate);
    ~CandidateWindow();

    bool Create(HINSTANCE hinst);
    void Destroy();

    void ShowState(const CompositionState& state, CandidateStyle style, const CaretRect& caret, bool has_caret);
    void Hide();

private:
    static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM w_param, LPARAM l_param);
    LRESULT HandleMessage(UINT msg, WPARAM w_param, LPARAM l_param);

    void EnsureRenderResources();
    void DiscardRenderResources();
    void ApplyWindowBackdrop(CandidateStyle style, bool is_dark);
    void Paint();
    void ComputeLayoutAndResize(const CaretRect& caret, bool has_caret);
    int32_t HitTestCandidate(float dip_x, float dip_y) const;
    static bool IsSystemDarkMode();

    HWND hwnd_ = nullptr;
    std::function<void(int32_t)> on_select_;

    ID2D1Factory* d2d_factory_ = nullptr;
    ID2D1HwndRenderTarget* render_target_ = nullptr;
    IDWriteFactory* dwrite_factory_ = nullptr;
    IDWriteTextFormat* preedit_format_ = nullptr;
    IDWriteTextFormat* candidate_format_ = nullptr;
    IDWriteTextFormat* index_format_ = nullptr;

    CompositionState state_;
    CandidateStyle style_ = CandidateStyle::FloatingCapsule;
    int32_t hovered_index_ = -1;
    float dpi_scale_ = 1.0f;
    float width_dip_ = 280.0f;
    float height_dip_ = 68.0f;
    std::vector<D2D1_RECT_F> item_rects_;
};

}  // namespace shuishui::server
