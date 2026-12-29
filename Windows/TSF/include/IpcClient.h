#pragma once

#include "shuishui/IpcProtocol.h"

#include <windows.h>
#include <cstdint>
#include <optional>
#include <string>

namespace shuishui::tsf {

class IpcClient {
public:
    IpcClient();
    ~IpcClient();

    IpcClient(const IpcClient&) = delete;
    IpcClient& operator=(const IpcClient&) = delete;

    bool EnsureConnected();
    void Disconnect();

    std::optional<ipc::KeyResultResponse> SendKeyEvent(const ipc::KeyEventRequest& req);
    void SendFocusChanged(const ipc::FocusChangedRequest& req);
    void SendResetContext();
    std::optional<InputMode> SendToggleMode();
    void SendOpenSettings();

private:
    bool Transact(ipc::MessageType type,
                  const std::vector<uint8_t>& payload,
                  ipc::FrameHeader& out_header,
                  std::vector<uint8_t>& out_payload);
    void TryLaunchServerIfNeeded();

    HANDLE pipe_ = INVALID_HANDLE_VALUE;
    uint32_t session_id_ = 0;
    ULONGLONG last_launch_attempt_ms_ = 0;
};

}  // namespace shuishui::tsf
