#pragma once

#include "IpcClient.h"
#include "LangBarButton.h"

#include <msctf.h>
#include <atomic>
#include <string>

namespace shuishui::tsf {

class TextService final
    : public ITfTextInputProcessorEx,
      public ITfThreadMgrEventSink,
      public ITfKeyEventSink,
      public ITfCompositionSink {
public:
    TextService();
    ~TextService();

    // IUnknown
    STDMETHODIMP QueryInterface(REFIID riid, void** ppv_obj) override;
    STDMETHODIMP_(ULONG) AddRef() override;
    STDMETHODIMP_(ULONG) Release() override;

    // ITfTextInputProcessor
    STDMETHODIMP Activate(ITfThreadMgr* p_tim, TfClientId tid) override;
    STDMETHODIMP Deactivate() override;

    // ITfTextInputProcessorEx
    STDMETHODIMP ActivateEx(ITfThreadMgr* p_tim, TfClientId tid, DWORD dw_flags) override;

    // ITfThreadMgrEventSink
    STDMETHODIMP OnInitDocumentMgr(ITfDocumentMgr* p_dim) override;
    STDMETHODIMP OnUninitDocumentMgr(ITfDocumentMgr* p_dim) override;
    STDMETHODIMP OnSetFocus(ITfDocumentMgr* p_dim_focus, ITfDocumentMgr* p_dim_prev_focus) override;
    STDMETHODIMP OnPushContext(ITfContext* p_ic) override;
    STDMETHODIMP OnPopContext(ITfContext* p_ic) override;

    // ITfKeyEventSink
    STDMETHODIMP OnSetFocus(BOOL f_foreground) override;
    STDMETHODIMP OnTestKeyDown(ITfContext* p_ic, WPARAM w_param, LPARAM l_param, BOOL* pf_eaten) override;
    STDMETHODIMP OnTestKeyUp(ITfContext* p_ic, WPARAM w_param, LPARAM l_param, BOOL* pf_eaten) override;
    STDMETHODIMP OnKeyDown(ITfContext* p_ic, WPARAM w_param, LPARAM l_param, BOOL* pf_eaten) override;
    STDMETHODIMP OnKeyUp(ITfContext* p_ic, WPARAM w_param, LPARAM l_param, BOOL* pf_eaten) override;
    STDMETHODIMP OnPreservedKey(ITfContext* p_ic, REFGUID rguid, BOOL* pf_eaten) override;

    // ITfCompositionSink
    STDMETHODIMP OnCompositionTerminated(TfEditCookie ec_write, ITfComposition* p_composition) override;

    void ApplyEditResult(TfEditCookie ec,
                         ITfContext* context,
                         const ipc::KeyResultResponse& resp);
    bool QueryCaretRect(TfEditCookie ec, ITfContext* context, CaretRect& out_rect);

private:
    bool InitThreadMgrEventSink();
    void UninitThreadMgrEventSink();
    bool InitKeyEventSink();
    void UninitKeyEventSink();
    bool InitLangBar();
    void UninitLangBar();

    KeyEvent TranslateKeyEvent(WPARAM w_param, LPARAM l_param, bool key_up) const;
    HRESULT HandleKeyInternal(ITfContext* p_ic, WPARAM w_param, LPARAM l_param, bool key_up, bool test_only, BOOL* pf_eaten);

    std::atomic<ULONG> ref_count_{1};
    ITfThreadMgr* thread_mgr_ = nullptr;
    TfClientId client_id_ = TF_CLIENTID_NULL;
    DWORD thread_mgr_sink_cookie_ = TF_INVALID_COOKIE;

    ITfComposition* composition_ = nullptr;
    LangBarButton* lang_bar_button_ = nullptr;
    IpcClient ipc_;

    bool has_cached_result_ = false;
    WPARAM cached_vk_ = 0;
    bool cached_key_up_ = false;
    ipc::KeyResultResponse cached_result_;
};

}  // namespace shuishui::tsf
