#include "TrayApp.h"

#include <windows.h>

int WINAPI wWinMain(HINSTANCE hinst, HINSTANCE /*prev*/, LPWSTR /*cmd*/, int /*show*/) {
    // 单实例保护：防止多个 TSF 宿主进程并发拉起重复 Server
    HANDLE mutex = CreateMutexW(nullptr, TRUE, L"Local\\ShuiShuiInputServerMutex_v1");
    if (!mutex || GetLastError() == ERROR_ALREADY_EXISTS) {
        if (mutex) CloseHandle(mutex);
        return 0;
    }

    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

    int code = 0;
    {
        shuishui::server::TrayApp app;
        code = app.Run(hinst);
    }

    CoUninitialize();
    ReleaseMutex(mutex);
    CloseHandle(mutex);
    return code;
}
