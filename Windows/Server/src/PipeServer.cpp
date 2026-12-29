#include "PipeServer.h"

#include <sddl.h>
#include <vector>

namespace shuishui::server {

namespace {

constexpr wchar_t kPipeName[] = L"\\\\.\\pipe\\ShuiShuiInput_v1";

// 关键：显式授予 Everyone (WD) 和 ALL APPLICATION PACKAGES (AC) 读写权限，
// 否则 UWP / Edge / Chrome AppContainer 沙盒内的 TSF DLL 无法连接到 Named Pipe。
constexpr wchar_t kPipeSddl[] = L"D:(A;;GRGW;;;WD)(A;;GRGW;;;AC)";

bool ReadExact(HANDLE pipe, uint8_t* data, size_t size) {
    size_t total = 0;
    while (total < size) {
        DWORD n = 0;
        if (!ReadFile(pipe, data + total, static_cast<DWORD>(size - total), &n, nullptr) || n == 0) {
            return false;
        }
        total += n;
    }
    return true;
}

bool WriteExact(HANDLE pipe, const uint8_t* data, size_t size) {
    size_t total = 0;
    while (total < size) {
        DWORD n = 0;
        if (!WriteFile(pipe, data + total, static_cast<DWORD>(size - total), &n, nullptr) || n == 0) {
            return false;
        }
        total += n;
    }
    return true;
}

}  // namespace

PipeServer::PipeServer(std::shared_ptr<IInputEngine> engine, WinPreferences prefs, UiUpdateCallback ui_cb)
    : engine_(std::move(engine)),
      session_(std::make_unique<InputSession>(engine_, std::move(prefs))),
      ui_cb_(std::move(ui_cb)) {}

PipeServer::~PipeServer() {
    Stop();
}

bool PipeServer::Start() {
    if (running_.exchange(true)) return true;
    accept_thread_ = std::thread(&PipeServer::AcceptLoop, this);
    return true;
}

void PipeServer::Stop() {
    if (!running_.exchange(false)) return;
    // 发起一次空连接唤醒阻塞在 ConnectNamedPipe 的监听线程
    HANDLE wake = CreateFileW(kPipeName, GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
    if (wake != INVALID_HANDLE_VALUE) {
        CloseHandle(wake);
    }
    if (accept_thread_.joinable()) {
        accept_thread_.join();
    }
}

void PipeServer::UpdatePreferences(const WinPreferences& prefs) {
    std::lock_guard<std::mutex> lock(mu_);
    session_->UpdatePreferences(prefs);
}

WinPreferences PipeServer::GetPreferences() const {
    std::lock_guard<std::mutex> lock(mu_);
    return session_->Preferences();
}

void PipeServer::SelectCandidateFromUi(int32_t index_in_page) {
    std::lock_guard<std::mutex> lock(mu_);
    auto action = session_->SelectVisibleCandidate(index_in_page);
    if (action.clear_composition && ui_cb_.on_hide_candidates) {
        ui_cb_.on_hide_candidates();
    } else if (action.update_composition && ui_cb_.on_composition_changed) {
        ui_cb_.on_composition_changed(action.ui_state, {}, false);
    }
}

void PipeServer::AcceptLoop() {
    PSECURITY_DESCRIPTOR sd = nullptr;
    SECURITY_ATTRIBUTES sa{};
    sa.nLength = sizeof(sa);
    sa.bInheritHandle = FALSE;
    if (ConvertStringSecurityDescriptorToSecurityDescriptorW(kPipeSddl, SDDL_REVISION_1, &sd, nullptr)) {
        sa.lpSecurityDescriptor = sd;
    }

    while (running_.load(std::memory_order_acquire)) {
        HANDLE pipe = CreateNamedPipeW(
            kPipeName,
            PIPE_ACCESS_DUPLEX,
            PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT,
            PIPE_UNLIMITED_INSTANCES,
            16384,
            16384,
            0,
            sd ? &sa : nullptr);

        if (pipe == INVALID_HANDLE_VALUE) {
            Sleep(50);
            continue;
        }

        BOOL connected = ConnectNamedPipe(pipe, nullptr) ? TRUE : (GetLastError() == ERROR_PIPE_CONNECTED);
        if (!running_.load(std::memory_order_acquire)) {
            CloseHandle(pipe);
            break;
        }
        if (connected) {
            std::thread(&PipeServer::HandleClient, this, pipe).detach();
        } else {
            CloseHandle(pipe);
        }
    }

    if (sd) {
        LocalFree(sd);
    }
}

void PipeServer::HandleClient(HANDLE pipe) {
    uint8_t header_buf[sizeof(ipc::FrameHeader)] = {};
    while (running_.load(std::memory_order_acquire)) {
        if (!ReadExact(pipe, header_buf, sizeof(header_buf))) {
            break;
        }
        ipc::FrameHeader hdr;
        if (!ipc::DecodeHeader(header_buf, sizeof(header_buf), hdr)) {
            break;
        }
        std::vector<uint8_t> payload(hdr.payload_size);
        if (hdr.payload_size > 0 && !ReadExact(pipe, payload.data(), payload.size())) {
            break;
        }
        DispatchMessage(pipe, hdr, payload);
    }
    FlushFileBuffers(pipe);
    DisconnectNamedPipe(pipe);
    CloseHandle(pipe);
}

void PipeServer::DispatchMessage(HANDLE pipe, const ipc::FrameHeader& hdr, const std::vector<uint8_t>& payload) {
    auto type = static_cast<ipc::MessageType>(hdr.type);
    if (type == ipc::MessageType::KeyEvent) {
        ipc::KeyEventRequest req;
        if (!ipc::DeserializeKeyEventRequest(payload.data(), payload.size(), req)) return;

        KeyAction action;
        {
            std::lock_guard<std::mutex> lock(mu_);
            action = session_->HandleKey(req.key);
            if (action.mode_changed && session_->Preferences().per_app_mode_memory && !active_app_.empty()) {
                per_app_modes_[active_app_] = action.current_mode;
            }
        }

        if (action.update_composition && ui_cb_.on_composition_changed) {
            ui_cb_.on_composition_changed(action.ui_state, req.caret, req.has_caret);
        } else if (action.clear_composition && ui_cb_.on_hide_candidates) {
            ui_cb_.on_hide_candidates();
        }
        if (action.mode_changed && ui_cb_.on_mode_changed) {
            ui_cb_.on_mode_changed(action.current_mode);
        }

        ipc::KeyResultResponse resp;
        resp.handled = action.handled;
        resp.update_composition = action.update_composition;
        resp.clear_composition = action.clear_composition;
        resp.mode_changed = action.mode_changed;
        resp.current_mode = action.current_mode;
        resp.commit_text = action.commit_text;
        resp.preedit_text = action.preedit_text;

        auto frame = ipc::EncodeFrame(ipc::MessageType::KeyResult, hdr.session_id, ipc::SerializeKeyResultResponse(resp));
        WriteExact(pipe, frame.data(), frame.size());
        return;
    }

    if (type == ipc::MessageType::FocusChanged) {
        ipc::FocusChangedRequest req;
        if (ipc::DeserializeFocusChangedRequest(payload.data(), payload.size(), req)) {
            std::lock_guard<std::mutex> lock(mu_);
            if (!req.focused) {
                session_->Reset();
                if (ui_cb_.on_hide_candidates) ui_cb_.on_hide_candidates();
            } else {
                active_app_ = req.app_name;
                if (session_->Preferences().per_app_mode_memory && !active_app_.empty()) {
                    auto it = per_app_modes_.find(active_app_);
                    if (it != per_app_modes_.end()) {
                        session_->SetMode(it->second);
                        if (ui_cb_.on_mode_changed) ui_cb_.on_mode_changed(it->second);
                    }
                }
            }
        }
        auto frame = ipc::EncodeFrame(ipc::MessageType::Ack, hdr.session_id, {});
        WriteExact(pipe, frame.data(), frame.size());
        return;
    }

    if (type == ipc::MessageType::ResetContext) {
        {
            std::lock_guard<std::mutex> lock(mu_);
            session_->Reset();
        }
        if (ui_cb_.on_hide_candidates) ui_cb_.on_hide_candidates();
        auto frame = ipc::EncodeFrame(ipc::MessageType::Ack, hdr.session_id, {});
        WriteExact(pipe, frame.data(), frame.size());
        return;
    }

    if (type == ipc::MessageType::ToggleMode) {
        InputMode mode = InputMode::Pinyin26;
        {
            std::lock_guard<std::mutex> lock(mu_);
            session_->ToggleChineseEnglish();
            mode = session_->Mode();
            if (session_->Preferences().per_app_mode_memory && !active_app_.empty()) {
                per_app_modes_[active_app_] = mode;
            }
        }
        if (ui_cb_.on_hide_candidates) ui_cb_.on_hide_candidates();
        if (ui_cb_.on_mode_changed) ui_cb_.on_mode_changed(mode);
        auto frame = ipc::EncodeFrame(ipc::MessageType::ModeState, hdr.session_id, {static_cast<uint8_t>(mode)});
        WriteExact(pipe, frame.data(), frame.size());
        return;
    }

    if (type == ipc::MessageType::OpenSettings) {
        if (ui_cb_.on_open_settings) {
            ui_cb_.on_open_settings();
        }
        auto frame = ipc::EncodeFrame(ipc::MessageType::Ack, hdr.session_id, {});
        WriteExact(pipe, frame.data(), frame.size());
        return;
    }

    auto frame = ipc::EncodeFrame(ipc::MessageType::Ack, hdr.session_id, {});
    WriteExact(pipe, frame.data(), frame.size());
}

}  // namespace shuishui::server
