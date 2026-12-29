#pragma once

#include "shuishui/Types.h"

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace shuishui::ipc {

inline constexpr uint32_t kProtocolMagic = 0x53534950;  // "SSIP"
inline constexpr uint16_t kProtocolVersion = 1;

enum class MessageType : uint16_t {
    Hello = 1,
    FocusChanged = 2,
    KeyEvent = 3,
    CaretUpdate = 4,
    ResetContext = 5,
    ToggleMode = 6,
    SelectCandidate = 7,
    Ping = 8,
    Shutdown = 9,
    OpenSettings = 10,

    // Server -> TSF replies
    Ack = 100,
    KeyResult = 101,
    ModeState = 102,
};

struct FrameHeader {
    uint32_t magic = kProtocolMagic;
    uint16_t version = kProtocolVersion;
    uint16_t type = 0;
    uint32_t session_id = 0;
    uint32_t payload_size = 0;
};

static_assert(sizeof(FrameHeader) == 16, "FrameHeader must be 16 bytes");

struct KeyEventRequest {
    KeyEvent key;
    CaretRect caret;
    bool has_caret = false;
};

struct FocusChangedRequest {
    bool focused = false;
    uint32_t process_id = 0;
    std::string app_name;
};

struct KeyResultResponse {
    bool handled = false;
    bool update_composition = false;
    bool clear_composition = false;
    bool mode_changed = false;
    InputMode current_mode = InputMode::Pinyin26;
    std::optional<std::string> commit_text;
    std::string preedit_text;
};

std::vector<uint8_t> EncodeFrame(MessageType type, uint32_t session_id, const std::vector<uint8_t>& payload);
bool DecodeHeader(const uint8_t* data, size_t size, FrameHeader& out_header);

std::vector<uint8_t> SerializeKeyEventRequest(const KeyEventRequest& req);
bool DeserializeKeyEventRequest(const uint8_t* data, size_t size, KeyEventRequest& out_req);

std::vector<uint8_t> SerializeFocusChangedRequest(const FocusChangedRequest& req);
bool DeserializeFocusChangedRequest(const uint8_t* data, size_t size, FocusChangedRequest& out_req);

std::vector<uint8_t> SerializeKeyResultResponse(const KeyResultResponse& resp);
bool DeserializeKeyResultResponse(const uint8_t* data, size_t size, KeyResultResponse& out_resp);

}  // namespace shuishui::ipc
