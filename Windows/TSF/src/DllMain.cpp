#include "Globals.h"
#include "Register.h"
#include "TextService.h"

#include <new>

namespace shuishui::tsf {

HINSTANCE g_dll_instance = nullptr;
std::atomic<long> g_dll_ref_count{0};

class ClassFactory final : public IClassFactory {
public:
    ClassFactory() { DllAddRef(); }
    ~ClassFactory() { DllRelease(); }

    STDMETHODIMP QueryInterface(REFIID riid, void** ppv_obj) override {
        if (!ppv_obj) return E_INVALIDARG;
        *ppv_obj = nullptr;
        if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_IClassFactory)) {
            *ppv_obj = static_cast<IClassFactory*>(this);
            AddRef();
            return S_OK;
        }
        return E_NOINTERFACE;
    }

    STDMETHODIMP_(ULONG) AddRef() override {
        return ref_count_.fetch_add(1, std::memory_order_relaxed) + 1;
    }

    STDMETHODIMP_(ULONG) Release() override {
        ULONG c = ref_count_.fetch_sub(1, std::memory_order_acq_rel) - 1;
        if (c == 0) delete this;
        return c;
    }

    STDMETHODIMP CreateInstance(IUnknown* p_unk_outer, REFIID riid, void** ppv_obj) override {
        if (!ppv_obj) return E_INVALIDARG;
        *ppv_obj = nullptr;
        if (p_unk_outer) return CLASS_E_NOAGGREGATION;

        auto* svc = new (std::nothrow) TextService();
        if (!svc) return E_OUTOFMEMORY;

        HRESULT hr = svc->QueryInterface(riid, ppv_obj);
        svc->Release();
        return hr;
    }

    STDMETHODIMP LockServer(BOOL f_lock) override {
        if (f_lock) DllAddRef();
        else DllRelease();
        return S_OK;
    }

private:
    std::atomic<ULONG> ref_count_{1};
};

}  // namespace shuishui::tsf

BOOL WINAPI DllMain(HINSTANCE hinst_dll, DWORD fdw_reason, LPVOID /*lpv_reserved*/) {
    if (fdw_reason == DLL_PROCESS_ATTACH) {
        shuishui::tsf::g_dll_instance = hinst_dll;
        DisableThreadLibraryCalls(hinst_dll);
    }
    return TRUE;
}

STDAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, LPVOID* ppv) {
    if (!ppv) return E_INVALIDARG;
    *ppv = nullptr;
    if (!IsEqualCLSID(rclsid, shuishui::tsf::kClsidTextService)) {
        return CLASS_E_CLASSNOTAVAILABLE;
    }
    auto* factory = new (std::nothrow) shuishui::tsf::ClassFactory();
    if (!factory) return E_OUTOFMEMORY;
    HRESULT hr = factory->QueryInterface(riid, ppv);
    factory->Release();
    return hr;
}

STDAPI DllCanUnloadNow() {
    return shuishui::tsf::g_dll_ref_count.load(std::memory_order_acquire) == 0 ? S_OK : S_FALSE;
}

STDAPI DllRegisterServer() {
    return shuishui::tsf::RegisterServer();
}

STDAPI DllUnregisterServer() {
    return shuishui::tsf::UnregisterServer();
}
