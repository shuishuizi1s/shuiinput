#include "LangBarButton.h"
#include "Globals.h"

#include <oleauto.h>
#include <olectl.h>

namespace shuishui::tsf {

namespace {
constexpr DWORD kLangBarSinkCookie = 0x53534C42;  // "SSLB"
}

LangBarButton::LangBarButton(std::function<void()> on_toggle, std::function<void()> on_open_settings)
    : on_toggle_(std::move(on_toggle)), on_open_settings_(std::move(on_open_settings)) {
    DllAddRef();
}

LangBarButton::~LangBarButton() {
    if (sink_) {
        sink_->Release();
        sink_ = nullptr;
    }
    DllRelease();
}

void LangBarButton::SetMode(InputMode mode) {
    if (mode_ == mode) return;
    mode_ = mode;
    if (sink_) {
        sink_->OnUpdate(TF_LBI_TEXT | TF_LBI_TOOLTIP);
    }
}

STDMETHODIMP LangBarButton::QueryInterface(REFIID riid, void** ppv_obj) {
    if (!ppv_obj) return E_INVALIDARG;
    *ppv_obj = nullptr;
    if (IsEqualIID(riid, IID_IUnknown) ||
        IsEqualIID(riid, IID_ITfLangBarItem) ||
        IsEqualIID(riid, IID_ITfLangBarItemButton)) {
        *ppv_obj = static_cast<ITfLangBarItemButton*>(this);
    } else if (IsEqualIID(riid, IID_ITfSource)) {
        *ppv_obj = static_cast<ITfSource*>(this);
    } else {
        return E_NOINTERFACE;
    }
    AddRef();
    return S_OK;
}

STDMETHODIMP_(ULONG) LangBarButton::AddRef() {
    return ref_count_.fetch_add(1, std::memory_order_relaxed) + 1;
}

STDMETHODIMP_(ULONG) LangBarButton::Release() {
    ULONG c = ref_count_.fetch_sub(1, std::memory_order_acq_rel) - 1;
    if (c == 0) delete this;
    return c;
}

STDMETHODIMP LangBarButton::GetInfo(TF_LANGBARITEMINFO* p_info) {
    if (!p_info) return E_INVALIDARG;
    p_info->clsidService = kClsidTextService;
    p_info->guidItem = kGuidLangBarItem;
    p_info->dwStyle = TF_LBI_STYLE_BTN_BUTTON | TF_LBI_STYLE_SHOWNINTRAY;
    p_info->ulSort = 0;
    lstrcpynW(p_info->szDescription, kDisplayName, ARRAYSIZE(p_info->szDescription));
    return S_OK;
}

STDMETHODIMP LangBarButton::GetStatus(DWORD* pdw_status) {
    if (!pdw_status) return E_INVALIDARG;
    *pdw_status = 0;
    return S_OK;
}

STDMETHODIMP LangBarButton::Show(BOOL /*f_show*/) {
    return S_OK;
}

STDMETHODIMP LangBarButton::GetTooltipString(BSTR* pbstr_tool) {
    if (!pbstr_tool) return E_INVALIDARG;
    const wchar_t* tip = IsChineseMode(mode_)
        ? L"\u7761\u7761\u8F93\u5165\u6CD5\uFF08\u4E2D\u6587\uFF09"
        : L"\u7761\u7761\u8F93\u5165\u6CD5\uFF08\u82F1\u6587\uFF09";
    *pbstr_tool = SysAllocString(tip);
    return *pbstr_tool ? S_OK : E_OUTOFMEMORY;
}

STDMETHODIMP LangBarButton::OnClick(TfLBIClick click, POINT /*pt*/, const RECT* /*prc_area*/) {
    if (click == TF_LBI_CLK_LEFT && on_toggle_) {
        on_toggle_();
    } else if (click == TF_LBI_CLK_RIGHT && on_open_settings_) {
        on_open_settings_();
    }
    return S_OK;
}

STDMETHODIMP LangBarButton::InitMenu(ITfMenu* /*p_menu*/) {
    return S_OK;
}

STDMETHODIMP LangBarButton::OnMenuSelect(UINT /*w_id*/) {
    return S_OK;
}

STDMETHODIMP LangBarButton::GetIcon(HICON* ph_icon) {
    if (!ph_icon) return E_INVALIDARG;
    *ph_icon = nullptr;
    return S_OK;
}

STDMETHODIMP LangBarButton::GetText(BSTR* pbstr_text) {
    if (!pbstr_text) return E_INVALIDARG;
    const wchar_t* label = IsChineseMode(mode_) ? L"\u4E2D" : L"\u82F1";
    *pbstr_text = SysAllocString(label);
    return *pbstr_text ? S_OK : E_OUTOFMEMORY;
}

STDMETHODIMP LangBarButton::AdviseSink(REFIID riid, IUnknown* punk, DWORD* pdw_cookie) {
    if (!punk || !pdw_cookie) return E_INVALIDARG;
    if (!IsEqualIID(riid, IID_ITfLangBarItemSink)) return CONNECT_E_CANNOTCONNECT;
    if (sink_) return CONNECT_E_ADVISELIMIT;
    HRESULT hr = punk->QueryInterface(IID_ITfLangBarItemSink, reinterpret_cast<void**>(&sink_));
    if (SUCCEEDED(hr)) {
        *pdw_cookie = kLangBarSinkCookie;
    }
    return hr;
}

STDMETHODIMP LangBarButton::UnadviseSink(DWORD dw_cookie) {
    if (dw_cookie != kLangBarSinkCookie || !sink_) return CONNECT_E_NOCONNECTION;
    sink_->Release();
    sink_ = nullptr;
    return S_OK;
}

}  // namespace shuishui::tsf
