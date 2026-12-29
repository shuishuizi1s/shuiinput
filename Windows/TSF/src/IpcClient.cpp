#include "IpcClient.h"
#include "Globals.h"

#include <vector>

namespace shuishui::tsf {

namespace {

bool IsRunningInAppContainer() {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
        return false;
    }
    DWORD is_app_container = 0;
    DWORD len = sizeof(is_app_container);
    BOOL ok = GetTokenInformation(token, TokenIsAppContainer, &is_app_container, len, &len);
    CloseHandle(token);
    return ok && is_app_container != 0;
}

bool WriteExact(HANDLE pipe, const uint8_t* data, size_t size) {
    size_t written_total = 0;
    while (written_total < size) {
        DWORD written = 0;
        if (!WriteFile(pipe, data + written_total, static_cast<DWORD>(size - written_total), &written, nullptr) || written == 0) {
            return false;
        }
        written_total += written;
    }
    return true;
}

bool ReadExact(HANDLE pipe, uint8_t* data, size_t size) {
    size_t read_total = 0;
    while (read_total < size) {
        DWORD bytes_read = 0;
        if (!ReadFile(pipe, data + read_total, static_cast<DWORD>(size - read_total), &bytes_read, nullptr) || bytes_read == 0) {
            return false;
        }
        read_total += bytes_read;
    }
    return true;
}

}  // namespace

IpcClient::IpcClient() {
    session_id_ = GetCurrentProcessId() ^ (GetCurrentThreadId() << 16);
}

IpcClient::~IpcClient() {
    Disconnect();
}

void IpcClient::Disconnect() {
    if (pipe_ != INVALID_HANDLE_VALUE) {
        CloseHandle(pipe_);
        pipe_ = INVALID_HANDLE_VALUE;
    }
}

void IpcClient::TryLaunchServerIfNeeded() {
    // AppContainer 沙盒进程无法直接拉起桌面端 Server，静默跳过避免触发策略警告
    if (IsRunningInAppContainer()) return;

    ULONGLONG now = GetTickCount64();
    if (now - last_launch_attempt_ms_ < 3000) return;
    last_launch_attempt_ms_ = now;

    wchar_t dll_path[MAX_PATH] = {};
    if (!GetModuleFileNameW(g_dll_instance, dll_path, MAX_PATH)) return;

    std::wstring dir(dll_path);
    auto slash = dir.find_last_of(L"\\/");
    if (slash == std::wstring::npos) return;
    std::wstring server_exe = dir.substr(0, slash + 1) + L"ShuiShuiServer.exe";

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    if (CreateProcessW(server_exe.c_str(), nullptr, nullptr, nullptr, FALSE,
                       DETACHED_PROCESS | CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
    }
}

bool IpcClient::EnsureConnected() {
    if (pipe_ != INVALID_HANDLE_VALUE) return true;

    pipe_ = CreateFileW(
        kPipeName,
        GENERIC_READ | GENERIC_WRITE,
        0,
        nullptr,
        OPEN_EXISTING,
        0,
        nullptr);

    if (pipe_ == INVALID_HANDLE_VALUE) {
        DWORD err = GetLastError();
        if (err == ERROR_PIPE_BUSY) {
            if (WaitNamedPipeW(kPipeName, 50)) {
                pipe_ = CreateFileW(kPipeName, GENERIC_READ | GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
            }
        } else if (err == ERROR_FILE_NOT_FOUND) {
            TryLaunchServerIfNeeded();
        }
    }

    if (pipe_ == INVALID_HANDLE_VALUE) return false;

    DWORD mode = PIPE_READMODE_BYTE;
    SetNamedPipeHandleState(pipe_, &mode, nullptr, nullptr);
    return true;
}

bool IpcClient::Transact(ipc::MessageType type,
                         const std::vector<uint8_t>& payload,
                         ipc::FrameHeader& out_header,
                         std::vector<uint8_t>& out_payload) {
    if (!EnsureConnected()) return false;

    auto frame = ipc::EncodeFrame(type, session_id_, payload);
    if (!WriteExact(pipe_, frame.data(), frame.size())) {
        Disconnect();
        return false;
    }

    uint8_t header_buf[sizeof(ipc::FrameHeader)] = {};
    if (!ReadExact(pipe_, header_buf, sizeof(header_buf)) ||
        !ipc::DecodeHeader(header_buf, sizeof(header_buf), out_header)) {
        Disconnect();
        return false;
    }

    out_payload.resize(out_header.payload_size);
    if (out_header.payload_size > 0 && !ReadExact(pipe_, out_payload.data(), out_payload.size())) {
        Disconnect();
        return false;
    }
    return true;
}

std::optional<ipc::KeyResultResponse> IpcClient::SendKeyEvent(const ipc::KeyEventRequest& req) {
    auto payload = ipc::SerializeKeyEventRequest(req);
    ipc::FrameHeader hdr;
    std::vector<uint8_t> resp_payload;
    if (!Transact(ipc::MessageType::KeyEvent, payload, hdr, resp_payload)) {
        return std::nullopt;
    }
    ipc::KeyResultResponse resp;
    if (!ipc::DeserializeKeyResultResponse(resp_payload.data(), resp_payload.size(), resp)) {
        return std::nullopt;
    }
    return resp;
}

void IpcClient::SendFocusChanged(const ipc::FocusChangedRequest& req) {
    auto payload = ipc::SerializeFocusChangedRequest(req);
    ipc::FrameHeader hdr;
    std::vector<uint8_t> resp_payload;
    Transact(ipc::MessageType::FocusChanged, payload, hdr, resp_payload);
}

void IpcClient::SendResetContext() {
    ipc::FrameHeader hdr;
    std::vector<uint8_t> resp_payload;
    Transact(ipc::MessageType::ResetContext, {}, hdr, resp_payload);
}

std::optional<InputMode> IpcClient::SendToggleMode() {
    ipc::FrameHeader hdr;
    std::vector<uint8_t> resp_payload;
    if (!Transact(ipc::MessageType::ToggleMode, {}, hdr, resp_payload)) {
        return std::nullopt;
    }
    if (!resp_payload.empty()) {
        return static_cast<InputMode>(resp_payload[0]);
    }
    return std::nullopt;
}

void IpcClient::SendOpenSettings() {
    ipc::FrameHeader hdr;
    std::vector<uint8_t> resp_payload;
    Transact(ipc::MessageType::OpenSettings, {}, hdr, resp_payload);
}

}  // namespace shuishui::tsf
