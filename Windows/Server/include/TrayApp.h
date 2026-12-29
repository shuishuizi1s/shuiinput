#pragma once

#include "CandidateWindow.h"
#include "PipeServer.h"
#include "SettingsWindow.h"

#include <shellapi.h>
#include <windows.h>
#include <memory>
#include <string>

namespace shuishui::server {

class TrayApp {
public:
    TrayApp();
    ~TrayApp();

    int Run(HINSTANCE hinst);

private:
    static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM w_param, LPARAM l_param);
    LRESULT HandleMessage(UINT msg, WPARAM w_param, LPARAM l_param);
    void ShowContextMenu();
    void SavePreferences(const WinPreferences& prefs);
    WinPreferences LoadPreferences() const;
    std::wstring GetConfigFilePath() const;

    HINSTANCE hinst_ = nullptr;
    HWND msg_hwnd_ = nullptr;
    NOTIFYICONDATAW nid_{};

    std::shared_ptr<IInputEngine> engine_;
    std::unique_ptr<PipeServer> pipe_server_;
    std::unique_ptr<CandidateWindow> candidate_window_;
    std::unique_ptr<SettingsWindow> settings_window_;

    // UI 线程最新状态快照（由工作线程通过 PostMessage 通知主线程刷新）
    std::mutex ui_mu_;
    CompositionState pending_state_;
    CaretRect pending_caret_{};
    bool pending_has_caret_ = false;
    bool pending_visible_ = false;
};

}  // namespace shuishui::server
