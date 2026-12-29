#include "TextService.h"
#include "Globals.h"

#include <psapi.h>
#include <string>

namespace shuishui::tsf {

namespace {

std::wstring Utf8ToWide(const std::string& utf8) {
    if (utf8.empty()) return {};
    int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    if (len <= 0) return {};
    std::wstring out(static_cast<size_t>(len), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), out.data(), len);
    return out;
}

std::string CurrentProcessBaseNameUtf8() {
    wchar_t path[MAX_PATH] = {};
    if (!GetModuleFileNameW(nullptr, path, MAX_PATH)) return {};
    std::wstring full(path);
    auto pos = full.find_last_of(L"\\/");
    std::wstring base = (pos == std::wstring::npos) ? full : full.substr(pos + 1);
    int len = WideCharToMultiByte(CP_UTF8, 0, base.data(), static_cast<int>(base.size()), nullptr, 0, nullptr, nullptr);
    if (len <= 0) return {};
    std::string out(static_cast<size_t>(len), '\0');
    WideCharToMultiByte(CP_UTF8, 0, base.data(), static_cast<int>(base.size()), out.data(), len, nullptr, nullptr);
    return out;
}

class CaretQueryEditSession final : public ITfEditSession {
public:
    CaretQueryEditSession(TextService* owner, ITfContext* context, CaretRect& rect, bool& ok)
        : owner_(owner), context_(context), rect_(rect), ok_(ok) {
        owner_->AddRef();
        context_->AddRef();
    }
    ~CaretQueryEditSession() {
        context_->Release();
        owner_->Release();
    }

    STDMETHODIMP QueryInterface(REFIID riid, void** ppv_obj) override {
        if (!ppv_obj) return E_INVALIDARG;
        *ppv_obj = nullptr;
        if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_ITfEditSession)) {
            *ppv_obj = static_cast<ITfEditSession*>(this);
            AddRef();
            return S_OK;
        }
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return ref_.fetch_add(1) + 1; }
    STDMETHODIMP_(ULONG) Release() override {
        ULONG c = ref_.fetch_sub(1) - 1;
        if (c == 0) delete this;
        return c;
    }

    STDMETHODIMP DoEditSession(TfEditCookie ec) override {
        ok_ = owner_->QueryCaretRect(ec, context_, rect_);
        return S_OK;
    }

private:
    std::atomic<ULONG> ref_{1};
    TextService* owner_;
    ITfContext* context_;
    CaretRect& rect_;
    bool& ok_;
};

class ApplyResultEditSession final : public ITfEditSession {
public:
    ApplyResultEditSession(TextService* owner, ITfContext* context, ipc::KeyResultResponse resp)
        : owner_(owner), context_(context), resp_(std::move(resp)) {
        owner_->AddRef();
        context_->AddRef();
    }
    ~ApplyResultEditSession() {
        context_->Release();
        owner_->Release();
    }

    STDMETHODIMP QueryInterface(REFIID riid, void** ppv_obj) override {
        if (!ppv_obj) return E_INVALIDARG;
        *ppv_obj = nullptr;
        if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_ITfEditSession)) {
            *ppv_obj = static_cast<ITfEditSession*>(this);
            AddRef();
            return S_OK;
        }
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return ref_.fetch_add(1) + 1; }
    STDMETHODIMP_(ULONG) Release() override {
        ULONG c = ref_.fetch_sub(1) - 1;
        if (c == 0) delete this;
        return c;
    }

    STDMETHODIMP DoEditSession(TfEditCookie ec) override {
        owner_->ApplyEditResult(ec, context_, resp_);
        return S_OK;
    }

private:
    std::atomic<ULONG> ref_{1};
    TextService* owner_;
    ITfContext* context_;
    ipc::KeyResultResponse resp_;
};

}  // namespace

TextService::TextService() {
    DllAddRef();
}

TextService::~TextService() {
    Deactivate();
    DllRelease();
}

STDMETHODIMP TextService::QueryInterface(REFIID riid, void** ppv_obj) {
    if (!ppv_obj) return E_INVALIDARG;
    *ppv_obj = nullptr;
    if (IsEqualIID(riid, IID_IUnknown) ||
        IsEqualIID(riid, IID_ITfTextInputProcessor) ||
        IsEqualIID(riid, IID_ITfTextInputProcessorEx)) {
        *ppv_obj = static_cast<ITfTextInputProcessorEx*>(this);
    } else if (IsEqualIID(riid, IID_ITfThreadMgrEventSink)) {
        *ppv_obj = static_cast<ITfThreadMgrEventSink*>(this);
    } else if (IsEqualIID(riid, IID_ITfKeyEventSink)) {
        *ppv_obj = static_cast<ITfKeyEventSink*>(this);
    } else if (IsEqualIID(riid, IID_ITfCompositionSink)) {
        *ppv_obj = static_cast<ITfCompositionSink*>(this);
    } else {
        return E_NOINTERFACE;
    }
    AddRef();
    return S_OK;
}

STDMETHODIMP_(ULONG) TextService::AddRef() {
    return ref_count_.fetch_add(1, std::memory_order_relaxed) + 1;
}

STDMETHODIMP_(ULONG) TextService::Release() {
    ULONG c = ref_count_.fetch_sub(1, std::memory_order_acq_rel) - 1;
    if (c == 0) delete this;
    return c;
}

STDMETHODIMP TextService::Activate(ITfThreadMgr* p_tim, TfClientId tid) {
    return ActivateEx(p_tim, tid, 0);
}

STDMETHODIMP TextService::ActivateEx(ITfThreadMgr* p_tim, TfClientId tid, DWORD /*dw_flags*/) {
    if (!p_tim) return E_INVALIDARG;
    thread_mgr_ = p_tim;
    thread_mgr_->AddRef();
    client_id_ = tid;

    if (!InitThreadMgrEventSink() || !InitKeyEventSink()) {
        Deactivate();
        return E_FAIL;
    }
    InitLangBar();
    return S_OK;
}

STDMETHODIMP TextService::Deactivate() {
    UninitLangBar();
    UninitKeyEventSink();
    UninitThreadMgrEventSink();
    if (composition_) {
        composition_->Release();
        composition_ = nullptr;
    }
    if (thread_mgr_) {
        thread_mgr_->Release();
        thread_mgr_ = nullptr;
    }
    client_id_ = TF_CLIENTID_NULL;
    ipc_.Disconnect();
    return S_OK;
}

bool TextService::InitThreadMgrEventSink() {
    ITfSource* source = nullptr;
    if (FAILED(thread_mgr_->QueryInterface(IID_ITfSource, reinterpret_cast<void**>(&source)))) {
        return false;
    }
    HRESULT hr = source->AdviseSink(IID_ITfThreadMgrEventSink, static_cast<ITfThreadMgrEventSink*>(this), &thread_mgr_sink_cookie_);
    source->Release();
    return SUCCEEDED(hr);
}

void TextService::UninitThreadMgrEventSink() {
    if (!thread_mgr_ || thread_mgr_sink_cookie_ == TF_INVALID_COOKIE) return;
    ITfSource* source = nullptr;
    if (SUCCEEDED(thread_mgr_->QueryInterface(IID_ITfSource, reinterpret_cast<void**>(&source)))) {
        source->UnadviseSink(thread_mgr_sink_cookie_);
        source->Release();
    }
    thread_mgr_sink_cookie_ = TF_INVALID_COOKIE;
}

bool TextService::InitKeyEventSink() {
    ITfKeystrokeMgr* keystroke_mgr = nullptr;
    if (FAILED(thread_mgr_->QueryInterface(IID_ITfKeystrokeMgr, reinterpret_cast<void**>(&keystroke_mgr)))) {
        return false;
    }
    HRESULT hr = keystroke_mgr->AdviseKeyEventSink(client_id_, static_cast<ITfKeyEventSink*>(this), TRUE);
    keystroke_mgr->Release();
    return SUCCEEDED(hr);
}

void TextService::UninitKeyEventSink() {
    if (!thread_mgr_) return;
    ITfKeystrokeMgr* keystroke_mgr = nullptr;
    if (SUCCEEDED(thread_mgr_->QueryInterface(IID_ITfKeystrokeMgr, reinterpret_cast<void**>(&keystroke_mgr)))) {
        keystroke_mgr->UnadviseKeyEventSink(client_id_);
        keystroke_mgr->Release();
    }
}

bool TextService::InitLangBar() {
    ITfLangBarItemMgr* mgr = nullptr;
    if (FAILED(thread_mgr_->QueryInterface(IID_ITfLangBarItemMgr, reinterpret_cast<void**>(&mgr)))) {
        return false;
    }
    lang_bar_button_ = new LangBarButton(
        [this]() {
            if (auto new_mode = ipc_.SendToggleMode()) {
                if (lang_bar_button_) lang_bar_button_->SetMode(*new_mode);
            }
        },
        [this]() {
            ipc_.SendOpenSettings();
        });
    HRESULT hr = mgr->AddItem(lang_bar_button_);
    mgr->Release();
    return SUCCEEDED(hr);
}

void TextService::UninitLangBar() {
    if (!thread_mgr_ || !lang_bar_button_) return;
    ITfLangBarItemMgr* mgr = nullptr;
    if (SUCCEEDED(thread_mgr_->QueryInterface(IID_ITfLangBarItemMgr, reinterpret_cast<void**>(&mgr)))) {
        mgr->RemoveItem(lang_bar_button_);
        mgr->Release();
    }
    lang_bar_button_->Release();
    lang_bar_button_ = nullptr;
}

STDMETHODIMP TextService::OnInitDocumentMgr(ITfDocumentMgr* /*p_dim*/) { return S_OK; }
STDMETHODIMP TextService::OnUninitDocumentMgr(ITfDocumentMgr* /*p_dim*/) { return S_OK; }
STDMETHODIMP TextService::OnPushContext(ITfContext* /*p_ic*/) { return S_OK; }
STDMETHODIMP TextService::OnPopContext(ITfContext* /*p_ic*/) { return S_OK; }

STDMETHODIMP TextService::OnSetFocus(ITfDocumentMgr* p_dim_focus, ITfDocumentMgr* /*p_dim_prev_focus*/) {
    ipc::FocusChangedRequest req;
    req.focused = (p_dim_focus != nullptr);
    req.process_id = GetCurrentProcessId();
    req.app_name = CurrentProcessBaseNameUtf8();
    ipc_.SendFocusChanged(req);
    return S_OK;
}

STDMETHODIMP TextService::OnSetFocus(BOOL f_foreground) {
    if (!f_foreground) {
        ipc_.SendResetContext();
    }
    return S_OK;
}

KeyEvent TextService::TranslateKeyEvent(WPARAM w_param, LPARAM l_param, bool key_up) const {
    KeyEvent ev;
    ev.vk_code = static_cast<uint32_t>(w_param);
    ev.scan_code = static_cast<uint32_t>((l_param >> 16) & 0xFF);
    ev.key_up = key_up;
    ev.is_repeat = (!key_up) && ((l_param & (1 << 30)) != 0);
    ev.shift_down = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
    ev.ctrl_down = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
    ev.alt_down = (GetKeyState(VK_MENU) & 0x8000) != 0;
    ev.caps_lock = (GetKeyState(VK_CAPITAL) & 0x0001) != 0;

    if (!key_up && !ev.ctrl_down && !ev.alt_down) {
        BYTE kb_state[256] = {};
        if (GetKeyboardState(kb_state)) {
            wchar_t ch[4] = {};
            int count = ToUnicode(ev.vk_code, ev.scan_code, kb_state, ch, 4, 0);
            if (count == 1) {
                ev.unicode_char = static_cast<char32_t>(ch[0]);
            }
        }
    }
    return ev;
}

bool TextService::QueryCaretRect(TfEditCookie ec, ITfContext* context, CaretRect& out_rect) {
    ITfContextView* view = nullptr;
    if (FAILED(context->GetActiveView(&view)) || !view) return false;

    ITfRange* range = nullptr;
    if (composition_) {
        composition_->GetRange(&range);
    } else {
        TF_SELECTION sel{};
        ULONG fetched = 0;
        if (SUCCEEDED(context->GetSelection(ec, TF_DEFAULT_SELECTION, 1, &sel, &fetched)) && fetched == 1) {
            range = sel.range;
        }
    }

    bool ok = false;
    if (range) {
        RECT rc{};
        BOOL clipped = FALSE;
        if (SUCCEEDED(view->GetTextExt(ec, range, &rc, &clipped))) {
            out_rect = {rc.left, rc.top, rc.right, rc.bottom};
            ok = true;
        }
        range->Release();
    }
    view->Release();
    return ok;
}

void TextService::ApplyEditResult(TfEditCookie ec, ITfContext* context, const ipc::KeyResultResponse& resp) {
    auto ensure_composition = [&]() -> ITfRange* {
        if (!composition_) {
            ITfInsertAtSelection* insert_sel = nullptr;
            ITfContextComposition* ctx_comp = nullptr;
            if (SUCCEEDED(context->QueryInterface(IID_ITfInsertAtSelection, reinterpret_cast<void**>(&insert_sel))) &&
                SUCCEEDED(context->QueryInterface(IID_ITfContextComposition, reinterpret_cast<void**>(&ctx_comp)))) {
                ITfRange* range = nullptr;
                if (SUCCEEDED(insert_sel->InsertTextAtSelection(ec, TF_IAS_QUERYONLY, nullptr, 0, &range)) && range) {
                    ctx_comp->StartComposition(ec, range, static_cast<ITfCompositionSink*>(this), &composition_);
                    range->Release();
                }
            }
            if (ctx_comp) ctx_comp->Release();
            if (insert_sel) insert_sel->Release();
        }
        if (!composition_) return nullptr;
        ITfRange* range = nullptr;
        composition_->GetRange(&range);
        return range;
    };

    if (resp.commit_text.has_value()) {
        std::wstring wide = Utf8ToWide(*resp.commit_text);
        ITfRange* range = ensure_composition();
        if (range) {
            range->SetText(ec, 0, wide.c_str(), static_cast<LONG>(wide.size()));
            range->Collapse(ec, TF_ANCHOR_END);
            TF_SELECTION sel{};
            sel.range = range;
            sel.style.ase = TF_AE_NONE;
            sel.style.fInterimChar = FALSE;
            context->SetSelection(ec, 1, &sel);
            range->Release();
        }
        if (composition_) {
            composition_->EndComposition(ec);
            composition_->Release();
            composition_ = nullptr;
        }
    }

    if (resp.update_composition) {
        std::wstring preedit = Utf8ToWide(resp.preedit_text);
        ITfRange* range = ensure_composition();
        if (range) {
            range->SetText(ec, 0, preedit.c_str(), static_cast<LONG>(preedit.size()));
            range->Release();
        }
    } else if (resp.clear_composition && composition_) {
        ITfRange* range = nullptr;
        if (SUCCEEDED(composition_->GetRange(&range)) && range) {
            range->SetText(ec, 0, L"", 0);
            range->Release();
        }
        composition_->EndComposition(ec);
        composition_->Release();
        composition_ = nullptr;
    }
}

HRESULT TextService::HandleKeyInternal(ITfContext* p_ic, WPARAM w_param, LPARAM l_param, bool key_up, bool test_only, BOOL* pf_eaten) {
    if (!pf_eaten) return E_INVALIDARG;
    *pf_eaten = FALSE;
    if (!p_ic) return S_OK;

    if (!test_only && has_cached_result_ && cached_vk_ == w_param && cached_key_up_ == key_up) {
        has_cached_result_ = false;
        *pf_eaten = cached_result_.handled ? TRUE : FALSE;
        if (cached_result_.mode_changed && lang_bar_button_) {
            lang_bar_button_->SetMode(cached_result_.current_mode);
        }
        if (cached_result_.commit_text.has_value() || cached_result_.update_composition || cached_result_.clear_composition) {
            auto* session = new ApplyResultEditSession(this, p_ic, cached_result_);
            HRESULT hr_session = S_OK;
            p_ic->RequestEditSession(client_id_, session, TF_ES_ASYNCDONTCARE | TF_ES_READWRITE, &hr_session);
            session->Release();
        }
        return S_OK;
    }

    ipc::KeyEventRequest req;
    req.key = TranslateKeyEvent(w_param, l_param, key_up);

    // 仅在按下键时请求只读光标坐标，降低每次按键 IPC 负载
    if (!key_up) {
        CaretRect caret{};
        bool ok = false;
        auto* caret_session = new CaretQueryEditSession(this, p_ic, caret, ok);
        HRESULT hr_session = S_OK;
        p_ic->RequestEditSession(client_id_, caret_session, TF_ES_SYNC | TF_ES_READ, &hr_session);
        caret_session->Release();
        req.has_caret = ok;
        req.caret = caret;
    }

    auto resp = ipc_.SendKeyEvent(req);
    if (!resp.has_value()) {
        return S_OK;
    }

    *pf_eaten = resp->handled ? TRUE : FALSE;
    if (test_only && resp->handled) {
        has_cached_result_ = true;
        cached_vk_ = w_param;
        cached_key_up_ = key_up;
        cached_result_ = *resp;
        return S_OK;
    }

    if (resp->mode_changed && lang_bar_button_) {
        lang_bar_button_->SetMode(resp->current_mode);
    }
    if (resp->commit_text.has_value() || resp->update_composition || resp->clear_composition) {
        auto* session = new ApplyResultEditSession(this, p_ic, *resp);
        HRESULT hr_session = S_OK;
        p_ic->RequestEditSession(client_id_, session, TF_ES_ASYNCDONTCARE | TF_ES_READWRITE, &hr_session);
        session->Release();
    }
    return S_OK;
}

STDMETHODIMP TextService::OnTestKeyDown(ITfContext* p_ic, WPARAM w_param, LPARAM l_param, BOOL* pf_eaten) {
    return HandleKeyInternal(p_ic, w_param, l_param, false, true, pf_eaten);
}

STDMETHODIMP TextService::OnTestKeyUp(ITfContext* p_ic, WPARAM w_param, LPARAM l_param, BOOL* pf_eaten) {
    return HandleKeyInternal(p_ic, w_param, l_param, true, true, pf_eaten);
}

STDMETHODIMP TextService::OnKeyDown(ITfContext* p_ic, WPARAM w_param, LPARAM l_param, BOOL* pf_eaten) {
    return HandleKeyInternal(p_ic, w_param, l_param, false, false, pf_eaten);
}

STDMETHODIMP TextService::OnKeyUp(ITfContext* p_ic, WPARAM w_param, LPARAM l_param, BOOL* pf_eaten) {
    return HandleKeyInternal(p_ic, w_param, l_param, true, false, pf_eaten);
}

STDMETHODIMP TextService::OnPreservedKey(ITfContext* /*p_ic*/, REFGUID /*rguid*/, BOOL* pf_eaten) {
    if (pf_eaten) *pf_eaten = FALSE;
    return S_OK;
}

STDMETHODIMP TextService::OnCompositionTerminated(TfEditCookie /*ec_write*/, ITfComposition* p_composition) {
    if (composition_ && composition_ == p_composition) {
        composition_->Release();
        composition_ = nullptr;
    }
    ipc_.SendResetContext();
    return S_OK;
}

}  // namespace shuishui::tsf
