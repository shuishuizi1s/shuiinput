#include "TrayApp.h"

#include <windows.h>
#include <string>

int WINAPI wWinMain(HINSTANCE hinst, HINSTANCE /*prev*/, LPWSTR cmd, int /*show*/) {
    std::wstring args = cmd ? std::wstring(cmd) : std::wstring();
    bool open_settings = args.find(L"--settings") != std::wstring::npos;

    // 单实例保护：若后台服务已在运行且带有 --settings，直接唤起已有实例的设置面板到前台
    HANDLE mutex = CreateMutexW(nullptr, TRUE, L"Local\\ShuiShuiInputServerMutex_v1");
    if (!mutex || GetLastError() == ERROR_ALREADY_EXISTS) {
        if (open_settings) {
            HWND existing = FindWindowW(shuishui::server::TrayApp::kTrayClassName, L"ShuiShuiServer");
            if (existing) {
                PostMessageW(existing, shuishui::server::TrayApp::kMsgOpenSettings, 0, 0);
            }
        }
        if (mutex) CloseHandle(mutex);
        return 0;
    }

    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

    int code = 0;
    {
        shuishui::server::TrayApp app;
        code = app.Run(hinst, open_settings);
    }

    CoUninitialize();
    ReleaseMutex(mutex);
    CloseHandle(mutex);
    return code;
}
