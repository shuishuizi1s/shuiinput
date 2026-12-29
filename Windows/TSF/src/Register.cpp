#include "Register.h"
#include "Globals.h"

#include <msctf.h>
#include <objbase.h>
#include <string>

namespace shuishui::tsf {

namespace {

constexpr LANGID kLangZhCn = MAKELANGID(LANG_CHINESE, SUBLANG_CHINESE_SIMPLIFIED);  // 0x0804

constexpr GUID kSupportCategories[] = {
    GUID_TFCAT_TIP_KEYBOARD,
    GUID_TFCAT_TIPCAP_SECUREMODE,
    GUID_TFCAT_TIPCAP_UIELEMENTENABLED,
    GUID_TFCAT_TIPCAP_INPUTMODECOMPARTMENT,
    GUID_TFCAT_TIPCAP_COMLESS,
    GUID_TFCAT_TIPCAP_IMMERSIVESUPPORT,
    GUID_TFCAT_TIPCAP_SYSTRAYSUPPORT,
};

std::wstring GuidToString(REFGUID guid) {
    wchar_t buf[64] = {};
    StringFromGUID2(guid, buf, ARRAYSIZE(buf));
    return std::wstring(buf);
}

HRESULT RegisterComServer() {
    wchar_t module_path[MAX_PATH] = {};
    if (!GetModuleFileNameW(g_dll_instance, module_path, MAX_PATH)) {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    std::wstring clsid_key = L"CLSID\\" + GuidToString(kClsidTextService);
    HKEY hkey = nullptr;
    LONG res = RegCreateKeyExW(HKEY_CLASSES_ROOT, clsid_key.c_str(), 0, nullptr,
                               REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &hkey, nullptr);
    if (res != ERROR_SUCCESS) return HRESULT_FROM_WIN32(res);

    RegSetValueExW(hkey, nullptr, 0, REG_SZ,
                   reinterpret_cast<const BYTE*>(kDisplayName),
                   static_cast<DWORD>((wcslen(kDisplayName) + 1) * sizeof(wchar_t)));

    HKEY inproc = nullptr;
    res = RegCreateKeyExW(hkey, L"InprocServer32", 0, nullptr,
                          REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &inproc, nullptr);
    if (res == ERROR_SUCCESS) {
        RegSetValueExW(inproc, nullptr, 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(module_path),
                       static_cast<DWORD>((wcslen(module_path) + 1) * sizeof(wchar_t)));
        constexpr wchar_t kThreading[] = L"Apartment";
        RegSetValueExW(inproc, L"ThreadingModel", 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(kThreading), sizeof(kThreading));
        RegCloseKey(inproc);
    }
    RegCloseKey(hkey);
    return HRESULT_FROM_WIN32(res);
}

void UnregisterComServer() {
    std::wstring clsid_key = L"CLSID\\" + GuidToString(kClsidTextService);
    RegDeleteTreeW(HKEY_CLASSES_ROOT, clsid_key.c_str());
}

}  // namespace

HRESULT RegisterServer() {
    HRESULT hr = RegisterComServer();
    if (FAILED(hr)) return hr;

    wchar_t module_path[MAX_PATH] = {};
    GetModuleFileNameW(g_dll_instance, module_path, MAX_PATH);

    ITfInputProcessorProfileMgr* profile_mgr = nullptr;
    hr = CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER,
                          IID_ITfInputProcessorProfileMgr, reinterpret_cast<void**>(&profile_mgr));
    if (SUCCEEDED(hr) && profile_mgr) {
        hr = profile_mgr->RegisterProfile(
            kClsidTextService,
            kLangZhCn,
            kGuidProfile,
            kDisplayName,
            static_cast<ULONG>(wcslen(kDisplayName)),
            module_path,
            static_cast<ULONG>(wcslen(module_path)),
            0,
            nullptr,
            0,
            TRUE,
            0);
        profile_mgr->Release();
    }
    if (FAILED(hr)) return hr;

    ITfCategoryMgr* cat_mgr = nullptr;
    hr = CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER,
                          IID_ITfCategoryMgr, reinterpret_cast<void**>(&cat_mgr));
    if (SUCCEEDED(hr) && cat_mgr) {
        for (const auto& cat : kSupportCategories) {
            cat_mgr->RegisterCategory(kClsidTextService, cat, kClsidTextService);
        }
        cat_mgr->Release();
    }
    return hr;
}

HRESULT UnregisterServer() {
    ITfCategoryMgr* cat_mgr = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_TF_CategoryMgr, nullptr, CLSCTX_INPROC_SERVER,
                                   IID_ITfCategoryMgr, reinterpret_cast<void**>(&cat_mgr))) && cat_mgr) {
        for (const auto& cat : kSupportCategories) {
            cat_mgr->UnregisterCategory(kClsidTextService, cat, kClsidTextService);
        }
        cat_mgr->Release();
    }

    ITfInputProcessorProfileMgr* profile_mgr = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_TF_InputProcessorProfiles, nullptr, CLSCTX_INPROC_SERVER,
                                   IID_ITfInputProcessorProfileMgr, reinterpret_cast<void**>(&profile_mgr))) && profile_mgr) {
        profile_mgr->UnregisterProfile(kClsidTextService, kLangZhCn, kGuidProfile, 0);
        profile_mgr->Release();
    }

    UnregisterComServer();
    return S_OK;
}

}  // namespace shuishui::tsf
