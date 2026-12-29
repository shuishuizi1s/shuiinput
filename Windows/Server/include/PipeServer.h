#pragma once

#include "shuishui/InputSession.h"
#include "shuishui/IpcProtocol.h"

#include <windows.h>
#include <atomic>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_map>

namespace shuishui::server {

struct UiUpdateCallback {
    std::function<void(const CompositionState&, const CaretRect&, bool has_caret)> on_composition_changed;
    std::function<void()> on_hide_candidates;
    std::function<void(InputMode)> on_mode_changed;
    std::function<void()> on_open_settings;
};

class PipeServer {
public:
    PipeServer(std::shared_ptr<IInputEngine> engine, WinPreferences prefs, UiUpdateCallback ui_cb);
    ~PipeServer();

    bool Start();
    void Stop();

    void UpdatePreferences(const WinPreferences& prefs);
    WinPreferences GetPreferences() const;
    void SelectCandidateFromUi(int32_t index_in_page);

private:
    void AcceptLoop();
    void HandleClient(HANDLE pipe);
    void DispatchMessage(HANDLE pipe, const ipc::FrameHeader& hdr, const std::vector<uint8_t>& payload);

    std::shared_ptr<IInputEngine> engine_;
    std::unique_ptr<InputSession> session_;
    UiUpdateCallback ui_cb_;

    mutable std::mutex mu_;
    std::unordered_map<std::string, InputMode> per_app_modes_;
    std::string active_app_;

    std::atomic<bool> running_{false};
    std::thread accept_thread_;
};

}  // namespace shuishui::server
