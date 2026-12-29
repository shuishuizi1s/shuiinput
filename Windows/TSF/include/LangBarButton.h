#pragma once

#include "shuishui/Types.h"

#include <msctf.h>
#include <atomic>
#include <functional>

namespace shuishui::tsf {

class LangBarButton final : public ITfLangBarItemButton, public ITfSource {
public:
    LangBarButton(std::function<void()> on_toggle, std::function<void()> on_open_settings);
    ~LangBarButton();

    void SetMode(InputMode mode);

    // IUnknown
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv_obj) override;
    STDMETHODIMP_(ULONG) AddRef() override;
    STDMETHODIMP_(ULONG) Release() override;

    // ITfLangBarItem
    STDMETHODIMP GetInfo(TF_LANGBARITEMINFO* p_info) override;
    STDMETHODIMP GetStatus(DWORD* pdw_status) override;
    STDMETHODIMP Show(BOOL f_show) override;
    STDMETHODIMP GetTooltipString(BSTR* pbstr_tool) override;

    // ITfLangBarItemButton
    STDMETHODIMP OnClick(TfLBIClick click, POINT pt, const RECT* prc_area) override;
    STDMETHODIMP InitMenu(ITfMenu* p_menu) override;
    STDMETHODIMP OnMenuSelect(UINT w_id) override;
    STDMETHODIMP GetIcon(HICON* ph_icon) override;
    STDMETHODIMP GetText(BSTR* pbstr_text) override;

    // ITfSource
    STDMETHODIMP AdviseSink(REFIID riid, IUnknown* punk, DWORD* pdw_cookie) override;
    STDMETHODIMP UnadviseSink(DWORD dw_cookie) override;

private:
    std::atomic<ULONG> ref_count_{1};
    InputMode mode_ = InputMode::Pinyin26;
    std::function<void()> on_toggle_;
    std::function<void()> on_open_settings_;
    ITfLangBarItemSink* sink_ = nullptr;
};

}  // namespace shuishui::tsf
